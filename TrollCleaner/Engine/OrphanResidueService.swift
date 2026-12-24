//
//  OrphanResidueService.swift
//  TrollCleaner
//
//  「幽灵孤儿残留」扫荡引擎（TrollStore 无沙盒独享）：
//  对比 LaunchServices 全部已安装应用（含系统应用）的 BundleID、主容器与共享组列表，
//  揪出已卸载 App 遗留在 Shared/AppGroup、PluginKitPlugin 与 Data/Application 中的无主残骸容器。
//  严格白名单硬编码排除所有 com.apple.* / systemgroup.* / TrollStore 系统组件，确保绝对安全。
//

import Foundation

enum OrphanContainerKind: String {
    case appGroup = "孤儿共享组 (AppGroup)"
    case plugin = "已卸载扩展残留 (Plugin)"
    case dataContainer = "已卸载应用残骸"
}

struct OrphanContainerEntry: Identifiable {
    let id: String // 容器目录路径
    let containerPath: String
    let metadataIdentifier: String
    let kind: OrphanContainerKind
    let fileCount: Int
    let totalSize: Int64
    let lastModified: Date
}

final class OrphanResidueService {
    static let shared = OrphanResidueService()
    private init() {}

    /// 安全前缀硬保护：绝不扫描或删除任何苹果官方、系统组或巨魔/越狱核心工具容器
    private static let protectedPrefixes: [String] = [
        "com.apple.",
        "group.com.apple.",
        "systemgroup.",
        "com.opa334.",
        "com.firecloud.",
        "org.coolstar.",
        "com.tigisoftware."
    ]

    func scanOrphanContainers() async -> [OrphanContainerEntry] {
        return await Task.detached(priority: .userInitiated) {
            let fm = FileManager.default

            // 1. 拉取全量已安装应用（必须包含 System 应用，确保零误判系统容器！）
            let allInstalled = TSPrivateAPI.fetchInstalledApplications()
            // 如果 LaunchServices 未返回应用，说明权限异常，直接中止防止误判！
            guard allInstalled.count >= 5 else { return [] }

            var activeBundleIds = Set<String>()
            var activePaths = Set<String>()
            var activeGroupIds = Set<String>()

            for rec in allInstalled {
                activeBundleIds.insert(rec.bundleIdentifier.lowercased())
                if let dp = rec.dataContainerPath {
                    activePaths.insert(Self.normPath(dp))
                }
                for (gid, gpath) in rec.groupContainerPaths {
                    activeGroupIds.insert(gid.lowercased())
                    activePaths.insert(Self.normPath(gpath))
                }
            }

            var orphans: [OrphanContainerEntry] = []

            let scanTargets: [(path: String, kind: OrphanContainerKind)] = [
                ("/var/mobile/Containers/Shared/AppGroup", .appGroup),
                ("/var/mobile/Containers/Data/PluginKitPlugin", .plugin),
                ("/var/mobile/Containers/Data/Application", .dataContainer)
            ]

            for target in scanTargets {
                guard let uuids = try? fm.contentsOfDirectory(atPath: target.path) else { continue }
                for uuid in uuids {
                    if Task.isCancelled { break }
                    let fullDir = (target.path as NSString).appendingPathComponent(uuid)
                    let normDir = Self.normPath(fullDir)
                    if activePaths.contains(normDir) { continue }

                    let metaPath = (fullDir as NSString).appendingPathComponent(".com.apple.mobile_container_manager.metadata.plist")
                    guard let dict = NSDictionary(contentsOfFile: metaPath),
                          let identifier = dict["MCMMetadataIdentifier"] as? String,
                          !identifier.isEmpty else {
                        continue
                    }

                    let lowerId = identifier.lowercased()
                    // 强保护前缀过滤
                    if Self.protectedPrefixes.contains(where: { lowerId.hasPrefix($0) }) {
                        continue
                    }
                    // 检查是否属于当前仍在运行的任意已安装 App 或其扩展/共享组
                    if activeBundleIds.contains(lowerId) || activeGroupIds.contains(lowerId) {
                        continue
                    }
                    // 检查扩展或共享组是否匹配某个已安装 App 的前缀（例如 group.com.tencent.xin.xxx 或 com.tencent.xin.shareextension）
                    let belongsToInstalled = activeBundleIds.contains { bundle in
                        lowerId.hasPrefix(bundle + ".") ||
                        lowerId == "group.\(bundle)" ||
                        lowerId.hasPrefix("group.\(bundle).")
                    }
                    if belongsToInstalled { continue }

                    // 统计真实物理占用与文件数
                    let (fileCount, totalSize, latestDate) = Self.measureDirectory(fullDir)
                    // 仅展示实际占用了空间（>= 32KB）的无主残骸
                    guard fileCount > 0 && totalSize >= 32 * 1024 else { continue }

                    orphans.append(OrphanContainerEntry(
                        id: fullDir,
                        containerPath: fullDir,
                        metadataIdentifier: identifier,
                        kind: target.kind,
                        fileCount: fileCount,
                        totalSize: totalSize,
                        lastModified: latestDate
                    ))
                }
            }

            return orphans.sorted { $0.totalSize > $1.totalSize }
        }.value
    }

    /// 安全清理指定的孤儿容器内部文件（保留外层元数据壳或整目录安全清除）
    func cleanOrphanContainers(_ entries: [OrphanContainerEntry]) async -> (deletedCount: Int, freedBytes: Int64, failedCount: Int) {
        return await Task.detached(priority: .userInitiated) {
            let fm = FileManager.default
            var deleted = 0
            var freed: Int64 = 0
            var failed = 0

            for entry in entries {
                let lowerId = entry.metadataIdentifier.lowercased()
                guard !Self.protectedPrefixes.contains(where: { lowerId.hasPrefix($0) }) else {
                    continue
                }
                do {
                    try fm.removeItem(atPath: entry.containerPath)
                    deleted += 1
                    freed += entry.totalSize
                } catch {
                    // 若外层目录权限不可删，尝试清空其内部文件
                    if let subs = try? fm.contentsOfDirectory(atPath: entry.containerPath) {
                        var innerSuccess = false
                        for sub in subs where sub != ".com.apple.mobile_container_manager.metadata.plist" {
                            let subPath = (entry.containerPath as NSString).appendingPathComponent(sub)
                            if (try? fm.removeItem(atPath: subPath)) != nil {
                                innerSuccess = true
                            }
                        }
                        if innerSuccess {
                            deleted += 1
                            freed += entry.totalSize
                        } else {
                            failed += 1
                        }
                    } else {
                        failed += 1
                    }
                }
            }

            return (deleted, freed, failed)
        }.value
    }

    private static func normPath(_ path: String) -> String {
        URL(fileURLWithPath: path).resolvingSymlinksInPath().standardizedFileURL.path
    }

    private static func measureDirectory(_ rootPath: String) -> (Int, Int64, Date) {
        let fm = FileManager.default
        guard let en = fm.enumerator(at: URL(fileURLWithPath: rootPath), includingPropertiesForKeys: nil, options: [], errorHandler: { _, _ in true }) else {
            return (0, 0, Date.distantPast)
        }
        var count = 0
        var total: Int64 = 0
        var latest = Date.distantPast
        var seenInodes = Set<FileInodeKey>()

        while let obj = en.nextObject() {
            guard let url = obj as? URL else { continue }
            if url.lastPathComponent == ".com.apple.mobile_container_manager.metadata.plist" { continue }
            guard let st = DiskUsageHelper.statFile(atPath: url.path) else { continue }
            if st.isSymbolicLink {
                en.skipDescendants()
                continue
            }
            guard st.isRegularFile, st.physicalSize > 0 else { continue }
            if st.linkCount > 1, !seenInodes.insert(st.inodeKey).inserted { continue }
            count += 1
            total += st.physicalSize
            if st.modificationDate > latest { latest = st.modificationDate }
        }
        return (count, total, latest)
    }
}
