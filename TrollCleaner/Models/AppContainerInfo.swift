//
//  AppContainerInfo.swift
//  TrollCleaner
//
//  表示单个已安装 iOS 应用及其数据容器、App Group 容器与缓存占用统计
//

import Foundation

/// 已知重点适配 App 类型（用于提供专属中文标注与入口）
enum KnownAppProfile: String, Codable, Hashable {
    case qq = "QQ 专清"
    case tim = "TIM 专清"
    case wechat = "微信专清"
    case wecom = "企业微信专清"
    case alipay = "支付宝专清"
    case douyin = "抖音专清"
    case bilibili = "B站专清"
    case xiaohongshu = "小红书专清"
    case weibo = "微博专清"
    case telegram = "Telegram 专清"
    case generic = "通用应用"

    var isSocialPriority: Bool {
        switch self {
        case .qq, .tim, .wechat, .wecom, .telegram, .weibo, .xiaohongshu, .douyin, .bilibili:
            return true
        case .alipay, .generic:
            return false
        }
    }

    static func detect(bundleId: String) -> KnownAppProfile {
        let lower = bundleId.lowercased()
        if lower == "com.tencent.mqq" || lower.hasPrefix("com.tencent.mqq.") || lower.contains("tencent.qq") {
            return .qq
        }
        if lower == "com.tencent.tim" || lower.hasPrefix("com.tencent.tim.") {
            return .tim
        }
        if lower == "com.tencent.xin" || lower.hasPrefix("com.tencent.xin.") {
            return .wechat
        }
        if lower == "com.tencent.ww" || lower.hasPrefix("com.tencent.ww.") {
            return .wecom
        }
        if lower.contains("alipay.iphoneclient") {
            return .alipay
        }
        if lower.contains("ss.iphone.ugc.aweme") || lower.contains("zhiliaoapp.musically") {
            return .douyin
        }
        if lower.contains("bilibili") {
            return .bilibili
        }
        if lower.contains("xingin.discover") {
            return .xiaohongshu
        }
        if lower.contains("sina.weibo") {
            return .weibo
        }
        if lower.contains("ph.telegra.telegraph") || lower.contains("telegram") {
            return .telegram
        }
        return .generic
    }
}

/// 单个应用的数据容器和扫描摘要信息（支持 Codable 以实现冷启动秒显上次缓存榜）
struct AppContainerInfo: Identifiable, Codable, Hashable {
    let id: String // 使用 bundleIdentifier 作为唯一标识
    let bundleIdentifier: String
    let displayName: String
    let version: String?
    let isSystemApp: Bool
    let dataContainerPath: String?
    let bundlePath: String?
    let groupContainerPaths: [String: String]
    let profile: KnownAppProfile

    /// 粗略快速统计的容器总大小（Data + AppGroups）
    var totalContainerSize: Int64 = 0
    /// 快速统计的典型缓存目录大小（Library/Caches + tmp 等）
    var quickCacheSize: Int64 = 0
    /// 是否已完成深度文件扫描
    var isDeepScanned: Bool = false
    /// 深度扫描后统计的可清理总大小（不含受保护核心数据）
    var cleanableSize: Int64 = 0
    /// 深度扫描后统计的媒体文件总大小（图片 + 动图 + 视频）
    var visualMediaSize: Int64 = 0
    /// 深度扫描后统计的媒体文件数量
    var visualMediaCount: Int = 0

    /// 所有可读根目录集合（标签 + 路径）
    var allRootContainers: [(label: String, path: String)] {
        var list: [(String, String)] = []
        if let dataPath = dataContainerPath, !dataPath.isEmpty {
            list.append(("主容器", dataPath))
        }
        let sortedGroups = groupContainerPaths.sorted { $0.key < $1.key }
        for (groupId, path) in sortedGroups {
            list.append(("共享组(\(groupId))", path))
        }
        return list
    }

    /// 优先显示的可清理估算值
    var displayCleanableSize: Int64 {
        isDeepScanned ? cleanableSize : quickCacheSize
    }
}

/// 单个 App 深度扫描后的完整分类结果（所有聚合统计在后台扫描阶段一次性预计算，主线程访问永远 O(1)）
struct AppDeepScanResult {
    let app: AppContainerInfo
    let allFiles: [CacheFileItem]
    let scannedDate: Date
    let scannedFileCount: Int

    /// 预计算的高速索引与统计（避免主线程每次点击勾选重复遍历数万文件）
    let categorizedGroups: [CategoryGroup]
    let visualMediaItems: [CacheFileItem]
    let safeCacheItems: [CacheFileItem]
    let totalSize: Int64
    let cleanableSize: Int64
    let safeCacheSize: Int64
    let fileByPath: [String: CacheFileItem]

    init(app: AppContainerInfo, allFiles: [CacheFileItem], scannedDate: Date, scannedFileCount: Int) {
        self.app = app
        self.allFiles = allFiles
        self.scannedDate = scannedDate
        self.scannedFileCount = scannedFileCount

        var total: Int64 = 0
        var cleanable: Int64 = 0
        var safeSize: Int64 = 0
        var visuals: [CacheFileItem] = []
        var safes: [CacheFileItem] = []
        var lookup: [String: CacheFileItem] = [:]
        var groupMap: [CacheCategory: [CacheFileItem]] = [:]

        lookup.reserveCapacity(allFiles.count)
        visuals.reserveCapacity(min(allFiles.count, 2048))

        for file in allFiles {
            total += file.size
            lookup[file.path] = file
            groupMap[file.category, default: []].append(file)
            if file.isDeletable {
                cleanable += file.size
                if file.mediaKind.isVisualMedia {
                    visuals.append(file)
                }
                if file.safetyLevel == .safe {
                    safes.append(file)
                    safeSize += file.size
                }
            }
        }

        self.totalSize = total
        self.cleanableSize = cleanable
        self.safeCacheSize = safeSize
        self.visualMediaItems = visuals
        self.safeCacheItems = safes
        self.fileByPath = lookup
        self.categorizedGroups = groupMap.map { (cat, items) in
            let sorted = items.sorted { $0.size > $1.size }
            let sum = sorted.reduce(Int64(0)) { $0 + $1.size }
            return CategoryGroup(category: cat, items: sorted, totalSize: sum)
        }.sorted { lhs, rhs in
            if lhs.category == .protectedData { return false }
            if rhs.category == .protectedData { return true }
            if lhs.totalSize != rhs.totalSize { return lhs.totalSize > rhs.totalSize }
            return lhs.category.sortOrder < rhs.category.sortOrder
        }
    }
}

/// 高性能防卡死勾选管理器（v2.1.0 异步批处理 + O(1) 分类计数重构版）：
/// - 单项勾选 O(1) 毫秒级响应
/// - 大量文件（>500 项，如微信 10 万图片）全选/取消全选自动切换后台线程构建新集合，主线程 0 阻塞绝不卡死
/// - 维护 countByCategory，分类列表图标判断永远 O(1) 不再遍历十万文件
@MainActor
final class CacheSelectionStore: ObservableObject {
    @Published private(set) var selectedPaths: Set<String> = []
    @Published private(set) var selectedCount: Int = 0
    @Published private(set) var selectedBytes: Int64 = 0
    @Published private(set) var isBatchUpdating: Bool = false

    /// 按分类统计已选数量（供分类页 O(1) 渲染全选/半选图标，彻底消除主线程大循环）
    private var countByCategory: [CacheCategory: Int] = [:]
    /// 仅在需要精准扣减已删项体积时使用
    private var batchTask: Task<Void, Never>?

    func contains(_ path: String) -> Bool {
        selectedPaths.contains(path)
    }

    func selectedCount(in category: CacheCategory) -> Int {
        countByCategory[category] ?? 0
    }

    func toggle(_ item: CacheFileItem) {
        guard item.isDeletable, !WhitelistStore.shared.isProtected(item.path) else { return }
        if selectedPaths.contains(item.path) {
            selectedPaths.remove(item.path)
            selectedBytes = max(0, selectedBytes - item.size)
            selectedCount = selectedPaths.count
            let prev = countByCategory[item.category] ?? 0
            countByCategory[item.category] = max(0, prev - 1)
        } else {
            selectedPaths.insert(item.path)
            selectedBytes += item.size
            selectedCount = selectedPaths.count
            countByCategory[item.category, default: 0] += 1
        }
    }

    /// 批量勾选（少量同步瞬间完成，>500 项自动后台线程无锁快照构建，彻底根治十万文件全选卡死）
    func selectMany(_ items: [CacheFileItem]) {
        guard !items.isEmpty else { return }
        let protected = WhitelistStore.shared.protectedIdsSnapshot()

        if items.count <= 500 {
            var addedBytes: Int64 = 0
            var changed = false
            for item in items where item.isDeletable && !protected.contains(item.path) {
                if selectedPaths.insert(item.path).inserted {
                    addedBytes += item.size
                    countByCategory[item.category, default: 0] += 1
                    changed = true
                }
            }
            if changed {
                selectedBytes += addedBytes
                selectedCount = selectedPaths.count
            }
            return
        }

        // 大数据量：后台线程预先扩容构建，主线程完全不卡顿
        batchTask?.cancel()
        isBatchUpdating = true
        let currentPaths = selectedPaths
        let currentBytes = selectedBytes
        let currentCatCounts = countByCategory

        batchTask = Task {
            let result = await Task.detached(priority: .userInitiated) {
                var nextPaths = currentPaths
                nextPaths.reserveCapacity(currentPaths.count + items.count)
                var nextBytes = currentBytes
                var nextCats = currentCatCounts

                for item in items {
                    if Task.isCancelled { break }
                    guard item.isDeletable, !protected.contains(item.path) else { continue }
                    if nextPaths.insert(item.path).inserted {
                        nextBytes += item.size
                        nextCats[item.category, default: 0] += 1
                    }
                }
                return (nextPaths, nextBytes, nextCats)
            }.value

            if !Task.isCancelled {
                self.selectedPaths = result.0
                self.selectedBytes = result.1
                self.selectedCount = result.0.count
                self.countByCategory = result.2
            }
            self.isBatchUpdating = false
        }
    }

    /// 批量取消勾选（>500 项自动后台线程执行，零卡死）
    func deselectMany(_ items: [CacheFileItem]) {
        guard !items.isEmpty, !selectedPaths.isEmpty else { return }

        if items.count <= 500 {
            var removedBytes: Int64 = 0
            var changed = false
            for item in items {
                if selectedPaths.remove(item.path) != nil {
                    removedBytes += item.size
                    let prev = countByCategory[item.category] ?? 0
                    countByCategory[item.category] = max(0, prev - 1)
                    changed = true
                }
            }
            if changed {
                selectedBytes = max(0, selectedBytes - removedBytes)
                selectedCount = selectedPaths.count
            }
            return
        }

        batchTask?.cancel()
        isBatchUpdating = true
        let currentPaths = selectedPaths
        let currentBytes = selectedBytes
        let currentCatCounts = countByCategory

        batchTask = Task {
            let result = await Task.detached(priority: .userInitiated) {
                var nextPaths = currentPaths
                var nextBytes = currentBytes
                var nextCats = currentCatCounts

                for item in items {
                    if Task.isCancelled { break }
                    if nextPaths.remove(item.path) != nil {
                        nextBytes = max(0, nextBytes - item.size)
                        let prev = nextCats[item.category] ?? 0
                        nextCats[item.category] = max(0, prev - 1)
                    }
                }
                return (nextPaths, nextBytes, nextCats)
            }.value

            if !Task.isCancelled {
                self.selectedPaths = result.0
                self.selectedBytes = result.1
                self.selectedCount = result.0.count
                self.countByCategory = result.2
            }
            self.isBatchUpdating = false
        }
    }

    /// 删除完成后精确移除已删路径并同步重算体积与分类计数（后台完成，不卡主线程）
    func removeDeletedPaths(_ paths: Set<String>, remainingLookup: [String: CacheFileItem]) {
        guard !paths.isEmpty, !selectedPaths.isEmpty else { return }
        let remainingPaths = selectedPaths.subtracting(paths)
        if remainingPaths.isEmpty {
            clearAll()
            return
        }
        var newBytes: Int64 = 0
        var newCats: [CacheCategory: Int] = [:]
        var validPaths = Set<String>()
        validPaths.reserveCapacity(remainingPaths.count)
        for p in remainingPaths {
            if let item = remainingLookup[p] {
                validPaths.insert(p)
                newBytes += item.size
                newCats[item.category, default: 0] += 1
            }
        }
        selectedPaths = validPaths
        selectedBytes = newBytes
        selectedCount = validPaths.count
        countByCategory = newCats
    }

    func clearAll() {
        batchTask?.cancel()
        isBatchUpdating = false
        guard !selectedPaths.isEmpty || selectedCount > 0 else { return }
        selectedPaths.removeAll()
        countByCategory.removeAll()
        selectedCount = 0
        selectedBytes = 0
    }

    /// 仅在最终点击「确认删除」时在后台/快速 O(k) 取出已勾选对象
    func resolvedItems(from lookup: [String: CacheFileItem]) -> [CacheFileItem] {
        let protected = WhitelistStore.shared.protectedIdsSnapshot()
        var list: [CacheFileItem] = []
        list.reserveCapacity(selectedPaths.count)
        for p in selectedPaths {
            if let item = lookup[p], item.isDeletable, !protected.contains(p) {
                list.append(item)
            }
        }
        return list
    }
}

/// 分类聚合模型
struct CategoryGroup: Identifiable {
    let category: CacheCategory
    let items: [CacheFileItem]
    let totalSize: Int64

    var id: String { category.id }
}
