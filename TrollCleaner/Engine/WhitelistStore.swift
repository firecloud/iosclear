//
//  WhitelistStore.swift
//  TrollCleaner
//
//  保护白名单（防误删保险箱）：
//  - 同时支持保护「App 缓存文件路径」与「系统相册资产 ID」
//  - 持久化至独立目录，跨重启永久保存
//  - 所有全选、时间清理、一键安全瘦身及底层删除器均硬拦截白名单项目，绝不误删珍贵媒体
//

import Foundation

struct WhitelistRecord: Codable, Identifiable, Hashable {
    let id: String         // 文件绝对路径 或 相册 PHAsset.localIdentifier
    let isPhotoAsset: Bool // true: 系统相册资产; false: App 缓存文件
    let displayName: String
    let subtitle: String
    let size: Int64
    let addedDate: Date
}

/// 独立线程安全集合盒子，供后台扫描与 CleanerService 跨线程 O(1) 查询白名单而不触发 MainActor 隔离告警
private final class ThreadSafeIdBox: @unchecked Sendable {
    private let lock = NSLock()
    private var ids = Set<String>()

    func contains(_ id: String) -> Bool {
        lock.lock()
        defer { lock.unlock() }
        return ids.contains(id)
    }

    /// 一次性 O(1) Copy-on-Write 获取无锁只读快照，避免十万文件批处理循环加锁十万次导致卡死
    func snapshot() -> Set<String> {
        lock.lock()
        defer { lock.unlock() }
        return ids
    }

    func replace(with newIds: Set<String>) {
        lock.lock()
        ids = newIds
        lock.unlock()
    }
}

@MainActor
final class WhitelistStore: ObservableObject {
    static let shared = WhitelistStore()

    @Published private(set) var records: [WhitelistRecord] = []

    private let safeBox = ThreadSafeIdBox()

    private let storageURL: URL = {
        let preferred = URL(fileURLWithPath: "/var/mobile/Library/Application Support/TrollCleaner", isDirectory: true)
        let fm = FileManager.default
        if (try? fm.createDirectory(at: preferred, withIntermediateDirectories: true)) != nil,
           fm.isWritableFile(atPath: preferred.path) {
            return preferred.appendingPathComponent("whitelist.json")
        }
        let fallback = fm.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
            ?? URL(fileURLWithPath: NSTemporaryDirectory(), isDirectory: true)
        let dir = fallback.appendingPathComponent("TrollCleaner", isDirectory: true)
        try? fm.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir.appendingPathComponent("whitelist.json")
    }()

    private init() {
        loadFromDisk()
    }

    /// 线程安全查询某路径或相册 ID 是否受白名单保护（任意线程可调用）
    nonisolated func isProtected(_ id: String) -> Bool {
        safeBox.contains(id)
    }

    /// 一次性获取白名单集合快照（用于批量全选过滤，避免循环中重复加锁）
    nonisolated func protectedIdsSnapshot() -> Set<String> {
        safeBox.snapshot()
    }

    /// 将缓存文件加入或移出保护白名单
    func toggleProtection(for file: CacheFileItem) {
        if isProtected(file.path) {
            remove(id: file.path)
        } else {
            let rec = WhitelistRecord(
                id: file.path,
                isPhotoAsset: false,
                displayName: file.fileName,
                subtitle: "\(file.containerLabel) · \(file.hintLabel)",
                size: file.size,
                addedDate: Date()
            )
            add(rec)
        }
    }

    /// 将系统相册图片/视频加入或移出保护白名单
    func toggleProtection(for asset: PhotoAssetItem) {
        if isProtected(asset.id) {
            remove(id: asset.id)
        } else {
            let rec = WhitelistRecord(
                id: asset.id,
                isPhotoAsset: true,
                displayName: asset.isVideo ? "相册视频 (\(asset.formattedDuration))" : "相册照片 (\(asset.resolutionText))",
                subtitle: "系统相册 · \(asset.formattedSize)",
                size: asset.fileSize,
                addedDate: Date()
            )
            add(rec)
        }
    }

    func add(_ record: WhitelistRecord) {
        guard !records.contains(where: { $0.id == record.id }) else { return }
        records.insert(record, at: 0)
        syncSnapshotAndPersist()
    }

    func remove(id: String) {
        records.removeAll { $0.id == id }
        syncSnapshotAndPersist()
    }

    func clearAll() {
        records.removeAll()
        syncSnapshotAndPersist()
    }

    private func syncSnapshotAndPersist() {
        safeBox.replace(with: Set(records.map { $0.id }))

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
              let loaded = try? JSONDecoder().decode([WhitelistRecord].self, from: data) else {
            return
        }
        records = loaded
        safeBox.replace(with: Set(loaded.map { $0.id }))
    }
}
