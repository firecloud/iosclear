//
//  ContainerScanner.swift
//  TrollCleaner
//
//  深度扫描引擎：递归遍历目标 App 的主容器与所有 App Group 共享容器，
//  逐文件调用 MagicBytesDetector 穿透识别真实类型，并由 AppRuleEngine 完成语义归类与保护锁定。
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

            var scannedCount = 0
            var totalBytes: Int64 = 0
            var mediaCount = 0
            var lastProgressReport = CFAbsoluteTimeGetCurrent()

            let keys: [URLResourceKey] = [
                .isRegularFileKey,
                .isSymbolicLinkKey,
                .fileSizeKey,
                .totalFileAllocatedSizeKey,
                .contentModificationDateKey
            ]
            let keySet = Set(keys)

            for (containerLabel, rootPath) in app.allRootContainers {
                if Task.isCancelled { break }

                let rootURL = URL(fileURLWithPath: rootPath)
                let rootPrefix = rootPath.hasSuffix("/") ? rootPath : rootPath + "/"

                guard let enumerator = fm.enumerator(
                    at: rootURL,
                    includingPropertiesForKeys: keys,
                    options: [],
                    errorHandler: { _, _ in true }
                ) else {
                    continue
                }

                while let obj = enumerator.nextObject() {
                    if Task.isCancelled { break }
                    guard let fileURL = obj as? URL else { continue }

                    guard let values = try? fileURL.resourceValues(forKeys: keySet),
                          values.isRegularFile == true,
                          values.isSymbolicLink != true else {
                        continue
                    }

                    let fullPath = fileURL.path
                    let fileName = fileURL.lastPathComponent
                    // 跳过容器元数据隐藏文件，严禁触碰
                    if fileName == ".com.apple.mobile_container_manager.metadata.plist" || fileName == ".DS_Store" {
                        continue
                    }

                    let fileSize = Int64(values.fileSize ?? values.totalFileAllocatedSize ?? 0)
                    // 跳过 0 字节占位空文件
                    if fileSize <= 0 { continue }

                    let relativePath = fullPath.hasPrefix(rootPrefix)
                        ? String(fullPath.dropFirst(rootPrefix.count))
                        : fileName

                    let modDate = values.contentModificationDate ?? Date.distantPast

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
                        modificationDate: modDate,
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

                    // 每 150ms 节流回报一次进度，防止主线程 UI 抖动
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

            // 按体积降序排序，方便优先发现大体积垃圾和视频
            collected.sort { $0.size > $1.size }

            var updatedApp = app
            updatedApp.isDeepScanned = true
            updatedApp.totalContainerSize = totalBytes
            updatedApp.cleanableSize = collected.filter { $0.isDeletable }.reduce(0) { $0 + $1.size }
            let visualItems = collected.filter { $0.mediaKind.isVisualMedia && $0.isDeletable }
            updatedApp.visualMediaCount = visualItems.count
            updatedApp.visualMediaSize = visualItems.reduce(0) { $0 + $1.size }

            return AppDeepScanResult(
                app: updatedApp,
                allFiles: collected,
                scannedDate: Date(),
                scannedFileCount: scannedCount
            )
        }.value
    }
}
