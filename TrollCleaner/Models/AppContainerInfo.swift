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

/// 单个 App 深度扫描后的完整分类结果
struct AppDeepScanResult {
    let app: AppContainerInfo
    let allFiles: [CacheFileItem]
    let scannedDate: Date
    let scannedFileCount: Int

    /// 按业务分类聚合的文件列表
    var categorizedGroups: [CategoryGroup] {
        let grouped = Dictionary(grouping: allFiles, by: { $0.category })
        return grouped.map { (cat, items) in
            let sorted = items.sorted { $0.size > $1.size }
            let total = sorted.reduce(Int64(0)) { $0 + $1.size }
            return CategoryGroup(category: cat, items: sorted, totalSize: total)
        }
        .sorted { lhs, rhs in
            if lhs.category == .protectedData { return false }
            if rhs.category == .protectedData { return true }
            if lhs.totalSize != rhs.totalSize { return lhs.totalSize > rhs.totalSize }
            return lhs.category.sortOrder < rhs.category.sortOrder
        }
    }

    /// 所有可视媒体文件（图片、GIF、视频）
    var visualMediaItems: [CacheFileItem] {
        allFiles.filter { $0.mediaKind.isVisualMedia && $0.isDeletable }
    }

    /// 安全一键可清文件
    var safeCacheItems: [CacheFileItem] {
        allFiles.filter { $0.safetyLevel == .safe }
    }

    var totalSize: Int64 {
        allFiles.reduce(0) { $0 + $1.size }
    }

    var cleanableSize: Int64 {
        allFiles.filter { $0.isDeletable }.reduce(0) { $0 + $1.size }
    }

    var safeCacheSize: Int64 {
        safeCacheItems.reduce(0) { $0 + $1.size }
    }
}

/// 分类聚合模型
struct CategoryGroup: Identifiable {
    let category: CacheCategory
    let items: [CacheFileItem]
    let totalSize: Int64

    var id: String { category.id }
}
