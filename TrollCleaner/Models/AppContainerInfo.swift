//
//  AppContainerInfo.swift
//  TrollCleaner
//
//  表示单个已安装 iOS 应用及其数据容器、App Group 容器与缓存占用统计
//

import Foundation

/// 已知重点适配 App 类型（用于提供专属中文标注与入口）
enum KnownAppProfile: String, Hashable {
    case qq = "QQ 专清"
    case tim = "TIM 专清"
    case wechat = "微信专清"
    case douyin = "抖音专清"
    case bilibili = "B站专清"
    case xiaohongshu = "小红书专清"
    case weibo = "微博专清"
    case telegram = "Telegram 专清"
    case generic = "通用应用"

    var isSocialPriority: Bool {
        switch self {
        case .qq, .tim, .wechat, .telegram, .weibo, .xiaohongshu, .douyin, .bilibili:
            return true
        case .generic:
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

/// 单个应用的数据容器和扫描摘要信息
struct AppContainerInfo: Identifiable, Hashable {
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

/// 高性能 O(1) 增量勾选管理器（彻底根治数万文件下点选打勾卡顿问题）
@MainActor
final class CacheSelectionStore: ObservableObject {
    @Published private(set) var selectedPaths: Set<String> = []
    @Published private(set) var selectedCount: Int = 0
    @Published private(set) var selectedBytes: Int64 = 0

    /// 缓存已选文件路径到体积的映射，确保 O(1) 精准扣减
    private var sizeByPath: [String: Int64] = [:]

    func contains(_ path: String) -> Bool {
        selectedPaths.contains(path)
    }

    func toggle(_ item: CacheFileItem) {
        guard item.isDeletable, !WhitelistStore.shared.isProtected(item.path) else { return }
        if selectedPaths.contains(item.path) {
            selectedPaths.remove(item.path)
            let removedSize = sizeByPath.removeValue(forKey: item.path) ?? item.size
            selectedBytes = max(0, selectedBytes - removedSize)
            selectedCount = selectedPaths.count
        } else {
            selectedPaths.insert(item.path)
            sizeByPath[item.path] = item.size
            selectedBytes += item.size
            selectedCount = selectedPaths.count
        }
    }

    func selectMany(_ items: [CacheFileItem]) {
        var addedBytes: Int64 = 0
        var changed = false
        for item in items where item.isDeletable && !WhitelistStore.shared.isProtected(item.path) {
            if !selectedPaths.contains(item.path) {
                selectedPaths.insert(item.path)
                sizeByPath[item.path] = item.size
                addedBytes += item.size
                changed = true
            }
        }
        if changed {
            selectedBytes += addedBytes
            selectedCount = selectedPaths.count
        }
    }

    func deselectMany(_ items: [CacheFileItem]) {
        var removedBytes: Int64 = 0
        var changed = false
        for item in items {
            if selectedPaths.remove(item.path) != nil {
                let s = sizeByPath.removeValue(forKey: item.path) ?? item.size
                removedBytes += s
                changed = true
            }
        }
        if changed {
            selectedBytes = max(0, selectedBytes - removedBytes)
            selectedCount = selectedPaths.count
        }
    }

    func removeDeletedPaths(_ paths: Set<String>) {
        var removedBytes: Int64 = 0
        var changed = false
        for p in paths {
            if selectedPaths.remove(p) != nil {
                removedBytes += sizeByPath.removeValue(forKey: p) ?? 0
                changed = true
            }
        }
        if changed {
            selectedBytes = max(0, selectedBytes - removedBytes)
            selectedCount = selectedPaths.count
        }
    }

    func clearAll() {
        guard !selectedPaths.isEmpty else { return }
        selectedPaths.removeAll()
        sizeByPath.removeAll()
        selectedCount = 0
        selectedBytes = 0
    }

    /// 仅在最终点击「确认删除」时 O(k) 取出已勾选对象
    func resolvedItems(from lookup: [String: CacheFileItem]) -> [CacheFileItem] {
        selectedPaths.compactMap { lookup[$0] }.filter { $0.isDeletable }
    }
}

/// 分类聚合模型
struct CategoryGroup: Identifiable {
    let category: CacheCategory
    let items: [CacheFileItem]
    let totalSize: Int64

    var id: String { category.id }
}
