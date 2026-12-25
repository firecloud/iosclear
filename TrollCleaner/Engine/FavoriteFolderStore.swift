//
//  FavoriteFolderStore.swift
//  TrollCleaner
//
//  自定义「常用清理目录捷径」管理与扫描清理服务：
//  - 允许用户在任意 App 的目录浏览中将高频目录收藏为清理捷径
//  - 首页可一键查看所有收藏目录的实时大小，并一键清空目录中所有非受保护且非白名单文件
//

import Foundation

struct FavoriteFolderRecord: Codable, Identifiable, Hashable {
    let id: String          // 目录绝对路径
    let path: String
    let title: String       // 友好名称（如 "微信 · Video"）
    let appName: String
    let relativeDisplay: String
    let addedDate: Date
}

struct FavoriteFolderMeasured: Identifiable {
    let record: FavoriteFolderRecord
    let exists: Bool
    let fileCount: Int
    let totalSize: Int64
    let cleanableItems: [CacheFileItem]

    var id: String { record.id }
}

@MainActor
final class FavoriteFolderStore: ObservableObject {
    static let shared = FavoriteFolderStore()

    @Published private(set) var records: [FavoriteFolderRecord] = []

    private let storageURL: URL = {
        let preferred = URL(fileURLWithPath: "/var/mobile/Library/Application Support/TrollCleaner", isDirectory: true)
        let fm = FileManager.default
        if (try? fm.createDirectory(at: preferred, withIntermediateDirectories: true)) != nil,
           fm.isWritableFile(atPath: preferred.path) {
            return preferred.appendingPathComponent("favorite_folders.json")
        }
        let fallback = fm.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
            ?? URL(fileURLWithPath: NSTemporaryDirectory(), isDirectory: true)
        let dir = fallback.appendingPathComponent("TrollCleaner", isDirectory: true)
        try? fm.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir.appendingPathComponent("favorite_folders.json")
    }()

    private init() {
        loadFromDisk()
    }

    func isFavorited(path: String) -> Bool {
        records.contains(where: { $0.path == path })
    }

    func toggleFavorite(path: String, title: String, appName: String, relativeDisplay: String) {
        if isFavorited(path: path) {
            remove(path: path)
        } else {
            let rec = FavoriteFolderRecord(
                id: path,
                path: path,
                title: title,
                appName: appName,
                relativeDisplay: relativeDisplay,
                addedDate: Date()
            )
            records.insert(rec, at: 0)
            persistToDisk()
        }
    }

    func remove(path: String) {
        records.removeAll { $0.path == path }
        persistToDisk()
    }

    /// 异步实时扫描所有收藏捷径的真实物理体积与可清理文件列表
    func measureAllShortcuts() async -> [FavoriteFolderMeasured] {
        let list = records
        let protectedIds = WhitelistStore.shared.protectedIdsSnapshot()

        return await Task.detached(priority: .userInitiated) {
            let fm = FileManager.default
            var output: [FavoriteFolderMeasured] = []

            for rec in list {
                var isDir: ObjCBool = false
                guard fm.fileExists(atPath: rec.path, isDirectory: &isDir), isDir.boolValue else {
                    output.append(FavoriteFolderMeasured(record: rec, exists: false, fileCount: 0, totalSize: 0, cleanableItems: []))
                    continue
                }

                var items: [CacheFileItem] = []
                var total: Int64 = 0
                var seenInodes = Set<FileInodeKey>()
                let rootPrefix = rec.path.hasSuffix("/") ? rec.path : rec.path + "/"

                if let en = fm.enumerator(at: URL(fileURLWithPath: rec.path), includingPropertiesForKeys: nil, options: [], errorHandler: { _, _ in true }) {
                    while let obj = en.nextObject() {
                        guard let url = obj as? URL else { continue }
                        let fullPath = url.path
                        guard let st = DiskUsageHelper.statFile(atPath: fullPath) else { continue }
                        if st.isSymbolicLink {
                            en.skipDescendants()
                            continue
                        }
                        guard st.isRegularFile, st.physicalSize > 0 else { continue }
                        if st.linkCount > 1, !seenInodes.insert(st.inodeKey).inserted { continue }
                        if protectedIds.contains(fullPath) { continue }

                        let fileName = url.lastPathComponent
                        if fileName == ".DS_Store" || fileName == ".com.apple.mobile_container_manager.metadata.plist" {
                            continue
                        }
                        let magic = MagicBytesDetector.detect(path: fullPath, fileName: fileName, fileSize: st.physicalSize)
                        // 即使在用户收藏的目录里，仍自动跳过 SQLite 核心数据库防止误伤
                        if magic.kind == .database { continue }

                        let rel = fullPath.hasPrefix(rootPrefix) ? String(fullPath.dropFirst(rootPrefix.count)) : fileName
                        items.append(CacheFileItem(
                            id: fullPath,
                            path: fullPath,
                            relativePath: rel,
                            containerLabel: rec.title,
                            fileName: fileName,
                            size: st.physicalSize,
                            modificationDate: st.modificationDate,
                            mediaKind: magic.kind,
                            detectedExtension: magic.inferredExtension,
                            category: .systemCache,
                            safetyLevel: .reviewMedia,
                            hintLabel: "\(rec.appName) · \(magic.formatDescription)"
                        ))
                        total += st.physicalSize
                    }
                }

                items.sort { $0.size > $1.size }
                output.append(FavoriteFolderMeasured(
                    record: rec,
                    exists: true,
                    fileCount: items.count,
                    totalSize: total,
                    cleanableItems: items
                ))
            }
            return output
        }.value
    }

    private func persistToDisk() {
        let current = records
        let url = storageURL
        Task.detached(priority: .utility) {
            if let data = try? JSONEncoder().encode(current) {
                try? data.write(to: url, options: .atomic)
            }
        }
    }

    private func loadFromDisk() {
        guard let data = try? Data(contentsOf: storageURL),
              let loaded = try? JSONDecoder().decode([FavoriteFolderRecord].self, from: data) else {
            return
        }
        records = loaded
    }
}
