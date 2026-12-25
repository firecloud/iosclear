//
//  CleanerViewModel.swift
//  TrollCleaner
//
//  全局主状态管理器：负责磁盘信息刷新、已安装 App 扫描与体积排行、
//  社交重点 App 快捷筛选，以及单应用清理完成后的实时数据同步。
//

import Foundation
import SwiftUI

enum AppSortOrder: String, CaseIterable, Identifiable {
    case cacheDesc = "按缓存从大到小"
    case totalDesc = "按总占用从大到小"
    case nameAsc = "按名称排序"

    var id: String { rawValue }
}

@MainActor
final class CleanerViewModel: ObservableObject {
    @Published var storage = DeviceStorageSnapshot(totalCapacity: 0, availableCapacity: 0)
    @Published var hasTrollStoreAccess: Bool = false
    @Published var apps: [AppContainerInfo] = []
    @Published var isScanningApps: Bool = false
    @Published var scanProgress: Double = 0
    @Published var scanStatusText: String = "点击下方按钮扫描已安装应用缓存"
    @Published var includeSystemApps: Bool = false
    @Published var sortOrder: AppSortOrder = .cacheDesc
    @Published var totalFreedInSession: Int64 = 0

    /// 缓存最近已深度扫描过的结果，避免反复返回重扫
    @Published var deepScanCache: [String: AppDeepScanResult] = [:]

    private var scanTask: Task<Void, Never>?

    private let appsCacheURL: URL = {
        let preferred = URL(fileURLWithPath: "/var/mobile/Library/Application Support/TrollCleaner", isDirectory: true)
        let fm = FileManager.default
        if (try? fm.createDirectory(at: preferred, withIntermediateDirectories: true)) != nil,
           fm.isWritableFile(atPath: preferred.path) {
            return preferred.appendingPathComponent("last_apps_snapshot_v2.json")
        }
        let fallback = fm.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
            ?? URL(fileURLWithPath: NSTemporaryDirectory(), isDirectory: true)
        let dir = fallback.appendingPathComponent("TrollCleaner", isDirectory: true)
        try? fm.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir.appendingPathComponent("last_apps_snapshot_v2.json")
    }()

    init() {
        refreshEnvironment()
        loadCachedAppsSnapshot()
    }

    private func loadCachedAppsSnapshot() {
        guard let data = try? Data(contentsOf: appsCacheURL),
              let saved = try? JSONDecoder().decode([AppContainerInfo].self, from: data),
              !saved.isEmpty else { return }
        self.apps = sortApps(saved)
        let totalStr = ByteFormatHelper.string(from: self.totalEstimatedCacheSize)
        self.scanStatusText = "已秒显上次扫描快照（\(saved.count) 个应用 · 约 \(totalStr) 缓存），可随时点刷新重扫"
    }

    private func persistAppsSnapshot() {
        let current = apps
        let url = appsCacheURL
        Task.detached(priority: .utility) {
            if let data = try? JSONEncoder().encode(current) {
                try? data.write(to: url, options: .atomic)
            }
        }
    }

    /// 刷新设备存储空间与 TrollStore 无沙盒状态
    func refreshEnvironment() {
        storage = CleanerService.shared.fetchStorageSnapshot()
        hasTrollStoreAccess = AppDiscoveryService.shared.hasTrollStoreAccess
    }

    /// 开始扫描设备上全部已安装应用及其缓存大小
    func startFullAppScan() {
        scanTask?.cancel()
        isScanningApps = true
        scanProgress = 0.05
        scanStatusText = "正在读取已安装应用列表..."
        refreshEnvironment()

        let includeSystem = includeSystemApps
        scanTask = Task {
            let discovered = await Task.detached(priority: .userInitiated) {
                AppDiscoveryService.shared.discoverApps(includeSystemApps: includeSystem)
            }.value

            if Task.isCancelled { return }

            if discovered.isEmpty {
                self.apps = []
                self.isScanningApps = false
                self.scanProgress = 1.0
                self.scanStatusText = self.hasTrollStoreAccess
                    ? "未发现可读取的应用容器"
                    : "当前未检测到 TrollStore 无沙盒权限，请确认通过巨魔安装 .tipa 包"
                return
            }

            let totalCount = discovered.count
            var results: [AppContainerInfo] = []
            results.reserveCapacity(totalCount)

            // 使用并发任务组（限制最大并发 6 个）高速计算各 App 容器大小
            await withTaskGroup(of: AppContainerInfo.self) { group in
                let maxConcurrent = 6
                var nextIndex = 0

                func enqueueNext() {
                    guard nextIndex < totalCount else { return }
                    let app = discovered[nextIndex]
                    nextIndex += 1
                    group.addTask(priority: .userInitiated) {
                        let sizes = AppDiscoveryService.shared.calculateQuickSizes(for: app)
                        var updated = app
                        updated.totalContainerSize = sizes.total
                        updated.quickCacheSize = sizes.quickCache
                        return updated
                    }
                }

                for _ in 0..<min(maxConcurrent, totalCount) {
                    enqueueNext()
                }

                var completed = 0
                for await finishedApp in group {
                    if Task.isCancelled { break }
                    completed += 1
                    results.append(finishedApp)

                    let progress = Double(completed) / Double(totalCount)
                    self.scanProgress = progress
                    self.scanStatusText = "正在分析 (\(completed)/\(totalCount))：\(finishedApp.displayName)"

                    // 每完成 8 个 App 增量刷新一次列表，让界面立刻有内容可看
                    if completed % 8 == 0 || completed == totalCount {
                        self.apps = self.sortApps(results)
                    }
                    enqueueNext()
                }
            }

            if !Task.isCancelled {
                self.apps = self.sortApps(results)
                self.isScanningApps = false
                self.scanProgress = 1.0
                self.persistAppsSnapshot()
                StorageLedgerStore.shared.updateScanSnapshot(apps: self.apps)
                let totalCacheStr = ByteFormatHelper.string(from: self.totalEstimatedCacheSize)
                self.scanStatusText = "扫描完成：共 \(self.apps.count) 个应用，发现约 \(totalCacheStr) 可分析缓存"
            }
        }
    }

    func cancelScan() {
        scanTask?.cancel()
        isScanningApps = false
        scanStatusText = "已停止扫描"
    }

    /// 重点社交与应用专清入口（QQ / TIM / 微信 / 抖音 / B站 / 小红书 / 微博 / Telegram）
    var prioritySocialApps: [AppContainerInfo] {
        apps.filter { $0.profile.isSocialPriority }
            .sorted { $0.totalContainerSize > $1.totalContainerSize }
    }

    /// 当前估算总缓存大小
    var totalEstimatedCacheSize: Int64 {
        apps.reduce(0) { $0 + $1.displayCleanableSize }
    }

    /// 所有应用数据容器总占用
    var totalAppsDataSize: Int64 {
        apps.reduce(0) { $0 + $1.totalContainerSize }
    }

    /// 按当前排序模式排序应用列表
    func sortedApps(searchText: String = "", onlySocial: Bool = false) -> [AppContainerInfo] {
        var filtered = apps
        if onlySocial {
            filtered = filtered.filter { $0.profile.isSocialPriority }
        }
        let query = searchText.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        if !query.isEmpty {
            filtered = filtered.filter {
                $0.displayName.lowercased().contains(query) ||
                $0.bundleIdentifier.lowercased().contains(query) ||
                $0.profile.rawValue.lowercased().contains(query)
            }
        }
        return sortApps(filtered)
    }

    private func sortApps(_ list: [AppContainerInfo]) -> [AppContainerInfo] {
        switch sortOrder {
        case .cacheDesc:
            return list.sorted { lhs, rhs in
                if lhs.displayCleanableSize != rhs.displayCleanableSize {
                    return lhs.displayCleanableSize > rhs.displayCleanableSize
                }
                return lhs.totalContainerSize > rhs.totalContainerSize
            }
        case .totalDesc:
            return list.sorted { $0.totalContainerSize > $1.totalContainerSize }
        case .nameAsc:
            return list.sorted { $0.displayName.localizedCompare($1.displayName) == .orderedAscending }
        }
    }

    /// 更新深度扫描缓存并同步回应用列表
    func updateDeepScanResult(_ result: AppDeepScanResult) {
        deepScanCache[result.app.bundleIdentifier] = result
        if let idx = apps.firstIndex(where: { $0.bundleIdentifier == result.app.bundleIdentifier }) {
            apps[idx] = result.app
            apps = sortApps(apps)
        }
    }

    /// 应用内文件清理后即时更新列表体积与释放统计
    func recordCleanedFiles(for bundleId: String, report: CleanExecutionReport) {
        guard report.freedBytes > 0 || report.deletedCount > 0 else { return }
        totalFreedInSession += report.freedBytes
        storage = CleanerService.shared.fetchStorageSnapshot()

        if let cached = deepScanCache[bundleId] {
            let remaining = cached.allFiles.filter { !report.deletedPaths.contains($0.path) }
            let tempResult = AppDeepScanResult(
                app: cached.app,
                allFiles: remaining,
                scannedDate: cached.scannedDate,
                scannedFileCount: remaining.count
            )
            var updatedApp = cached.app
            updatedApp.totalContainerSize = tempResult.totalSize
            updatedApp.cleanableSize = tempResult.cleanableSize
            updatedApp.visualMediaCount = tempResult.visualMediaItems.count
            updatedApp.visualMediaSize = tempResult.visualMediaItems.reduce(0) { $0 + $1.size }

            let newResult = AppDeepScanResult(
                app: updatedApp,
                allFiles: remaining,
                scannedDate: cached.scannedDate,
                scannedFileCount: remaining.count
            )
            updateDeepScanResult(newResult)
        }
    }

    /// 大文件雷达跨 App 删除文件后，同步从全部已缓存的 App 深度扫描结果中剔除已删文件
    func removePathsAcrossAllDeepCaches(_ deletedPaths: Set<String>) {
        guard !deletedPaths.isEmpty else { return }
        let affectedBundleIds = Array(deepScanCache.keys)
        for bundleId in affectedBundleIds {
            guard let cached = deepScanCache[bundleId] else { continue }
            let remaining = cached.allFiles.filter { !deletedPaths.contains($0.path) }
            if remaining.count != cached.allFiles.count {
                let tempResult = AppDeepScanResult(
                    app: cached.app,
                    allFiles: remaining,
                    scannedDate: cached.scannedDate,
                    scannedFileCount: remaining.count
                )
                var updatedApp = cached.app
                updatedApp.totalContainerSize = tempResult.totalSize
                updatedApp.cleanableSize = tempResult.cleanableSize
                updatedApp.visualMediaCount = tempResult.visualMediaItems.count
                updatedApp.visualMediaSize = tempResult.visualMediaItems.reduce(0) { $0 + $1.size }

                let newResult = AppDeepScanResult(
                    app: updatedApp,
                    allFiles: remaining,
                    scannedDate: cached.scannedDate,
                    scannedFileCount: remaining.count
                )
                updateDeepScanResult(newResult)
            }
        }
    }
}
