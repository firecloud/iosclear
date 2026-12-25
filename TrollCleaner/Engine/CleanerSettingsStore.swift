//
//  CleanerSettingsStore.swift
//  TrollCleaner
//
//  用户自定义清理参数中心（持久化至独立 JSON，重启保留）：
//  - 超大视频阈值 (MB)
//  - 全机大文件雷达阈值 (MB)
//  - 闲置旧号天数阈值
//  - 表情包识别严格度
//  - 启动时是否自动重扫（关闭则冷启动秒显上次缓存榜，省电极速）
//

import Foundation

enum MemeStrictness: String, Codable, CaseIterable, Identifiable {
    case strict = "严格（少误判）"
    case balanced = "推荐（平衡）"
    case loose = "宽松（检出更多）"

    var id: String { rawValue }

    var scoreThreshold: Int {
        switch self {
        case .strict: return 68
        case .balanced: return 55
        case .loose: return 45
        }
    }
}

struct CleanerSettingsPayload: Codable {
    var largeVideoThresholdMB: Int = 50
    var bigFileRadarThresholdMB: Int = 20
    var inactiveAccountDays: Int = 90
    var memeStrictness: MemeStrictness = .balanced
    var autoRescanOnLaunch: Bool = false
}

/// 线程安全只读配置快照盒子，供后台扫描线程零锁竞争读取阈值
private final class ThreadSafeSettingsBox: @unchecked Sendable {
    private let lock = NSLock()
    private var payload = CleanerSettingsPayload()

    func read() -> CleanerSettingsPayload {
        lock.lock()
        defer { lock.unlock() }
        return payload
    }

    func write(_ newValue: CleanerSettingsPayload) {
        lock.lock()
        payload = newValue
        lock.unlock()
    }
}

@MainActor
final class CleanerSettingsStore: ObservableObject {
    static let shared = CleanerSettingsStore()

    @Published var largeVideoThresholdMB: Int = 50 { didSet { syncAndPersist() } }
    @Published var bigFileRadarThresholdMB: Int = 20 { didSet { syncAndPersist() } }
    @Published var inactiveAccountDays: Int = 90 { didSet { syncAndPersist() } }
    @Published var memeStrictness: MemeStrictness = .balanced { didSet { syncAndPersist() } }
    @Published var autoRescanOnLaunch: Bool = false { didSet { syncAndPersist() } }

    private let box = ThreadSafeSettingsBox()
    private var isLoading = false

    private let storageURL: URL = {
        let preferred = URL(fileURLWithPath: "/var/mobile/Library/Application Support/TrollCleaner", isDirectory: true)
        let fm = FileManager.default
        if (try? fm.createDirectory(at: preferred, withIntermediateDirectories: true)) != nil,
           fm.isWritableFile(atPath: preferred.path) {
            return preferred.appendingPathComponent("settings_v1.json")
        }
        let fallback = fm.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
            ?? URL(fileURLWithPath: NSTemporaryDirectory(), isDirectory: true)
        let dir = fallback.appendingPathComponent("TrollCleaner", isDirectory: true)
        try? fm.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir.appendingPathComponent("settings_v1.json")
    }()

    private init() {
        loadFromDisk()
    }

    nonisolated var currentSnapshot: CleanerSettingsPayload {
        box.read()
    }

    nonisolated var largeVideoThresholdBytes: Int64 {
        Int64(box.read().largeVideoThresholdMB) * 1024 * 1024
    }

    nonisolated var bigFileRadarThresholdBytes: Int64 {
        Int64(box.read().bigFileRadarThresholdMB) * 1024 * 1024
    }

    nonisolated var inactiveAccountDaysSnapshot: Int {
        box.read().inactiveAccountDays
    }

    nonisolated var memeScoreThresholdSnapshot: Int {
        box.read().memeStrictness.scoreThreshold
    }

    private func syncAndPersist() {
        guard !isLoading else { return }
        let payload = CleanerSettingsPayload(
            largeVideoThresholdMB: largeVideoThresholdMB,
            bigFileRadarThresholdMB: bigFileRadarThresholdMB,
            inactiveAccountDays: inactiveAccountDays,
            memeStrictness: memeStrictness,
            autoRescanOnLaunch: autoRescanOnLaunch
        )
        box.write(payload)
        let url = storageURL
        Task.detached(priority: .utility) {
            if let data = try? JSONEncoder().encode(payload) {
                try? data.write(to: url, options: .atomic)
            }
        }
    }

    private func loadFromDisk() {
        isLoading = true
        defer { isLoading = false }
        guard let data = try? Data(contentsOf: storageURL),
              let loaded = try? JSONDecoder().decode(CleanerSettingsPayload.self, from: data) else {
            box.write(CleanerSettingsPayload())
            return
        }
        largeVideoThresholdMB = loaded.largeVideoThresholdMB
        bigFileRadarThresholdMB = loaded.bigFileRadarThresholdMB
        inactiveAccountDays = loaded.inactiveAccountDays
        memeStrictness = loaded.memeStrictness
        autoRescanOnLaunch = loaded.autoRescanOnLaunch
        box.write(loaded)
    }
}
