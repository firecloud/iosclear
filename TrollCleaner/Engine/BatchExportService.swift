//
//  BatchExportService.swift
//  TrollCleaner
//
//  批量备份与导出服务（v2.2.0）：
//  1. 批量保存到系统相册（支持将微信/QQ 勾选的几十张照片与视频一键存进系统相册）
//  2. 纯原生零依赖标准 ZIP 打包器（Stored 无损高速归档 + IEEE CRC32，支持把勾选的照片/视频/文档/语音
//     自动补全真实扩展名并打包成标准 .zip 导出到「文件」App 或隔空投送）
//

import Foundation
import Photos

struct BatchSaveAlbumReport {
    let savedCount: Int
    let skippedNonMediaCount: Int
    let failedCount: Int
    let firstError: String?
}

final class BatchExportService {
    static let shared = BatchExportService()

    private let exportTempDir: URL = {
        let dir = URL(fileURLWithPath: NSTemporaryDirectory(), isDirectory: true)
            .appendingPathComponent("TrollCleanerExport", isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        try? FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: dir.path)
        return dir
    }()

    private init() {}

    func cleanupExports() {
        try? FileManager.default.removeItem(at: exportTempDir)
        try? FileManager.default.createDirectory(at: exportTempDir, withIntermediateDirectories: true)
    }

    /// 批量将选中的图片/视频缓存保存到 iOS 系统相册
    func batchSaveToPhotoLibrary(
        items: [CacheFileItem],
        onProgress: @escaping @Sendable (Int, Int) -> Void
    ) async -> BatchSaveAlbumReport {
        let status = await PHPhotoLibrary.requestAuthorization(for: .addOnly)
        guard status == .authorized || status == .limited else {
            return BatchSaveAlbumReport(savedCount: 0, skippedNonMediaCount: 0, failedCount: items.count, firstError: "未获得系统相册写入权限")
        }

        let mediaTargets = items.filter { $0.mediaKind.isVisualMedia }
        let skipped = items.count - mediaTargets.count
        var saved = 0
        var failed = 0
        var firstErr: String?

        for (idx, item) in mediaTargets.enumerated() {
            onProgress(idx + 1, mediaTargets.count)
            do {
                try await MediaPreviewService.shared.saveToPhotoLibrary(item: item)
                saved += 1
            } catch {
                failed += 1
                if firstErr == nil { firstErr = error.localizedDescription }
            }
        }

        return BatchSaveAlbumReport(savedCount: saved, skippedNonMediaCount: skipped, failedCount: failed, firstError: firstErr)
    }

    /// 将勾选的多个文件打包为一个 100% 标准的 .zip 归档文件（自动补全魔数推断扩展名，避免无后缀）
    func createZipArchive(
        from items: [CacheFileItem],
        archivePrefix: String,
        onProgress: @escaping @Sendable (Int, Int) -> Void
    ) async throws -> URL {
        guard !items.isEmpty else {
            throw NSError(domain: "BatchExport", code: 1, userInfo: [NSLocalizedDescriptionKey: "没有勾选可打包的文件"])
        }

        let outDir = exportTempDir
        return try await Task.detached(priority: .userInitiated) {
            let fm = FileManager.default
            try? fm.createDirectory(at: outDir, withIntermediateDirectories: true)

            let df = DateFormatter()
            df.dateFormat = "yyyyMMdd_HHmmss"
            let safePrefix = archivePrefix.replacingOccurrences(of: "/", with: "_")
                .replacingOccurrences(of: " ", with: "_")
            let zipURL = outDir.appendingPathComponent("\(safePrefix)_\(df.string(from: Date())).zip")
            try? fm.removeItem(at: zipURL)

            fm.createFile(atPath: zipURL.path, contents: nil)
            guard let outHandle = FileHandle(forWritingAtPath: zipURL.path) else {
                throw NSError(domain: "BatchExport", code: 2, userInfo: [NSLocalizedDescriptionKey: "无法创建临时 ZIP 文件"])
            }
            defer { try? outHandle.close() }

            struct CentralDirRecord {
                let nameData: Data
                let crc32: UInt32
                let size: UInt32
                let localHeaderOffset: UInt32
            }

            var records: [CentralDirRecord] = []
            var usedNames = Set<String>()
            var currentOffset: UInt64 = 0
            let total = items.count

            for (idx, item) in items.enumerated() {
                onProgress(idx + 1, total)
                guard fm.fileExists(atPath: item.path) else { continue }
                // 限制单文件 < 3.8GB（标准 ZIP32 上限）
                guard item.size > 0 && item.size < 3_800_000_000 else { continue }

                // 构造带标准扩展名的唯一归档内文件名
                var baseName = item.fileName
                let curExt = (baseName as NSString).pathExtension
                if curExt.isEmpty, let inferred = item.detectedExtension, !inferred.isEmpty {
                    baseName += ".\(inferred)"
                }
                var uniqueName = baseName
                var dupIndex = 1
                while usedNames.contains(uniqueName.lowercased()) {
                    let stem = (baseName as NSString).deletingPathExtension
                    let ext = (baseName as NSString).pathExtension
                    uniqueName = ext.isEmpty ? "\(stem)_\(dupIndex)" : "\(stem)_\(dupIndex).\(ext)"
                    dupIndex += 1
                }
                usedNames.insert(uniqueName.lowercased())

                guard let nameData = uniqueName.data(using: .utf8),
                      let inHandle = FileHandle(forReadingAtPath: item.path) else { continue }
                defer { try? inHandle.close() }

                // 第一趟流式计算 CRC32 与精确字节数（避免 1GB 大视频直接加载进内存 OOM）
                var crc: UInt32 = 0xFFFFFFFF
                var byteLen: UInt64 = 0
                let chunkSize = 256 * 1024
                while true {
                    let chunk = inHandle.readData(ofLength: chunkSize)
                    if chunk.isEmpty { break }
                    crc = Self.updateCRC32(crc, data: chunk)
                    byteLen += UInt64(chunk.count)
                }
                crc ^= 0xFFFFFFFF
                guard byteLen <= UInt64(UInt32.max), currentOffset <= UInt64(UInt32.max) else { continue }
                let size32 = UInt32(byteLen)
                let offset32 = UInt32(currentOffset)

                // 写 Local File Header (PK\x03\x04)
                var localHeader = Data()
                localHeader.appendUInt32LE(0x04034B50) // Signature
                localHeader.appendUInt16LE(20)         // Version needed (2.0)
                localHeader.appendUInt16LE(0x0800)     // UTF-8 filename flag
                localHeader.appendUInt16LE(0)          // Compression: 0 (Stored)
                localHeader.appendUInt16LE(0)          // Mod time
                localHeader.appendUInt16LE(0x5421)     // Mod date
                localHeader.appendUInt32LE(crc)
                localHeader.appendUInt32LE(size32)     // Compressed size
                localHeader.appendUInt32LE(size32)     // Uncompressed size
                localHeader.appendUInt16LE(UInt16(nameData.count))
                localHeader.appendUInt16LE(0)          // Extra field len
                localHeader.append(nameData)

                outHandle.write(localHeader)
                currentOffset += UInt64(localHeader.count)

                // 第二趟流式写入原始文件内容
                inHandle.seek(toFileOffset: 0)
                while true {
                    let chunk = inHandle.readData(ofLength: chunkSize)
                    if chunk.isEmpty { break }
                    outHandle.write(chunk)
                    currentOffset += UInt64(chunk.count)
                }

                records.append(CentralDirRecord(
                    nameData: nameData,
                    crc32: crc,
                    size: size32,
                    localHeaderOffset: offset32
                ))
            }

            // 写 Central Directory
            let cdStartOffset = UInt32(min(currentOffset, UInt64(UInt32.max)))
            var cdSize: UInt32 = 0
            for rec in records {
                var cd = Data()
                cd.appendUInt32LE(0x02014B50) // Central header sig
                cd.appendUInt16LE(20)         // Version made by
                cd.appendUInt16LE(20)         // Version needed
                cd.appendUInt16LE(0x0800)     // UTF-8 flag
                cd.appendUInt16LE(0)          // Stored
                cd.appendUInt16LE(0)
                cd.appendUInt16LE(0x5421)
                cd.appendUInt32LE(rec.crc32)
                cd.appendUInt32LE(rec.size)
                cd.appendUInt32LE(rec.size)
                cd.appendUInt16LE(UInt16(rec.nameData.count))
                cd.appendUInt16LE(0)
                cd.appendUInt16LE(0)
                cd.appendUInt16LE(0)
                cd.appendUInt16LE(0)
                cd.appendUInt32LE(0)
                cd.appendUInt32LE(rec.localHeaderOffset)
                cd.append(rec.nameData)

                outHandle.write(cd)
                cdSize += UInt32(cd.count)
            }

            // 写 End of Central Directory (PK\x05\x06)
            var eocd = Data()
            eocd.appendUInt32LE(0x06054B50)
            eocd.appendUInt16LE(0)
            eocd.appendUInt16LE(0)
            eocd.appendUInt16LE(UInt16(min(records.count, Int(UInt16.max))))
            eocd.appendUInt16LE(UInt16(min(records.count, Int(UInt16.max))))
            eocd.appendUInt32LE(cdSize)
            eocd.appendUInt32LE(cdStartOffset)
            eocd.appendUInt16LE(0)
            outHandle.write(eocd)

            try? fm.setAttributes([.posixPermissions: 0o644], ofItemAtPath: zipURL.path)
            return zipURL
        }.value
    }

    // MARK: - 标准 IEEE 802.3 CRC32 表

    private static let crc32Table: [UInt32] = {
        (0..<256).map { i -> UInt32 in
            var c = UInt32(i)
            for _ in 0..<8 {
                c = (c & 1) != 0 ? (0xEDB88320 ^ (c >> 1)) : (c >> 1)
            }
            return c
        }
    }()

    private static func updateCRC32(_ crc: UInt32, data: Data) -> UInt32 {
        var c = crc
        data.withUnsafeBytes { rawBuf in
            guard let ptr = rawBuf.bindMemory(to: UInt8.self).baseAddress else { return }
            for i in 0..<data.count {
                let idx = Int((c ^ UInt32(ptr[i])) & 0xFF)
                c = crc32Table[idx] ^ (c >> 8)
            }
        }
        return c
    }
}

private extension Data {
    mutating func appendUInt16LE(_ v: UInt16) {
        var le = v.littleEndian
        Swift.withUnsafeBytes(of: &le) { append(contentsOf: $0) }
    }

    mutating func appendUInt32LE(_ v: UInt32) {
        var le = v.littleEndian
        Swift.withUnsafeBytes(of: &le) { append(contentsOf: $0) }
    }
}
