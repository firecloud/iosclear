//
//  PhotoCleanerService.swift
//  TrollCleaner
//
//  系统相册扫描、分类汇总、重复图片/视频查重、缩略图加载与安全移入「最近删除」执行服务
//

import Foundation
import UIKit
import Photos
import AVFoundation
import ImageIO

struct PhotoLibraryScanSnapshot {
    let allAssets: [PhotoAssetItem]
    let totalPhotosCount: Int
    let totalVideosCount: Int
    let totalLibraryBytes: Int64
    let categories: [PhotoCategorySummary]
    let duplicateImageGroups: [DuplicateMediaGroup]
    let duplicateVideoGroups: [DuplicateMediaGroup]
    let scannedDate: Date

    var duplicateImageReclaimableBytes: Int64 {
        duplicateImageGroups.reduce(0) { $0 + $1.reclaimableBytes }
    }

    var duplicateVideoReclaimableBytes: Int64 {
        duplicateVideoGroups.reduce(0) { $0 + $1.reclaimableBytes }
    }

    var duplicateImageRedundantCount: Int {
        duplicateImageGroups.reduce(0) { $0 + $1.redundantItems.count }
    }

    var duplicateVideoRedundantCount: Int {
        duplicateVideoGroups.reduce(0) { $0 + $1.redundantItems.count }
    }
}

final class PhotoCleanerService {
    static let shared = PhotoCleanerService()

    private let imageManager = PHCachingImageManager()
    private let thumbCache = NSCache<NSString, UIImage>()

    private init() {
        thumbCache.countLimit = 500
        thumbCache.totalCostLimit = 60 * 1024 * 1024
        NotificationCenter.default.addObserver(
            forName: UIApplication.didReceiveMemoryWarningNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            self?.thumbCache.removeAllObjects()
        }
    }

    /// 请求完整相册读写权限（支持扫描分类与安全删除）
    func requestAuthorization() async -> PHAuthorizationStatus {
        let current = PHPhotoLibrary.authorizationStatus(for: .readWrite)
        if current == .authorized || current == .limited {
            return current
        }
        return await PHPhotoLibrary.requestAuthorization(for: .readWrite)
    }

    /// 全量扫描系统相册：分类统计 + 重复图片 dHash 查重 + 重复视频查重
    func scanPhotoLibrary(
        sensitivity: DuplicateSensitivity,
        onProgress: @escaping @Sendable (PhotoScanProgress) -> Void
    ) async -> PhotoLibraryScanSnapshot {
        return await Task.detached(priority: .userInitiated) { [weak self] in
            guard let self = self else {
                return PhotoLibraryScanSnapshot(
                    allAssets: [], totalPhotosCount: 0, totalVideosCount: 0, totalLibraryBytes: 0,
                    categories: [], duplicateImageGroups: [], duplicateVideoGroups: [], scannedDate: Date()
                )
            }

            onProgress(PhotoScanProgress(stageText: "正在读取系统相册目录...", progress: 0.05, detailText: "获取全部照片与视频列表"))

            // 1. 预先获取特殊智能相簿的资产 ID 集合（屏幕录制、自拍、人像）
            let screenRecordingIds = self.fetchScreenRecordingAssetIdentifiers()
            let selfieIds = self.fetchAssetIdentifiers(subtype: .smartAlbumSelfPortraits)
            let portraitIds = self.fetchAssetIdentifiers(subtype: .smartAlbumDepthEffect)

            // 2. 拉取全量照片与视频
            let options = PHFetchOptions()
            options.sortDescriptors = [NSSortDescriptor(key: "creationDate", ascending: false)]
            let fetchResult = PHAsset.fetchAssets(with: options)
            let totalCount = fetchResult.count

            var allItems: [PhotoAssetItem] = []
            allItems.reserveCapacity(totalCount)

            var photoItems: [PhotoAssetItem] = []
            var videoItems: [PhotoAssetItem] = []
            var largeVideos: [PhotoAssetItem] = []
            var screenshots: [PhotoAssetItem] = []
            var screenRecordings: [PhotoAssetItem] = []
            var livePhotos: [PhotoAssetItem] = []
            var bursts: [PhotoAssetItem] = []
            var selfies: [PhotoAssetItem] = []
            var portraits: [PhotoAssetItem] = []

            var totalBytes: Int64 = 0
            let largeVideoThreshold: Int64 = CleanerSettingsStore.shared.largeVideoThresholdBytes

            var validAssetIds = Set<String>()
            validAssetIds.reserveCapacity(totalCount)
            var cacheHits = 0

            for idx in 0..<totalCount {
                if Task.isCancelled { break }
                let asset = fetchResult.object(at: idx)
                guard asset.mediaType == .image || asset.mediaType == .video else { continue }

                validAssetIds.insert(asset.localIdentifier)
                let modTs = (asset.modificationDate ?? asset.creationDate ?? Date.distantPast).timeIntervalSince1970
                let cachedFeature = PhotoIndexCache.shared.lookup(id: asset.localIdentifier, modTimestamp: modTs)
                let size = cachedFeature?.fileSize ?? self.exactAssetFileSize(asset)
                totalBytes += size

                let isVideo = (asset.mediaType == .video)
                let isScreenshot = asset.mediaSubtypes.contains(.photoScreenshot)
                let isLive = asset.mediaSubtypes.contains(.photoLive)
                let isBurst = asset.representsBurst || (asset.burstIdentifier != nil)

                let item = PhotoAssetItem(
                    id: asset.localIdentifier,
                    asset: asset,
                    isVideo: isVideo,
                    fileSize: size,
                    pixelWidth: asset.pixelWidth,
                    pixelHeight: asset.pixelHeight,
                    duration: asset.duration,
                    creationDate: asset.creationDate ?? Date.distantPast,
                    isScreenshot: isScreenshot,
                    isLivePhoto: isLive,
                    isBurst: isBurst
                )

                allItems.append(item)

                if isVideo {
                    videoItems.append(item)
                    if size >= largeVideoThreshold {
                        largeVideos.append(item)
                    }
                    let origName = PHAssetResource.assetResources(for: asset).first?.originalFilename.lowercased() ?? ""
                    if screenRecordingIds.contains(asset.localIdentifier) || origName.hasPrefix("rpreplay_") {
                        screenRecordings.append(item)
                    }
                } else {
                    photoItems.append(item)
                    if isScreenshot { screenshots.append(item) }
                    if isLive { livePhotos.append(item) }
                    if isBurst { bursts.append(item) }
                    if selfieIds.contains(asset.localIdentifier) { selfies.append(item) }
                    if portraitIds.contains(asset.localIdentifier) { portraits.append(item) }
                }

                if idx % 150 == 0 || idx == totalCount - 1 {
                    let p = 0.05 + 0.30 * (Double(idx + 1) / Double(max(1, totalCount)))
                    onProgress(PhotoScanProgress(
                        stageText: "正在统计相册分类与占用体积...",
                        progress: p,
                        detailText: "已扫描 \(idx + 1)/\(totalCount) 项 · 共 \(ByteFormatHelper.string(from: totalBytes))"
                    ))
                }
            }

            // 3. 计算所有图片的 64-bit dHash 进行重复/相似检测，同时完成「无意义表情包」与「模糊/全黑废片」视觉识别
            var hashedPhotos: [PhotoDuplicateDetector.HashedPhoto] = []
            hashedPhotos.reserveCapacity(photoItems.count)
            var detectedMemes: [PhotoAssetItem] = []
            var detectedBadQuality: [PhotoAssetItem] = []

            let hashRequestOptions = PHImageRequestOptions()
            hashRequestOptions.isSynchronous = true
            hashRequestOptions.deliveryMode = .fastFormat
            hashRequestOptions.resizeMode = .fast
            hashRequestOptions.isNetworkAccessAllowed = false // 仅分析本地可用缩略图，不消耗流量卡顿

            let hashTargetSize = CGSize(width: 48, height: 48)
            for (idx, item) in photoItems.enumerated() {
                if Task.isCancelled { break }
                let modTs = (item.asset.modificationDate ?? item.creationDate).timeIntervalSince1970
                if let cached = PhotoIndexCache.shared.lookup(id: item.id, modTimestamp: modTs) {
                    cacheHits += 1
                    if let mr = cached.memeReason, !mr.isEmpty {
                        var memeItem = item
                        memeItem.memeReason = mr
                        detectedMemes.append(memeItem)
                    }
                    if let qr = cached.qualityIssueReason, !qr.isEmpty {
                        var badItem = item
                        badItem.qualityIssueReason = qr
                        detectedBadQuality.append(badItem)
                    }
                    if let hash = cached.dHash {
                        let ratio = item.pixelHeight > 0 ? Double(item.pixelWidth) / Double(item.pixelHeight) : 1.0
                        hashedPhotos.append(PhotoDuplicateDetector.HashedPhoto(item: item, hash: hash, aspectRatio: ratio))
                    }
                } else {
                    autoreleasepool {
                        var thumbImg: UIImage?
                        self.imageManager.requestImage(
                            for: item.asset,
                            targetSize: hashTargetSize,
                            contentMode: .aspectFill,
                            options: hashRequestOptions
                        ) { img, _ in
                            thumbImg = img
                        }

                        // 表情包多维视觉识别（动图 / 熊猫头 / 白底梗图 / 小尺寸方图 / 透明贴纸）
                        let uti = PHAssetResource.assetResources(for: item.asset).first?.uniformTypeIdentifier
                        let memeEval = MemeDetectorEngine.evaluatePhotoAsset(
                            asset: item.asset,
                            fileSize: item.fileSize,
                            thumbnail: thumbImg,
                            uniformTypeIdentifier: uti
                        )
                        let memeReason: String? = memeEval.isMeme ? memeEval.reason : nil
                        if let mr = memeReason {
                            var memeItem = item
                            memeItem.memeReason = mr
                            detectedMemes.append(memeItem)
                        }

                        // 模糊/全黑/过曝废片检测
                        let qualityEval = PhotoQualityAnalyzer.evaluate(
                            asset: item.asset,
                            thumbnail: thumbImg,
                            isMeme: memeEval.isMeme
                        )
                        let qualityReason: String? = qualityEval.isBadQuality ? qualityEval.reason : nil
                        if let qr = qualityReason {
                            var badItem = item
                            badItem.qualityIssueReason = qr
                            detectedBadQuality.append(badItem)
                        }

                        let computedHash = thumbImg.flatMap { PhotoDuplicateDetector.computeDHash(for: $0) }
                        if let hash = computedHash {
                            let ratio = item.pixelHeight > 0 ? Double(item.pixelWidth) / Double(item.pixelHeight) : 1.0
                            hashedPhotos.append(PhotoDuplicateDetector.HashedPhoto(
                                item: item,
                                hash: hash,
                                aspectRatio: ratio
                            ))
                        }

                        PhotoIndexCache.shared.store(
                            id: item.id,
                            feature: CachedPhotoFeature(
                                modTimestamp: modTs,
                                fileSize: item.fileSize,
                                dHash: computedHash,
                                memeReason: memeReason,
                                qualityIssueReason: qualityReason
                            )
                        )
                    }
                }

                if idx % 100 == 0 || idx == photoItems.count - 1 {
                    let p = 0.35 + 0.45 * (Double(idx + 1) / Double(max(1, photoItems.count)))
                    onProgress(PhotoScanProgress(
                        stageText: cacheHits > 0 ? "增量加速分析中（已命中缓存 \(cacheHits) 张）..." : "正在查重图片、识别表情包与模糊废片...",
                        progress: p,
                        detailText: "已分析 \(idx + 1)/\(photoItems.count) 张 · 表情包 \(detectedMemes.count) · 废片 \(detectedBadQuality.count)"
                    ))
                }
            }

            onProgress(PhotoScanProgress(stageText: "正在聚类重复与相似图片...", progress: 0.83, detailText: "比对 \(hashedPhotos.count) 张图片指纹"))
            let dupImages = PhotoDuplicateDetector.clusterDuplicateImages(
                hashedPhotos,
                maxHammingDistance: sensitivity.imageHammingThreshold
            )

            // 4. 计算视频封面 dHash 并进行重复视频检测
            var hashedVideos: [PhotoDuplicateDetector.HashedVideo] = []
            hashedVideos.reserveCapacity(videoItems.count)

            for (idx, item) in videoItems.enumerated() {
                if Task.isCancelled { break }
                let modTs = (item.asset.modificationDate ?? item.creationDate).timeIntervalSince1970
                if let cached = PhotoIndexCache.shared.lookup(id: item.id, modTimestamp: modTs) {
                    hashedVideos.append(PhotoDuplicateDetector.HashedVideo(item: item, posterHash: cached.dHash))
                } else {
                    autoreleasepool {
                        var posterImg: UIImage?
                        self.imageManager.requestImage(
                            for: item.asset,
                            targetSize: hashTargetSize,
                            contentMode: .aspectFill,
                            options: hashRequestOptions
                        ) { img, _ in
                            posterImg = img
                        }
                        let hash = posterImg.flatMap { PhotoDuplicateDetector.computeDHash(for: $0) }
                        hashedVideos.append(PhotoDuplicateDetector.HashedVideo(item: item, posterHash: hash))
                        PhotoIndexCache.shared.store(
                            id: item.id,
                            feature: CachedPhotoFeature(
                                modTimestamp: modTs,
                                fileSize: item.fileSize,
                                dHash: hash,
                                memeReason: nil,
                                qualityIssueReason: nil
                            )
                        )
                    }
                }

                if idx % 30 == 0 || idx == videoItems.count - 1 {
                    let p = 0.85 + 0.12 * (Double(idx + 1) / Double(max(1, videoItems.count)))
                    onProgress(PhotoScanProgress(
                        stageText: "正在比对重复视频...",
                        progress: p,
                        detailText: "已分析 \(idx + 1)/\(videoItems.count) 条视频"
                    ))
                }
            }

            // 落盘保存增量索引并清理已删除资产的旧缓存
            if !Task.isCancelled {
                PhotoIndexCache.shared.pruneAndPersist(validIds: validAssetIds)
            }

            let dupVideos = PhotoDuplicateDetector.clusterDuplicateVideos(
                hashedVideos,
                maxHammingDistance: sensitivity.videoHammingThreshold
            )

            // 5. 组装分类汇总（各分类按体积降序排列，最占空间的排前面）
            func makeSummary(_ type: PhotoCategoryType, _ list: [PhotoAssetItem]) -> PhotoCategorySummary {
                let sorted = list.sorted { $0.fileSize > $1.fileSize }
                let sum = sorted.reduce(Int64(0)) { $0 + $1.fileSize }
                return PhotoCategorySummary(type: type, items: sorted, totalSize: sum)
            }

            let categories: [PhotoCategorySummary] = [
                makeSummary(.memes, detectedMemes),
                makeSummary(.badQuality, detectedBadQuality),
                makeSummary(.largeVideos, largeVideos),
                makeSummary(.allVideos, videoItems),
                makeSummary(.screenshots, screenshots),
                makeSummary(.screenRecordings, screenRecordings),
                makeSummary(.livePhotos, livePhotos),
                makeSummary(.bursts, bursts),
                makeSummary(.selfies, selfies),
                makeSummary(.portraits, portraits),
                makeSummary(.allPhotos, photoItems)
            ]

            onProgress(PhotoScanProgress(stageText: "相册扫描完成", progress: 1.0, detailText: "共 \(allItems.count) 项"))

            return PhotoLibraryScanSnapshot(
                allAssets: allItems,
                totalPhotosCount: photoItems.count,
                totalVideosCount: videoItems.count,
                totalLibraryBytes: totalBytes,
                categories: categories,
                duplicateImageGroups: dupImages,
                duplicateVideoGroups: dupVideos,
                scannedDate: Date()
            )
        }.value
    }

    /// 安全删除指定的相册照片/视频（调用 iOS 官方接口移入「最近删除」，自动跳过保护白名单项目）
    func deleteAssets(_ items: [PhotoAssetItem]) async throws -> (deletedIds: Set<String>, freedBytes: Int64) {
        let allowed = items.filter { !WhitelistStore.shared.isProtected($0.id) }
        guard !allowed.isEmpty else { return ([], 0) }
        let phAssets = allowed.map { $0.asset }
        try await PHPhotoLibrary.shared().performChanges {
            PHAssetChangeRequest.deleteAssets(phAssets as NSFastEnumeration)
        }
        let ids = Set(allowed.map { $0.id })
        let freed = allowed.reduce(Int64(0)) { $0 + $1.fileSize }
        return (ids, freed)
    }

    /// 异步加载相册资产缩略图（v1.3.0 修复全黑图问题）：
    /// 1. 改用 .highQualityFormat 精确单次回调，杜绝 .opportunistic 丢回调挂死
    /// 2. 自动规范化 10-bit HDR / Display P3 / CIImage 支撑图为标准 8-bit sRGB，彻底解决部分相册图片全黑
    /// 3. 失败时自动回退 requestImageDataAndOrientation + ImageIO 降采样解码
    func loadThumbnail(for item: PhotoAssetItem, targetPixelSize: CGFloat = 260) async -> UIImage? {
        let key = "\(item.id)_\(Int(targetPixelSize))" as NSString
        if let cached = thumbCache.object(forKey: key) {
            return cached
        }

        let primary: UIImage? = await withCheckedContinuation { continuation in
            let options = PHImageRequestOptions()
            options.deliveryMode = .highQualityFormat
            options.resizeMode = .fast
            options.isNetworkAccessAllowed = true
            options.version = .current

            var didResume = false
            imageManager.requestImage(
                for: item.asset,
                targetSize: CGSize(width: targetPixelSize, height: targetPixelSize),
                contentMode: .aspectFill,
                options: options
            ) { img, _ in
                if !didResume {
                    didResume = true
                    continuation.resume(returning: img)
                }
            }
        }

        if let img = primary, img.size.width > 0, img.size.height > 0 {
            let normalized = Self.normalizeForDisplay(img, maxPixelSize: targetPixelSize * 1.5)
            thumbCache.setObject(normalized, forKey: key)
            return normalized
        }

        // 兜底：对部分 HEIC/RAW/特殊格式，直接拉取原始图像数据经 ImageIO 解码
        if !item.isVideo, let fallback = await loadDownsampledFromRawData(asset: item.asset, maxPixelSize: targetPixelSize) {
            thumbCache.setObject(fallback, forKey: key)
            return fallback
        }

        return nil
    }

    /// 异步加载相册高清原图（优先 ImageIO 降采样 + 标准 sRGB 规范化，彻底杜绝 HDR/长截图超 GPU 纹理全黑）
    func loadHighResImage(for item: PhotoAssetItem) async -> UIImage? {
        // 策略 1：优先取原始图像数据 + ImageIO 安全降采样（自动修正 EXIF 方向且限制最大边 <= 2048px 防长图黑屏）
        if let decoded = await loadDownsampledFromRawData(asset: item.asset, maxPixelSize: 2048) {
            return decoded
        }

        // 策略 2：回退 PHImageManager 标准请求并规范化为 8-bit sRGB
        let img: UIImage? = await withCheckedContinuation { continuation in
            let options = PHImageRequestOptions()
            options.deliveryMode = .highQualityFormat
            options.resizeMode = .fast
            options.isNetworkAccessAllowed = true

            var didResume = false
            imageManager.requestImage(
                for: item.asset,
                targetSize: CGSize(width: 2048, height: 2048),
                contentMode: .aspectFit,
                options: options
            ) { image, _ in
                if !didResume {
                    didResume = true
                    continuation.resume(returning: image)
                }
            }
        }

        if let img = img, img.size.width > 0, img.size.height > 0 {
            return Self.normalizeForDisplay(img, maxPixelSize: 2048)
        }
        return nil
    }

    /// 通过 requestImageDataAndOrientation + ImageIO 解码为标准 8-bit sRGB 位图
    private func loadDownsampledFromRawData(asset: PHAsset, maxPixelSize: CGFloat) async -> UIImage? {
        let rawData: Data? = await withCheckedContinuation { continuation in
            let options = PHImageRequestOptions()
            options.isNetworkAccessAllowed = true
            options.deliveryMode = .highQualityFormat
            options.version = .current

            var didResume = false
            imageManager.requestImageDataAndOrientation(for: asset, options: options) { data, _, _, _ in
                if !didResume {
                    didResume = true
                    continuation.resume(returning: data)
                }
            }
        }

        guard let data = rawData, !data.isEmpty else { return nil }
        return await Task.detached(priority: .utility) {
            let sourceOpts = [kCGImageSourceShouldCache: false] as CFDictionary
            guard let source = CGImageSourceCreateWithData(data as CFData, sourceOpts) else {
                return UIImage(data: data).map { Self.normalizeForDisplay($0, maxPixelSize: maxPixelSize) }
            }
            let thumbOpts: [CFString: Any] = [
                kCGImageSourceCreateThumbnailFromImageAlways: true,
                kCGImageSourceShouldCacheImmediately: true,
                kCGImageSourceCreateThumbnailWithTransform: true,
                kCGImageSourceThumbnailMaxPixelSize: maxPixelSize
            ]
            if let cgImg = CGImageSourceCreateThumbnailAtIndex(source, 0, thumbOpts as CFDictionary) {
                return Self.normalizeForDisplay(UIImage(cgImage: cgImg), maxPixelSize: maxPixelSize)
            }
            return UIImage(data: data).map { Self.normalizeForDisplay($0, maxPixelSize: maxPixelSize) }
        }.value
    }

    /// 强制将可能包含 10-bit HDR / 广色域 / CIImage / 超长尺寸的 UIImage 规范化为标准 8-bit sRGB 图像，
    /// 彻底杜绝 iOS 15 SwiftUI Image(uiImage:) 渲染全黑的问题
    static func normalizeForDisplay(_ image: UIImage, maxPixelSize: CGFloat) -> UIImage {
        let pixelW = image.size.width * image.scale
        let pixelH = image.size.height * image.scale
        guard pixelW > 0, pixelH > 0 else { return image }

        let maxSide = max(pixelW, pixelH)
        let ratio = maxSide > maxPixelSize ? (maxPixelSize / maxSide) : 1.0
        let targetSize = CGSize(width: max(1, floor(pixelW * ratio)), height: max(1, floor(pixelH * ratio)))

        // 若已是标准 8-bit sRGB CGImage 且尺寸安全、无特殊方向，可直接返回避免多余重绘
        if let cg = image.cgImage,
           ratio == 1.0,
           image.imageOrientation == .up,
           cg.bitsPerComponent == 8,
           cg.colorSpace?.name == CGColorSpace.sRGB {
            return image
        }

        let format = UIGraphicsImageRendererFormat()
        format.scale = 1.0
        format.opaque = false
        format.preferredRange = .standard // 强制 8-bit 标准 SDR/sRGB，根治 10-bit HDR 黑屏

        let renderer = UIGraphicsImageRenderer(size: targetSize, format: format)
        return renderer.image { _ in
            image.draw(in: CGRect(origin: .zero, size: targetSize))
        }
    }

    /// 异步加载相册视频 AVPlayerItem
    func loadPlayerItem(for item: PhotoAssetItem) async -> AVPlayerItem? {
        await withCheckedContinuation { continuation in
            let options = PHVideoRequestOptions()
            options.deliveryMode = .automatic
            options.isNetworkAccessAllowed = true

            var didResume = false
            imageManager.requestPlayerItem(forVideo: item.asset, options: options) { playerItem, _ in
                if !didResume {
                    didResume = true
                    continuation.resume(returning: playerItem)
                }
            }
        }
    }

    // MARK: - 内部辅助方法

    private func fetchScreenRecordingAssetIdentifiers() -> Set<String> {
        var ids = Set<String>()
        let collections = PHAssetCollection.fetchAssetCollections(with: .smartAlbum, subtype: .any, options: nil)
        collections.enumerateObjects { collection, _, _ in
            let title = (collection.localizedTitle ?? "").lowercased()
            if title.contains("屏幕录制") || title.contains("screen recording") || title.contains("螢幕錄影") {
                let assets = PHAsset.fetchAssets(in: collection, options: nil)
                assets.enumerateObjects { asset, _, _ in
                    ids.insert(asset.localIdentifier)
                }
            }
        }
        return ids
    }

    private func fetchAssetIdentifiers(subtype: PHAssetCollectionSubtype) -> Set<String> {
        var ids = Set<String>()
        let collections = PHAssetCollection.fetchAssetCollections(with: .smartAlbum, subtype: subtype, options: nil)
        guard let collection = collections.firstObject else { return ids }
        let assets = PHAsset.fetchAssets(in: collection, options: nil)
        assets.enumerateObjects { asset, _, _ in
            ids.insert(asset.localIdentifier)
        }
        return ids
    }

    /// 精确读取 PHAsset 占用的真实字节大小（支持 Live Photo 双资源叠加）
    private func exactAssetFileSize(_ asset: PHAsset) -> Int64 {
        let resources = PHAssetResource.assetResources(for: asset)
        var total: Int64 = 0
        for res in resources {
            if let unsignedInt64 = res.value(forKey: "fileSize") as? CLong {
                total += Int64(unsignedInt64)
            } else if let num = res.value(forKey: "fileSize") as? NSNumber {
                total += num.int64Value
            }
        }
        return total
    }
}
