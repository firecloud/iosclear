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

    /// 快速统计单个 App 的总容器大小与典型缓存目录大小（不读文件魔数，速度极快）
    func calculateQuickSizes(for app: AppContainerInfo) -> (total: Int64, quickCache: Int64) {
        var totalSize: Int64 = 0
        var cacheSize: Int64 = 0

        if let dataPath = app.dataContainerPath {
            let (dirTotal, dirCache) = fastDirectorySize(rootPath: dataPath, isPrimaryContainer: true, profile: app.profile)
            totalSize += dirTotal
            cacheSize += dirCache
        }

        for (_, groupPath) in app.groupContainerPaths {
            let (grpTotal, grpCache) = fastDirectorySize(rootPath: groupPath, isPrimaryContainer: false, profile: app.profile)
            totalSize += grpTotal
            cacheSize += grpCache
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

    // MARK: - 内部高效目录体积遍历

    private func fastDirectorySize(rootPath: String, isPrimaryContainer: Bool, profile: KnownAppProfile) -> (Int64, Int64) {
        let rootURL = URL(fileURLWithPath: rootPath)
        let keys: [URLResourceKey] = [.isRegularFileKey, .totalFileAllocatedSizeKey, .fileSizeKey]
        guard let enumerator = fm.enumerator(
            at: rootURL,
            includingPropertiesForKeys: keys,
            options: [.skipsPackageDescendants],
            errorHandler: { _, _ in true }
        ) else {
            return (0, 0)
        }

        var total: Int64 = 0
        var quickCache: Int64 = 0
        let rootPrefix = rootPath.hasSuffix("/") ? rootPath : rootPath + "/"

        for case let fileURL as URL in enumerator {
            guard let values = try? fileURL.resourceValues(forKeys: Set(keys)),
                  values.isRegularFile == true else {
                continue
            }
            let size = Int64(values.totalFileAllocatedSize ?? values.fileSize ?? 0)
            total += size

            if !isPrimaryContainer {
                quickCache += size
                continue
            }

            let fullPath = fileURL.path
            let rel = fullPath.hasPrefix(rootPrefix) ? String(fullPath.dropFirst(rootPrefix.count)).lowercased() : ""

            // 常规缓存目录
            if rel.hasPrefix("library/caches/") || rel.hasPrefix("tmp/") ||
                rel.hasPrefix("library/webkit/") || rel.hasPrefix("library/splashboard/") {
                quickCache += size
            } else if profile == .qq || profile == .tim || profile == .wechat {
                // 对 QQ / 微信，把 Documents 下的图片/视频/短视频/动态/文件目录也计入可清理预估，让用户一眼看到真实空间占用！
                if rel.contains("/pic/") || rel.contains("/image") || rel.contains("/video") ||
                    rel.contains("/shortvideo") || rel.contains("/img/") || rel.contains("/sns/") ||
                    rel.contains("/filerecv/") || rel.contains("/opendata/") || rel.contains("/emoji") ||
                    rel.contains("/avatar") || rel.contains("/finder/") || rel.contains("/ptt/") {
                    quickCache += size
                }
            }
        }

        return (total, quickCache)
    }
}
