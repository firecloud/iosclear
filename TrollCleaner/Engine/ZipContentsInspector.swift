//
//  ZipContentsInspector.swift
//  TrollCleaner
//
//  纯原生 Swift ZIP / IPA / TIPA / DOCX 压缩包目录解析器（零外部依赖、零解压秒看内部清单）：
//  直接读取文件末尾 EOCD (0x06054b50) 与中央目录记录 CEN (0x02014b50)，列出压缩包内所有文件名与大小。
//

import Foundation

struct ZipEntryInfo: Identifiable {
    let id: String
    let fileName: String
    let compressedSize: UInt32
    let uncompressedSize: UInt32
    let isDirectory: Bool
}

enum ZipContentsInspector {
    /// 快速列出 ZIP 格式压缩包内所有文件（最多返回前 500 条防止巨型归档卡顿）
    static func inspectEntries(atPath path: String, maxEntries: Int = 500) -> [ZipEntryInfo] {
        guard let fh = FileHandle(forReadingAtPath: path) else { return [] }
        defer { try? fh.close() }

        let fileSize = fh.seekToEndOfFile()
        guard fileSize >= 22 else { return [] }

        // 1. 在文件末尾 65KB 范围内定位 End of Central Directory (PK\x05\x06)
        let tailLen = min(UInt64(65557), fileSize)
        fh.seek(toFileOffset: fileSize - tailLen)
        let tailData = fh.readData(ofLength: Int(tailLen))
        let tailBytes = [UInt8](tailData)

        var eocdPos: Int? = nil
        if tailBytes.count >= 22 {
            for i in stride(from: tailBytes.count - 22, through: 0, by: -1) {
                if tailBytes[i] == 0x50 && tailBytes[i + 1] == 0x4B &&
                    tailBytes[i + 2] == 0x05 && tailBytes[i + 3] == 0x06 {
                    eocdPos = i
                    break
                }
            }
        }
        guard let eocd = eocdPos else { return [] }

        let totalEntries = Int(readUInt16(tailBytes, eocd + 10))
        let cdSize = UInt64(readUInt32(tailBytes, eocd + 12))
        let cdOffset = UInt64(readUInt32(tailBytes, eocd + 16))
        guard cdOffset < fileSize, cdSize > 0, cdSize <= 20 * 1024 * 1024 else { return [] }

        // 2. 读取中央目录数据并解析每条文件记录 (PK\x01\x02)
        fh.seek(toFileOffset: cdOffset)
        let cdData = fh.readData(ofLength: Int(min(cdSize, fileSize - cdOffset)))
        let cdBytes = [UInt8](cdData)

        var entries: [ZipEntryInfo] = []
        entries.reserveCapacity(min(totalEntries, maxEntries))

        var cursor = 0
        while cursor + 46 <= cdBytes.count && entries.count < maxEntries {
            guard cdBytes[cursor] == 0x50 && cdBytes[cursor + 1] == 0x4B &&
                    cdBytes[cursor + 2] == 0x01 && cdBytes[cursor + 3] == 0x02 else {
                break
            }
            let compSize = readUInt32(cdBytes, cursor + 20)
            let uncompSize = readUInt32(cdBytes, cursor + 24)
            let nameLen = Int(readUInt16(cdBytes, cursor + 28))
            let extraLen = Int(readUInt16(cdBytes, cursor + 30))
            let commentLen = Int(readUInt16(cdBytes, cursor + 32))

            let nameStart = cursor + 46
            let nameEnd = nameStart + nameLen
            guard nameEnd <= cdBytes.count else { break }

            let nameSlice = Data(cdBytes[nameStart..<nameEnd])
            let name = String(data: nameSlice, encoding: .utf8)
                ?? String(data: nameSlice, encoding: .ascii)
                ?? "未知文件名"

            let isDir = name.hasSuffix("/")
            if !isDir {
                entries.append(ZipEntryInfo(
                    id: "\(cursor)_\(name)",
                    fileName: name,
                    compressedSize: compSize,
                    uncompressedSize: uncompSize,
                    isDirectory: false
                ))
            }

            cursor = nameEnd + extraLen + commentLen
        }

        return entries.sorted { $0.uncompressedSize > $1.uncompressedSize }
    }

    private static func readUInt16(_ b: [UInt8], _ offset: Int) -> UInt16 {
        UInt16(b[offset]) | (UInt16(b[offset + 1]) << 8)
    }

    private static func readUInt32(_ b: [UInt8], _ offset: Int) -> UInt32 {
        UInt32(b[offset]) |
        (UInt32(b[offset + 1]) << 8) |
        (UInt32(b[offset + 2]) << 16) |
        (UInt32(b[offset + 3]) << 24)
    }
}
