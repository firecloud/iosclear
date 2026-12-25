//
//  CleanerService.swift
//  TrollCleaner
//
//  提供设备磁盘容量检测与安全清理执行能力：
//  - 硬拦截任何 SafetyLevel == .protected 的核心数据文件
//  - 统计实际释放空间与成功/失败数量
//

import Foundation

/// 设备存储空间快照
struct DeviceStorageSnapshot {
    let totalCapacity: Int64
    let availableCapacity: Int64

    var usedCapacity: Int64 {
        max(0, totalCapacity - availableCapacity)
    }

    var usedRatio: Double {
        guard totalCapacity > 0 else { return 0 }
        return min(1.0, max(0.0, Double(usedCapacity) / Double(totalCapacity)))
    }
}

/// 实时清理进度快照（用于展示删除百分比进度条与实时已释放体积）
struct CleanProgress {
    let processedCount: Int
    let totalCount: Int
    let deletedCount: Int
    let freedBytes: Int64

    var fraction: Double {
        guard totalCount > 0 else { return 0 }
        return min(1.0, max(0.0, Double(processedCount) / Double(totalCount)))
    }
}

/// 批量清理结果报告
struct CleanExecutionReport {
    let deletedPaths: Set<String>
    let deletedCount: Int
    let freedBytes: Int64
    let skippedProtectedCount: Int
    let failedCount: Int
    let firstErrorMessage: String?
}

final class CleanerService {
    static let shared = CleanerService()
    private init() {}

    /// 读取设备磁盘总空间与剩余可用空间
    func fetchStorageSnapshot() -> DeviceStorageSnapshot {
        let url = URL(fileURLWithPath: "/var/mobile")
        if let values = try? url.resourceValues(forKeys: [.volumeTotalCapacityKey, .volumeAvailableCapacityForImportantUsageKey, .volumeAvailableCapacityKey]) {
            let total = Int64(values.volumeTotalCapacity ?? 0)
            let avail = values.volumeAvailableCapacityForImportantUsage ?? Int64(values.volumeAvailableCapacity ?? 0)
            if total > 0 {
                return DeviceStorageSnapshot(totalCapacity: total, availableCapacity: avail)
            }
        }

        if let attrs = try? FileManager.default.attributesOfFileSystem(forPath: NSHomeDirectory()),
           let total = attrs[.systemSize] as? Int64,
           let free = attrs[.systemFreeSize] as? Int64 {
            return DeviceStorageSnapshot(totalCapacity: total, availableCapacity: free)
        }

        return DeviceStorageSnapshot(totalCapacity: 0, availableCapacity: 0)
    }

    /// 异步执行安全文件删除（批量无锁查白名单 + 实时进度条回调 + 删后自动安全回收空缓存子目录）
    func deleteFiles(
        _ items: [CacheFileItem],
        onProgress: (@Sendable (CleanProgress) -> Void)? = nil
    ) async -> CleanExecutionReport {
        let protectedSnapshot = WhitelistStore.shared.protectedIdsSnapshot()
        let total = items.count
        return await Task.detached(priority: .userInitiated) {
            let fm = FileManager.default
            var deletedPaths = Set<String>()
            var touchedParentDirs = Set<String>()
            var freedBytes: Int64 = 0
            var skippedProtected = 0
            var failedCount = 0
            var firstError: String?
            var lastReportTime = CFAbsoluteTimeGetCurrent()

            onProgress?(CleanProgress(processedCount: 0, totalCount: total, deletedCount: 0, freedBytes: 0))

            for (index, item) in items.enumerated() {
                // 硬性安全防护：核心数据库/配置文件 及 用户保护白名单绝不允许删除
                guard item.isDeletable, !protectedSnapshot.contains(item.path) else {
                    skippedProtected += 1
                    continue
                }
                if !fm.fileExists(atPath: item.path) {
                    deletedPaths.insert(item.path)
                } else {
                    do {
                        try fm.removeItem(atPath: item.path)
                        deletedPaths.insert(item.path)
                        freedBytes += item.size
                        let parent = (item.path as NSString).deletingLastPathComponent
                        if !parent.isEmpty {
                            touchedParentDirs.insert(parent)
                        }
                    } catch {
                        failedCount += 1
                        if firstError == nil {
                            firstError = error.localizedDescription
                        }
                    }
                }

                // 每 100ms 节流回调一次进度，兼顾丝滑进度条与极速删除性能
                if let cb = onProgress {
                    let now = CFAbsoluteTimeGetCurrent()
                    if now - lastReportTime >= 0.10 || index == total - 1 {
                        lastReportTime = now
                        cb(CleanProgress(
                            processedCount: index + 1,
                            totalCount: total,
                            deletedCount: deletedPaths.count,
                            freedBytes: freedBytes
                        ))
                    }
                }
            }

            // 清理完文件后，顺手回收已经完全变空的缓存子目录（仅限 Caches/tmp 子目录，绝不删容器根或 Documents 根）
            Self.pruneEmptyCacheSubdirectories(touchedParentDirs, fm: fm)

            return CleanExecutionReport(
                deletedPaths: deletedPaths,
                deletedCount: deletedPaths.count,
                freedBytes: freedBytes,
                skippedProtectedCount: skippedProtected,
                failedCount: failedCount,
                firstErrorMessage: firstError
            )
        }.value
    }

    private static func pruneEmptyCacheSubdirectories(_ dirs: Set<String>, fm: FileManager) {
        let protectedDirNames: Set<String> = ["Documents", "Library", "Caches", "tmp", "Preferences", "Application Support"]
        // 按路径深度从深到浅尝试清理空目录
        let sortedDirs = dirs.sorted { $0.count > $1.count }
        for dir in sortedDirs {
            var current = dir
            for _ in 0..<4 {
                let lastName = (current as NSString).lastPathComponent
                if protectedDirNames.contains(lastName) { break }
                // 仅在 Caches 或 tmp 子树下安全回收空文件夹
                let lower = current.lowercased()
                guard lower.contains("/library/caches/") || lower.contains("/tmp/") else { break }
                guard let contents = try? fm.contentsOfDirectory(atPath: current), contents.isEmpty else { break }
                guard (try? fm.removeItem(atPath: current)) != nil else { break }
                current = (current as NSString).deletingLastPathComponent
            }
        }
    }
}
