//
//  SystemDeepCleanerService.swift
//  TrollCleaner
//
//  TrollStore 专属深度清理服务（v1.2.0）：
//  1. 全机大文件雷达：跨全部 App 容器揪出 >= 20MB 的大视频、大压缩包与残留 .ipa/.tipa 安装包
//  2. iOS 系统级垃圾专清：崩溃诊断日志、OTA 系统更新缓存包、共享下载残留
//

import Foundation

/// 带有来源 App 信息的大文件雷达条目
struct BigFileRadarItem: Identifiable, Hashable {
    let id: String
    let appName: String
    let appBundleId: String
    let file: CacheFileItem

    var size: Int64 { file.size }

    func hash(into hasher: inout Hasher) {
        hasher.combine(id)
    }

    static func == (lhs: BigFileRadarItem, rhs: BigFileRadarItem) -> Bool {
        lhs.id == rhs.id
    }
}

/// 系统级安全垃圾分组（崩溃日志 / OTA 更新包残留 / 残留安装包）
struct SystemJunkGroup: Identifiable {
    let id: String
    let title: String
    let subtitle: String
    let systemIcon: String
    let items: [CacheFileItem]

    var totalSize: Int64 {
        items.reduce(0) { $0 + $1.size }
    }
}

struct RadarScanResult {
    let bigFiles: [BigFileRadarItem]
    let systemJunkGroups: [SystemJunkGroup]
    let scannedAppCount: Int
}

final class SystemDeepCleanerService {
    static let shared = SystemDeepCleanerService()
    private init() {}

    /// 扫描全机大文件（默认 >= 20MB）+ 巨魔系统级垃圾（崩溃日志 / OTA 升级残留 / 残留 .ipa .tipa）
    func scanBigFilesAndSystemJunk(
        apps: [AppContainerInfo],
        minFileSizeBytes: Int64 = 20 * 1024 * 1024,
        onProgress: @escaping @Sendable (String, Double) -> Void
    ) async -> RadarScanResult {
        return await Task.detached(priority: .userInitiated) {
            let fm = FileManager.default
            var bigFiles: [BigFileRadarItem] = []
            var residualPackages: [CacheFileItem] = []
            var seenInodes = Set<FileInodeKey>()

            // 1. 扫描所有应用容器，抓出大文件与残留 .ipa/.tipa 安装包（使用 APFS 真实物理大小 + 硬链接去重）
            let totalApps = max(1, apps.count)
            for (idx, app) in apps.enumerated() {
                if Task.isCancelled { break }
                if idx % 3 == 0 {
                    onProgress("正在扫描大文件 (\(idx + 1)/\(totalApps))：\(app.displayName)", Double(idx) / Double(totalApps) * 0.8)
                }

                let roots = DiskUsageHelper.deduplicateRootContainers(app.allRootContainers)
                for (containerLabel, rootPath) in roots {
                    let rootURL = URL(fileURLWithPath: rootPath)
                    let rootPrefix = rootPath.hasSuffix("/") ? rootPath : rootPath + "/"

                    guard let enumerator = fm.enumerator(
                        at: rootURL,
                        includingPropertiesForKeys: [.isSymbolicLinkKey],
                        options: [],
                        errorHandler: { _, _ in true }
                    ) else { continue }

                    while let obj = enumerator.nextObject() {
                        if Task.isCancelled { break }
                        guard let fileURL = obj as? URL else { continue }
                        let fullPath = fileURL.path
                        guard let st = DiskUsageHelper.statFile(atPath: fullPath) else { continue }

                        if st.isSymbolicLink {
                            enumerator.skipDescendants()
                            continue
                        }
                        guard st.isRegularFile, st.physicalSize > 0 else { continue }

                        if st.linkCount > 1 {
                            guard seenInodes.insert(st.inodeKey).inserted else { continue }
                        }

                        let size = st.physicalSize
                        let fileName = fileURL.lastPathComponent
                        let ext = (fileName as NSString).pathExtension.lowercased()
                        let isPackage = (ext == "ipa" || ext == "tipa" || ext == "deb")

                        // 只处理真实物理占用达标的大文件或残留安装包
                        guard size >= minFileSizeBytes || (isPackage && size >= 1 * 1024 * 1024) else { continue }

                        let rel = fullPath.hasPrefix(rootPrefix) ? String(fullPath.dropFirst(rootPrefix.count)) : fileName
                        let modDate = st.modificationDate

                        let magic = MagicBytesDetector.detect(path: fullPath, fileName: fileName, fileSize: size)
                        let cls = AppRuleEngine.classify(
                            profile: app.profile,
                            containerLabel: containerLabel,
                            relativePath: rel,
                            fileName: fileName,
                            magic: magic
                        )

                        // 严禁把核心受保护数据库列进大文件清理清单
                        guard cls.safetyLevel != .protected else { continue }

                        let item = CacheFileItem(
                            id: fullPath,
                            path: fullPath,
                            relativePath: rel,
                            containerLabel: "\(app.displayName) · \(containerLabel)",
                            fileName: fileName,
                            size: size,
                            modificationDate: modDate,
                            mediaKind: magic.kind,
                            detectedExtension: magic.inferredExtension,
                            category: cls.category,
                            safetyLevel: cls.safetyLevel,
                            hintLabel: "\(app.displayName) · \(cls.hintLabel)"
                        )

                        if isPackage {
                            residualPackages.append(item)
                        }
                        if size >= minFileSizeBytes {
                            bigFiles.append(BigFileRadarItem(
                                id: fullPath,
                                appName: app.displayName,
                                appBundleId: app.bundleIdentifier,
                                file: item
                            ))
                        }
                    }
                }
            }

            // 2. 扫描巨魔专属系统级垃圾目录
            onProgress("正在扫描系统崩溃日志与 OTA 升级缓存...", 0.88)

            let crashLogPaths = [
                "/var/mobile/Library/Logs/CrashReporter",
                "/var/mobile/Library/Logs/DiagnosticReports",
                "/var/mobile/Library/Logs/AppleSupport"
            ]
            let crashItems = Self.scanSystemDirectoryFiles(paths: crashLogPaths, label: "系统日志", category: .webAndLogs)

            let otaPaths = [
                "/var/MobileSoftwareUpdate",
                "/var/mobile/Library/AssetsV2/com_apple_MobileAsset_SoftwareUpdate",
                "/var/mobile/Library/AssetsV2/com_apple_MobileAsset_MobileSoftwareUpdate"
            ]
            let otaItems = Self.scanSystemDirectoryFiles(paths: otaPaths, label: "OTA升级包", category: .systemCache)

            // 扫描 /var/mobile/Downloads 与 /var/mobile/Media/Downloads 中残留的 .ipa / .tipa
            let downloadDirs = [
                "/var/mobile/Downloads",
                "/var/mobile/Documents"
            ]
            let extraDownloads = Self.scanSystemDirectoryFiles(paths: downloadDirs, label: "本地下载", category: .receivedFiles)
                .filter {
                    let e = ($0.fileName as NSString).pathExtension.lowercased()
                    return e == "ipa" || e == "tipa" || e == "deb"
                }
            residualPackages.append(contentsOf: extraDownloads)

            // 去重安装包
            var seenPkg = Set<String>()
            let uniquePackages = residualPackages.filter { seenPkg.insert($0.path).inserted }
                .sorted { $0.size > $1.size }

            let systemGroups: [SystemJunkGroup] = [
                SystemJunkGroup(
                    id: "sys_ota",
                    title: "OTA 系统更新包缓存",
                    subtitle: "iOS 后台偷下载的固件更新残留，清理可省数 GB 且防误升级",
                    systemIcon: "arrow.down.circle.fill",
                    items: otaItems
                ),
                SystemJunkGroup(
                    id: "sys_crash",
                    title: "系统崩溃日志与诊断报告",
                    subtitle: "CrashReporter / DiagnosticReports 历史日志，可完全安全清理",
                    systemIcon: "doc.plaintext.fill",
                    items: crashItems
                ),
                SystemJunkGroup(
                    id: "sys_packages",
                    title: "残留 .ipa / .tipa 安装包",
                    subtitle: "微信/QQ 接收或下载后遗忘删除的巨魔安装包文件",
                    systemIcon: "shippingbox.fill",
                    items: uniquePackages
                )
            ]

            bigFiles.sort { $0.size > $1.size }
            onProgress("雷达扫描完成", 1.0)

            return RadarScanResult(
                bigFiles: bigFiles,
                systemJunkGroups: systemGroups,
                scannedAppCount: apps.count
            )
        }.value
    }

    private static func scanSystemDirectoryFiles(paths: [String], label: String, category: CacheCategory) -> [CacheFileItem] {
        let fm = FileManager.default
        var results: [CacheFileItem] = []
        var seenInodes = Set<FileInodeKey>()

        for rootPath in paths {
            guard fm.fileExists(atPath: rootPath) else { continue }
            let rootURL = URL(fileURLWithPath: rootPath)
            guard let enumerator = fm.enumerator(
                at: rootURL,
                includingPropertiesForKeys: [.isSymbolicLinkKey],
                options: [],
                errorHandler: { _, _ in true }
            ) else { continue }

            while let obj = enumerator.nextObject() {
                guard let fileURL = obj as? URL else { continue }
                let fullPath = fileURL.path
                guard let st = DiskUsageHelper.statFile(atPath: fullPath) else { continue }
                if st.isSymbolicLink {
                    enumerator.skipDescendants()
                    continue
                }
                guard st.isRegularFile, st.physicalSize > 0 else { continue }
                if st.linkCount > 1 {
                    guard seenInodes.insert(st.inodeKey).inserted else { continue }
                }

                let size = st.physicalSize
                let fileName = fileURL.lastPathComponent
                let modDate = st.modificationDate
                let magic = MagicBytesDetector.detect(path: fullPath, fileName: fileName, fileSize: size)

                results.append(CacheFileItem(
                    id: fullPath,
                    path: fullPath,
                    relativePath: fullPath,
                    containerLabel: label,
                    fileName: fileName,
                    size: size,
                    modificationDate: modDate,
                    mediaKind: magic.kind,
                    detectedExtension: magic.inferredExtension,
                    category: category,
                    safetyLevel: .safe,
                    hintLabel: "\(label) · \(magic.formatDescription)"
                ))
            }
        }
        return results.sorted { $0.size > $1.size }
    }
}
