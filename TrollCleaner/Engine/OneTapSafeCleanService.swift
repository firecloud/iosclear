//
//  OneTapSafeCleanService.swift
//  TrollCleaner
//
//  首页「一键全机安全瘦身」引擎：
//  严格只扫描全机所有 App 的可再生安全缓存（Library/Caches、tmp、WebKit、SplashBoard、
//  运行日志、小程序离线包与开屏广告）以及系统崩溃日志；
//  100% 不触碰任何 Documents 聊天记录、聊天图片/视频与用户白名单文件。
//

import Foundation

struct AppSafeJunkBundle: Identifiable {
    let id: String // bundleIdentifier 或 "system_logs"
    let appName: String
    let bundleId: String
    let appInfo: AppContainerInfo?
    let items: [CacheFileItem]
    let totalSize: Int64
}

struct OneTapScanResult {
    let bundles: [AppSafeJunkBundle]
    let totalSafeBytes: Int64
    let totalFileCount: Int
}

final class OneTapSafeCleanService {
    static let shared = OneTapSafeCleanService()
    private init() {}

    /// 扫描全机纯安全垃圾（仅可再生缓存与广告/小程序/崩溃日志，零误删风险）
    func scanAllSafeJunk(
        apps: [AppContainerInfo],
        onProgress: @escaping @Sendable (String, Double) -> Void
    ) async -> OneTapScanResult {
        return await Task.detached(priority: .userInitiated) {
            let fm = FileManager.default
            var bundles: [AppSafeJunkBundle] = []
            var seenInodes = Set<FileInodeKey>()

            let targetApps: [AppContainerInfo]
            if apps.isEmpty {
                targetApps = AppDiscoveryService.shared.discoverApps(includeSystemApps: false)
            } else {
                targetApps = apps
            }

            let totalApps = max(1, targetApps.count)
            for (idx, app) in targetApps.enumerated() {
                if Task.isCancelled { break }
                if idx % 3 == 0 {
                    onProgress("正在扫描安全缓存 (\(idx + 1)/\(totalApps))：\(app.displayName)", Double(idx) / Double(totalApps) * 0.88)
                }

                var appSafeItems: [CacheFileItem] = []
                guard let dataRoot = app.dataContainerPath, !dataRoot.isEmpty else { continue }

                // 严格限定纯安全可再生子目录 + 微信小程序/开屏广告缓存目录
                let safeSubpaths = [
                    "Library/Caches",
                    "tmp",
                    "Library/WebKit",
                    "Library/SplashBoard",
                    "Library/Logs"
                ]

                let rootPrefix = dataRoot.hasSuffix("/") ? dataRoot : dataRoot + "/"

                for sub in safeSubpaths {
                    let dirPath = (dataRoot as NSString).appendingPathComponent(sub)
                    guard fm.fileExists(atPath: dirPath) else { continue }
                    let dirURL = URL(fileURLWithPath: dirPath)
                    guard let enumerator = fm.enumerator(
                        at: dirURL,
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

                        // 尊重白名单保险箱
                        if WhitelistStore.shared.isProtected(fullPath) { continue }

                        let fileName = fileURL.lastPathComponent
                        if fileName == ".DS_Store" || fileName == ".com.apple.mobile_container_manager.metadata.plist" {
                            continue
                        }

                        let rel = fullPath.hasPrefix(rootPrefix) ? String(fullPath.dropFirst(rootPrefix.count)) : fileName
                        let lowerRel = rel.lowercased()

                        // 对 QQ/微信的 Library/Caches 额外放过可能存放聊天大原图/视频的目录，只收割纯缓存、网页、日志、头像、广告、小程序
                        if app.profile == .qq || app.profile == .tim || app.profile == .wechat {
                            if lowerRel.contains("/chatimg/") || lowerRel.contains("/image_original/") {
                                continue
                            }
                        }

                        let magic = MagicBytesDetector.detect(path: fullPath, fileName: fileName, fileSize: st.physicalSize)
                        // 即使在 Caches 里，如果有受保护特征或数据库文件也跳过（极其保守安全）
                        if magic.kind == .database && !lowerRel.hasPrefix("tmp/") && !lowerRel.contains("webkit") {
                            continue
                        }

                        let cat: CacheCategory = lowerRel.hasPrefix("tmp/") ? .tempFiles :
                            (lowerRel.contains("webkit") || lowerRel.contains("log") ? .webAndLogs :
                                (lowerRel.contains("splash") || lowerRel.contains("ad") || lowerRel.contains("appbrand") ? .miniAppsAndAds : .systemCache))

                        appSafeItems.append(CacheFileItem(
                            id: fullPath,
                            path: fullPath,
                            relativePath: rel,
                            containerLabel: app.displayName,
                            fileName: fileName,
                            size: st.physicalSize,
                            modificationDate: st.modificationDate,
                            mediaKind: magic.kind,
                            detectedExtension: magic.inferredExtension,
                            category: cat,
                            safetyLevel: .safe,
                            hintLabel: "\(cat.rawValue) · \(magic.formatDescription)"
                        ))
                    }
                }

                // 额外专项扫描微信 AppBrand 小程序离线包 & QQ miniapp/cmshow（位于 Documents 下但属于 100% 可再生小程序包）
                if app.profile == .wechat || app.profile == .qq || app.profile == .tim {
                    let docsPath = (dataRoot as NSString).appendingPathComponent("Documents")
                    if let subDirs = try? fm.contentsOfDirectory(atPath: docsPath) {
                        for sub in subDirs {
                            let lowerSub = sub.lowercased()
                            if lowerSub.contains("appbrand") || lowerSub.contains("miniapp") || lowerSub.contains("cmshow") || lowerSub.contains("qcircle") {
                                let targetDir = (docsPath as NSString).appendingPathComponent(sub)
                                Self.collectSafeMiniAppFiles(
                                    in: targetDir,
                                    rootPrefix: rootPrefix,
                                    appName: app.displayName,
                                    seenInodes: &seenInodes,
                                    into: &appSafeItems
                                )
                            }
                        }
                    }
                }

                if !appSafeItems.isEmpty {
                    let sum = appSafeItems.reduce(Int64(0)) { $0 + $1.size }
                    if sum >= 64 * 1024 { // 过滤不足 64KB 的微小条目，界面清爽聚焦
                        bundles.append(AppSafeJunkBundle(
                            id: app.bundleIdentifier,
                            appName: app.displayName,
                            bundleId: app.bundleIdentifier,
                            appInfo: app,
                            items: appSafeItems,
                            totalSize: sum
                        ))
                    }
                }
            }

            // 追加系统崩溃日志与诊断报告
            onProgress("正在检查系统崩溃日志...", 0.94)
            let crashPaths = [
                "/var/mobile/Library/Logs/CrashReporter",
                "/var/mobile/Library/Logs/DiagnosticReports"
            ]
            var crashItems: [CacheFileItem] = []
            for p in crashPaths where fm.fileExists(atPath: p) {
                if let en = fm.enumerator(at: URL(fileURLWithPath: p), includingPropertiesForKeys: nil, options: [], errorHandler: { _, _ in true }) {
                    while let obj = en.nextObject() {
                        guard let url = obj as? URL,
                              let st = DiskUsageHelper.statFile(atPath: url.path),
                              !st.isSymbolicLink, st.isRegularFile, st.physicalSize > 0 else { continue }
                        if WhitelistStore.shared.isProtected(url.path) { continue }
                        crashItems.append(CacheFileItem(
                            id: url.path,
                            path: url.path,
                            relativePath: url.path,
                            containerLabel: "系统崩溃日志",
                            fileName: url.lastPathComponent,
                            size: st.physicalSize,
                            modificationDate: st.modificationDate,
                            mediaKind: .log,
                            detectedExtension: "ips",
                            category: .webAndLogs,
                            safetyLevel: .safe,
                            hintLabel: "系统诊断日志"
                        ))
                    }
                }
            }
            if !crashItems.isEmpty {
                let sum = crashItems.reduce(Int64(0)) { $0 + $1.size }
                bundles.append(AppSafeJunkBundle(
                    id: "__system_crash_logs__",
                    appName: "iOS 系统崩溃与诊断日志",
                    bundleId: "com.apple.crashreporter",
                    appInfo: nil,
                    items: crashItems,
                    totalSize: sum
                ))
            }

            bundles.sort { $0.totalSize > $1.totalSize }
            let grandTotal = bundles.reduce(Int64(0)) { $0 + $1.totalSize }
            let grandCount = bundles.reduce(0) { $0 + $1.items.count }

            onProgress("全机安全缓存扫描完成", 1.0)
            return OneTapScanResult(bundles: bundles, totalSafeBytes: grandTotal, totalFileCount: grandCount)
        }.value
    }

    private static func collectSafeMiniAppFiles(
        in dirPath: String,
        rootPrefix: String,
        appName: String,
        seenInodes: inout Set<FileInodeKey>,
        into result: inout [CacheFileItem]
    ) {
        let fm = FileManager.default
        guard let en = fm.enumerator(at: URL(fileURLWithPath: dirPath), includingPropertiesForKeys: nil, options: [], errorHandler: { _, _ in true }) else {
            return
        }
        while let obj = en.nextObject() {
            guard let url = obj as? URL else { continue }
            let fullPath = url.path
            guard let st = DiskUsageHelper.statFile(atPath: fullPath) else { continue }
            if st.isSymbolicLink {
                en.skipDescendants()
                continue
            }
            guard st.isRegularFile, st.physicalSize > 0 else { continue }
            if st.linkCount > 1, !seenInodes.insert(st.inodeKey).inserted { continue }
            if WhitelistStore.shared.isProtected(fullPath) { continue }

            let name = url.lastPathComponent
            let magic = MagicBytesDetector.detect(path: fullPath, fileName: name, fileSize: st.physicalSize)
            if magic.kind == .database { continue }

            let rel = fullPath.hasPrefix(rootPrefix) ? String(fullPath.dropFirst(rootPrefix.count)) : name
            result.append(CacheFileItem(
                id: fullPath,
                path: fullPath,
                relativePath: rel,
                containerLabel: appName,
                fileName: name,
                size: st.physicalSize,
                modificationDate: st.modificationDate,
                mediaKind: magic.kind,
                detectedExtension: magic.inferredExtension,
                category: .miniAppsAndAds,
                safetyLevel: .safe,
                hintLabel: "小程序离线包 · \(magic.formatDescription)"
            ))
        }
    }
}
