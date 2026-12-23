//
//  ContainerScanner.swift
//  TrollCleaner
//
//  深度扫描引擎（v1.3.0 APFS 精确统计升级版）：
//  - 使用 DiskUsageHelper (POSIX lstat) 读取真实物理块占用，彻底解决 Telegram 稀疏视频缓存虚高 300GB+ 的问题
//  - 对多容器路径标准化去重、符号链接子树拦截、以及硬链接 (st_dev, st_ino) 去重，杜绝体积重复累加
//

import Foundation

/// 深度扫描进度回调数据结构
struct DeepScanProgress {
    let scannedCount: Int
    let totalBytesFound: Int64
    let visualMediaCount: Int
    let currentDirectory: String
}

final class ContainerScanner {
    static let shared = ContainerScanner()
    private init() {}

    /// 异步深度扫描指定应用的全部容器
    func deepScan(
        app: AppContainerInfo,
        onProgress: @escaping @Sendable (DeepScanProgress) -> Void
    ) async -> AppDeepScanResult {
        return await Task.detached(priority: .userInitiated) {
            let fm = FileManager.default
            var collected: [CacheFileItem] = []
            collected.reserveCapacity(2048)

            var seenInodes = Set<FileInodeKey>()
            var scannedCount = 0
            var totalBytes: Int64 = 0
            var mediaCount = 0
            var lastProgressReport = CFAbsoluteTimeGetCurrent()

            let deduplicatedRoots = DiskUsageHelper.deduplicateRootContainers(app.allRootContainers)

            for (containerLabel, rootPath) in deduplicatedRoots {
                if Task.isCancelled { break }

                let rootURL = URL(fileURLWithPath: rootPath)
                let rootPrefix = rootPath.hasSuffix("/") ? rootPath : rootPath + "/"

                guard let enumerator = fm.enumerator(
                    at: rootURL,
                    includingPropertiesForKeys: [.isSymbolicLinkKey],
                    options: [],
                    errorHandler: { _, _ in true }
                ) else {
                    continue
                }

                while let obj = enumerator.nextObject() {
                    if Task.isCancelled { break }
                    guard let fileURL = obj as? URL else { continue }

                    let fullPath = fileURL.path
                    guard let st = DiskUsageHelper.statFile(atPath: fullPath) else { continue }

                    // 遇到符号链接（尤其是目录软链）直接跳过整个子树，避免死循环或重复统计
                    if st.isSymbolicLink {
                        enumerator.skipDescendants()
                        continue
                    }

                    guard st.isRegularFile else { continue }

                    let fileName = fileURL.lastPathComponent
                    if fileName == ".com.apple.mobile_container_manager.metadata.plist" || fileName == ".DS_Store" {
                        continue
                    }

                    // 仅统计真实占用了物理磁盘空间的文件（过滤 0 字节及纯空洞稀疏文件）
                    let fileSize = st.physicalSize
                    if fileSize <= 0 { continue }

                    // 同一物理 inode 的硬链接仅计入一次，避免 Telegram / 微信跨目录硬链接重复算大小
                    if st.linkCount > 1 {
                        guard seenInodes.insert(st.inodeKey).inserted else { continue }
                    }

                    let relativePath = fullPath.hasPrefix(rootPrefix)
                        ? String(fullPath.dropFirst(rootPrefix.count))
                        : fileName

                    // 1. 魔数穿透识别真实媒体类型
                    let magic = MagicBytesDetector.detect(path: fullPath, fileName: fileName, fileSize: fileSize)

                    // 2. 结合 QQ/微信/通用规则分类与保护分级
                    let classification = AppRuleEngine.classify(
                        profile: app.profile,
                        containerLabel: containerLabel,
                        relativePath: relativePath,
                        fileName: fileName,
                        magic: magic
                    )

                    let item = CacheFileItem(
                        id: fullPath,
                        path: fullPath,
                        relativePath: relativePath,
                        containerLabel: containerLabel,
                        fileName: fileName,
                        size: fileSize,
                        modificationDate: st.modificationDate,
                        mediaKind: magic.kind,
                        detectedExtension: magic.inferredExtension,
                        category: classification.category,
                        safetyLevel: classification.safetyLevel,
                        hintLabel: classification.hintLabel
                    )

                    collected.append(item)
                    scannedCount += 1
                    totalBytes += fileSize
                    if magic.kind.isVisualMedia && classification.safetyLevel != .protected {
                        mediaCount += 1
                    }

                    let now = CFAbsoluteTimeGetCurrent()
                    if now - lastProgressReport >= 0.15 {
                        lastProgressReport = now
                        let dirName = (relativePath as NSString).deletingLastPathComponent
                        onProgress(DeepScanProgress(
                            scannedCount: scannedCount,
                            totalBytesFound: totalBytes,
                            visualMediaCount: mediaCount,
                            currentDirectory: dirName.isEmpty ? containerLabel : dirName
                        ))
                    }
                }
            }

            collected.sort { $0.size > $1.size }

            var updatedApp = app
            updatedApp.isDeepScanned = true
            updatedApp.totalContainerSize = totalBytes

            let result = AppDeepScanResult(
                app: updatedApp,
                allFiles: collected,
                scannedDate: Date(),
                scannedFileCount: scannedCount
            )

            updatedApp.cleanableSize = result.cleanableSize
            updatedApp.visualMediaCount = result.visualMediaItems.count
            updatedApp.visualMediaSize = result.visualMediaItems.reduce(0) { $0 + $1.size }

            return AppDeepScanResult(
                app: updatedApp,
                allFiles: collected,
                scannedDate: result.scannedDate,
                scannedFileCount: scannedCount
            )
        }.value
    }
}
