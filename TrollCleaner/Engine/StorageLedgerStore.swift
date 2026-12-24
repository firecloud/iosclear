//
//  StorageLedgerStore.swift
//  TrollCleaner
//
//  清理历史账本 & 应用空间暴涨监控引擎：
//  1. 持久化记录每一次清理的时间、模块、删除数量与释放字节数，统计历史累计释放总空间
//  2. 自动对比相邻两次全机扫描的应用体积快照，揪出近期空间暴涨最快的“偷跑流量/缓存大户”
//

import Foundation

struct CleanLedgerEntry: Codable, Identifiable {
    let id: String
    let date: Date
    let moduleTitle: String // 如 "一键全机瘦身" / "微信" / "相册清理" / "视频压缩瘦身" / "孤儿残留"
    let deletedCount: Int
    let freedBytes: Int64
}

struct AppSizeSnapshot: Codable {
    let date: Date
    let sizesByBundleId: [String: Int64]
    let namesByBundleId: [String: String]
}

struct AppGrowthAlert: Identifiable {
    let id: String // bundleId
    let bundleId: String
    let appName: String
    let previousSize: Int64
    let currentSize: Int64
    let growthBytes: Int64
    let daysBetween: Int
}

private struct LedgerDiskPayload: Codable {
    var entries: [CleanLedgerEntry]
    var latestSnapshot: AppSizeSnapshot?
    var baselineSnapshot: AppSizeSnapshot?
}

@MainActor
final class StorageLedgerStore: ObservableObject {
    static let shared = StorageLedgerStore()

    @Published private(set) var entries: [CleanLedgerEntry] = []
    @Published private(set) var growthAlerts: [AppGrowthAlert] = []
    @Published private(set) var lastSnapshotDate: Date?

    private var baselineSnapshot: AppSizeSnapshot?
    private var latestSnapshot: AppSizeSnapshot?

    private let storageURL: URL = {
        let preferred = URL(fileURLWithPath: "/var/mobile/Library/Application Support/TrollCleaner", isDirectory: true)
        let fm = FileManager.default
        if (try? fm.createDirectory(at: preferred, withIntermediateDirectories: true)) != nil,
           fm.isWritableFile(atPath: preferred.path) {
            return preferred.appendingPathComponent("ledger.json")
        }
        let fallback = fm.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
            ?? URL(fileURLWithPath: NSTemporaryDirectory(), isDirectory: true)
        let dir = fallback.appendingPathComponent("TrollCleaner", isDirectory: true)
        try? fm.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir.appendingPathComponent("ledger.json")
    }()

    private init() {
        loadFromDisk()
    }

    /// 历史累计总释放空间
    var totalHistoricalFreedBytes: Int64 {
        entries.reduce(0) { $0 + $1.freedBytes }
    }

    /// 历史累计清理文件总数
    var totalHistoricalDeletedCount: Int {
        entries.reduce(0) { $0 + $1.deletedCount }
    }

    /// 记录一笔清理账单
    func recordClean(moduleTitle: String, deletedCount: Int, freedBytes: Int64) {
        guard deletedCount > 0 || freedBytes > 0 else { return }
        let entry = CleanLedgerEntry(
            id: UUID().uuidString,
            date: Date(),
            moduleTitle: moduleTitle,
            deletedCount: deletedCount,
            freedBytes: freedBytes
        )
        entries.insert(entry, at: 0)
        if entries.count > 200 {
            entries = Array(entries.prefix(200))
        }
        persistToDisk()
    }

    /// 每次全机扫描结束后更新快照，并计算与基线快照之间的「空间暴涨预警」
    func updateScanSnapshot(apps: [AppContainerInfo]) {
        guard !apps.isEmpty else { return }
        var sizeMap: [String: Int64] = [:]
        var nameMap: [String: String] = [:]
        for app in apps {
            sizeMap[app.bundleIdentifier] = app.totalContainerSize
            nameMap[app.bundleIdentifier] = app.displayName
        }

        let now = Date()
        let newSnap = AppSizeSnapshot(date: now, sizesByBundleId: sizeMap, namesByBundleId: nameMap)

        // 若还没有基线，以本次作为初始基线；若距上次快照超过 2 小时则轮换基线以观察近期趋势
        if baselineSnapshot == nil {
            baselineSnapshot = newSnap
        } else if let prevLatest = latestSnapshot,
                  now.timeIntervalSince(prevLatest.date) >= 2 * 3600 {
            baselineSnapshot = prevLatest
        }

        latestSnapshot = newSnap
        lastSnapshotDate = now
        recomputeGrowthAlerts()
        persistToDisk()
    }

    func resetBaseline() {
        baselineSnapshot = latestSnapshot
        growthAlerts = []
        persistToDisk()
    }

    func clearHistory() {
        entries = []
        persistToDisk()
    }

    private func recomputeGrowthAlerts() {
        guard let base = baselineSnapshot, let current = latestSnapshot else {
            growthAlerts = []
            return
        }
        let thresholdBytes: Int64 = 30 * 1024 * 1024 // 增长 >= 30MB 触发暴涨提示
        let days = max(0, Int(current.date.timeIntervalSince(base.date) / 86400))

        var alerts: [AppGrowthAlert] = []
        for (bundleId, curSize) in current.sizesByBundleId {
            guard let oldSize = base.sizesByBundleId[bundleId] else { continue }
            let diff = curSize - oldSize
            if diff >= thresholdBytes {
                alerts.append(AppGrowthAlert(
                    id: bundleId,
                    bundleId: bundleId,
                    appName: current.namesByBundleId[bundleId] ?? bundleId,
                    previousSize: oldSize,
                    currentSize: curSize,
                    growthBytes: diff,
                    daysBetween: days
                ))
            }
        }
        growthAlerts = alerts.sorted { $0.growthBytes > $1.growthBytes }
    }

    private func persistToDisk() {
        let payload = LedgerDiskPayload(
            entries: entries,
            latestSnapshot: latestSnapshot,
            baselineSnapshot: baselineSnapshot
        )
        let url = storageURL
        Task.detached(priority: .utility) {
            if let data = try? JSONEncoder().encode(payload) {
                try? data.write(to: url, options: .atomic)
            }
        }
    }

    private func loadFromDisk() {
        guard let data = try? Data(contentsOf: storageURL),
              let payload = try? JSONDecoder().decode(LedgerDiskPayload.self, from: data) else {
            return
        }
        entries = payload.entries
        latestSnapshot = payload.latestSnapshot
        baselineSnapshot = payload.baselineSnapshot
        lastSnapshotDate = latestSnapshot?.date
        recomputeGrowthAlerts()
    }
}
