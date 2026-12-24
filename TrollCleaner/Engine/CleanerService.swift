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

    /// 异步执行安全文件删除
    func deleteFiles(_ items: [CacheFileItem]) async -> CleanExecutionReport {
        await Task.detached(priority: .userInitiated) {
            let fm = FileManager.default
            var deletedPaths = Set<String>()
            var freedBytes: Int64 = 0
            var skippedProtected = 0
            var failedCount = 0
            var firstError: String?

            for item in items {
                // 硬性安全防护：核心数据库/配置文件 及 用户保护白名单绝不允许删除
                guard item.isDeletable, !WhitelistStore.shared.isProtected(item.path) else {
                    skippedProtected += 1
                    continue
                }
                guard fm.fileExists(atPath: item.path) else {
                    deletedPaths.insert(item.path)
                    continue
                }

                do {
                    try fm.removeItem(atPath: item.path)
                    deletedPaths.insert(item.path)
                    freedBytes += item.size
                } catch {
                    failedCount += 1
                    if firstError == nil {
                        firstError = error.localizedDescription
                    }
                }
            }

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
}
