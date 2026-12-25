//
//  AppDiscoveryService.swift
//  TrollCleaner
//
//  负责发现设备上所有已安装的应用及其容器路径，并快速计算每个应用的总体积与常规缓存体积。
//  采用双保险策略：主路径 LSApplicationWorkspace 私有 API + 兜底读取 Container 元数据 plist。
//

import Foundation
import UIKit

final class AppDiscoveryService {
    static let shared = AppDiscoveryService()

    private let iconCache = NSCache<NSString, UIImage>()
    private let fm = FileManager.default

    private init() {
        iconCache.countLimit = 200
    }

    /// 检查当前运行环境是否具备 TrollStore 无沙盒访问权限
    var hasTrollStoreAccess: Bool {
        TSPrivateAPI.hasUnsandboxedContainerAccess()
    }

    /// 发现所有应用容器（默认过滤掉没有数据容器的纯系统组件，保留全部用户 App 及有容器的系统 App）
    func discoverApps(includeSystemApps: Bool = false) -> [AppContainerInfo] {
        var appMap: [String: AppContainerInfo] = [:]

        // 1. 主路径：通过 LSApplicationWorkspace 枚举
        let records = TSPrivateAPI.fetchInstalledApplications()
        for record in records {
            let isSystem = record.applicationType.caseInsensitiveCompare("System") == .orderedSame
            if isSystem && !includeSystemApps {
                continue
            }
            // 跳过自身，避免清理到自己
            if record.bundleIdentifier == Bundle.main.bundleIdentifier {
                continue
            }
            // 至少要有数据容器或 AppGroup 容器才值得分析
            guard record.dataContainerPath != nil || !record.groupContainerPaths.isEmpty else {
                continue
            }

            let info = AppContainerInfo(
                id: record.bundleIdentifier,
                bundleIdentifier: record.bundleIdentifier,
                displayName: record.displayName,
                version: record.shortVersion,
                isSystemApp: isSystem,
                dataContainerPath: record.dataContainerPath,
                bundlePath: record.bundlePath,
                groupContainerPaths: record.groupContainerPaths,
                profile: KnownAppProfile.detect(bundleId: record.bundleIdentifier)
            )
            appMap[info.bundleIdentifier] = info
        }

        // 2. 兜底路径：直接扫描 /var/mobile/Containers/Data/Application 补充可能遗漏的容器
        let dataRoot = "/var/mobile/Containers/Data/Application"
        if let uuids = try? fm.contentsOfDirectory(atPath: dataRoot) {
            for uuid in uuids {
                let containerPath = (dataRoot as NSString).appendingPathComponent(uuid)
                let metaPath = (containerPath as NSString).appendingPathComponent(".com.apple.mobile_container_manager.metadata.plist")
                guard let dict = NSDictionary(contentsOfFile: metaPath),
                      let bundleId = dict["MCMMetadataIdentifier"] as? String,
                      !bundleId.isEmpty,
                      bundleId != Bundle.main.bundleIdentifier else {
                    continue
                }
                if appMap[bundleId] == nil {
                    let isApple = bundleId.hasPrefix("com.apple.")
                    if isApple && !includeSystemApps { continue }
                    let info = AppContainerInfo(
                        id: bundleId,
                        bundleIdentifier: bundleId,
                        displayName: bundleId.components(separatedBy: ".").last ?? bundleId,
                        version: nil,
                        isSystemApp: isApple,
                        dataContainerPath: containerPath,
                        bundlePath: nil,
                        groupContainerPaths: [:],
                        profile: KnownAppProfile.detect(bundleId: bundleId)
                    )
                    appMap[bundleId] = info
                }
            }
        }

        return Array(appMap.values)
    }

    /// 快速统计单个 App 的总容器大小与典型缓存目录大小（基于 APFS 真实物理块占用 + 硬链接 inode 去重）
    func calculateQuickSizes(for app: AppContainerInfo) -> (total: Int64, quickCache: Int64) {
        var totalSize: Int64 = 0
        var cacheSize: Int64 = 0
        var seenInodes = Set<FileInodeKey>()

        let roots = DiskUsageHelper.deduplicateRootContainers(app.allRootContainers)
        for (index, entry) in roots.enumerated() {
            let isPrimary = (index == 0 && entry.label == "主容器")
            let (dirTotal, dirCache) = fastDirectorySize(
                rootPath: entry.path,
                isPrimaryContainer: isPrimary,
                profile: app.profile,
                seenInodes: &seenInodes
            )
            totalSize += dirTotal
            cacheSize += dirCache
        }

        return (totalSize, cacheSize)
    }

    /// 异步加载并缓存 App 桌面图标
    func loadAppIcon(for app: AppContainerInfo) -> UIImage? {
        let key = app.bundleIdentifier as NSString
        if let cached = iconCache.object(forKey: key) {
            return cached
        }
        if let img = TSPrivateAPI.iconImage(forBundleIdentifier: app.bundleIdentifier) {
            iconCache.setObject(img, forKey: key)
            return img
        }
        if let bundlePath = app.bundlePath,
           let fallback = TSPrivateAPI.fallbackIcon(fromBundlePath: bundlePath) {
            iconCache.setObject(fallback, forKey: key)
            return fallback
        }
        return nil
    }

    // MARK: - 内部高效目录体积遍历（APFS 真实物理大小 + 防稀疏文件虚高 + 硬链接去重）

    private func fastDirectorySize(
        rootPath: String,
        isPrimaryContainer: Bool,
        profile: KnownAppProfile,
        seenInodes: inout Set<FileInodeKey>
    ) -> (Int64, Int64) {
        let rootURL = URL(fileURLWithPath: rootPath)
        guard let enumerator = fm.enumerator(
            at: rootURL,
            includingPropertiesForKeys: [.isSymbolicLinkKey, .isDirectoryKey],
            options: [.skipsPackageDescendants],
            errorHandler: { _, _ in true }
        ) else {
            return (0, 0)
        }

        var total: Int64 = 0
        var quickCache: Int64 = 0
        let rootPrefix = rootPath.hasSuffix("/") ? rootPath : rootPath + "/"

        while let obj = enumerator.nextObject() {
            guard let fileURL = obj as? URL else { continue }
            let fullPath = fileURL.path
            guard let st = DiskUsageHelper.statFile(atPath: fullPath) else { continue }

            // 遇到符号链接目录直接跳过子树，杜绝循环链接或跨目录重复计算
            if st.isSymbolicLink {
                enumerator.skipDescendants()
                continue
            }
            guard st.isRegularFile, st.physicalSize > 0 else { continue }

            // 同一物理 inode（硬链接）只统计一次，彻底杜绝 Telegram 等硬链接缓存重复累加
            if st.linkCount > 1 {
                guard seenInodes.insert(st.inodeKey).inserted else { continue }
            }

            let size = st.physicalSize
            total += size

            if !isPrimaryContainer {
                quickCache += size
                continue
            }

            let rel = fullPath.hasPrefix(rootPrefix) ? String(fullPath.dropFirst(rootPrefix.count)).lowercased() : ""
            let fileName = fileURL.lastPathComponent.lowercased()

            // 与内部深度扫描 (AppRuleEngine) 口径完全对齐：
            // 排除 Library/Preferences 与核心数据库/登录配置文件，其余全容器媒体与缓存均准确计入可清理预估，
            // 彻底解决支付宝/B站/企业微信/东方财富/豆包等 App 外部显示几百 KB、点进去却有 1GB+ 的反差！
            if !Self.isQuickProtectedCoreFile(lowerRelPath: rel, lowerFileName: fileName, profile: profile) {
                quickCache += size
            }
        }

        return (total, quickCache)
    }

    /// 极速口径保护判定（与 AppRuleEngine.isCoreProtectedFile 保持一致，不读文件魔数保证扫描极快）
    private static func isQuickProtectedCoreFile(lowerRelPath: String, lowerFileName: String, profile: KnownAppProfile) -> Bool {
        if lowerRelPath.hasPrefix("library/preferences/") {
            return true
        }
        if lowerFileName == ".com.apple.mobile_container_manager.metadata.plist" || lowerFileName == ".ds_store" {
            return true
        }

        let inDispensableCache = lowerRelPath.hasPrefix("library/caches/") || lowerRelPath.hasPrefix("tmp/")
        if inDispensableCache {
            return false
        }

        let ext = (lowerFileName as NSString).pathExtension
        let dbExts: Set<String> = ["db", "sqlite", "sqlite3", "db-wal", "db-shm", "sqlite-wal", "sqlite-shm", "realm", "ldb", "sst"]
        if dbExts.contains(ext) || lowerFileName.hasSuffix(".sqlite-wal") || lowerFileName.hasSuffix(".sqlite-shm") {
            return true
        }

        if profile == .qq || profile == .tim {
            let keys = ["qq.db", "nt_msg", "fts", "account", "login", "wtlogin", "keychain", "mmkv", "guid"]
            if keys.contains(where: { lowerFileName.contains($0) }) { return true }
        } else if profile == .wechat || profile == .wecom {
            let keys = ["mm.sqlite", "wcdb", "mmkv", "logininfo", "session", "contact.db", "fts"]
            if keys.contains(where: { lowerFileName.contains($0) }) { return true }
        }
        return false
    }
}
