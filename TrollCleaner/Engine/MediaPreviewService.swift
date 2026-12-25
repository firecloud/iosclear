//
//  MediaPreviewService.swift
//  TrollCleaner
//
//  高性能多媒体预览服务（v1.2.0 零阻塞重构版）：
//  1. 彻底移除 Swift 协作线程池上的 DispatchSemaphore 阻塞，改用独立低优先级 OperationQueue，
//     保证主线程与点击打勾交互永远毫秒级响应
//  2. 缩略图与视频时长在同一次解码中联合返回，避免重复打开 AVURLAsset
//  3. QQ/微信视频三重缩略图保障：伴生封面快查 -> 零拷贝软链 -> 80MB内 0644 临时抓帧并即时清理
//

import Foundation
import UIKit
import ImageIO
import AVFoundation
import Photos
import CryptoKit

struct MediaThumbnailPayload {
    let image: UIImage?
    let durationText: String?
}

final class MediaPreviewService {
    static let shared = MediaPreviewService()

    private let thumbnailCache = NSCache<NSString, UIImage>()
    private let durationCache = NSCache<NSString, NSString>()
    private let fm = FileManager.default

    /// 独立后台解码队列（完全隔离于 Swift Concurrency 协作线程池，绝不拖慢 UI 与点击调度）
    private let decodeQueue: OperationQueue = {
        let q = OperationQueue()
        q.name = "com.firecloud.trollcleaner.mediadecode"
        q.maxConcurrentOperationCount = 2
        q.qualityOfService = .utility
        return q
    }()

    /// 独立隔离的临时预览目录（0755 权限，确保 mediaserverd 可读）
    private let previewTempDir: URL = {
        let base = URL(fileURLWithPath: NSTemporaryDirectory(), isDirectory: true)
        return base.appendingPathComponent("TrollCleanerPreview", isDirectory: true)
    }()

    /// 播放专用临时副本目录（退出预览或切后台自动回收）
    private let playbackTempDir: URL = {
        let base = URL(fileURLWithPath: NSTemporaryDirectory(), isDirectory: true)
        return base.appendingPathComponent("TrollCleanerPlayback", isDirectory: true)
    }()

    private init() {
        thumbnailCache.countLimit = 500
        thumbnailCache.totalCostLimit = 70 * 1024 * 1024
        durationCache.countLimit = 1500
        ensureTempDirsExist()
        NotificationCenter.default.addObserver(
            forName: UIApplication.didReceiveMemoryWarningNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            self?.thumbnailCache.removeAllObjects()
        }
    }

    private func ensureTempDirsExist() {
        for dir in [previewTempDir, playbackTempDir] {
            if !fm.fileExists(atPath: dir.path) {
                try? fm.createDirectory(at: dir, withIntermediateDirectories: true)
            }
            try? fm.setAttributes([.posixPermissions: 0o755], ofItemAtPath: dir.path)
        }
    }

    func clearTemporaryFiles() {
        decodeQueue.cancelAllOperations()
        thumbnailCache.removeAllObjects()
        durationCache.removeAllObjects()
        try? fm.removeItem(at: previewTempDir)
        try? fm.removeItem(at: playbackTempDir)
        ensureTempDirsExist()
    }

    func clearPlaybackTempFiles() {
        try? fm.removeItem(at: playbackTempDir)
        ensureTempDirsExist()
    }

    /// 联合异步加载缩略图 + 视频时长（零阻塞协作线程池，支持 SwiftUI .task 取消）
    func loadThumbnailPayload(for item: CacheFileItem, maxPixelSize: CGFloat = 260) async -> MediaThumbnailPayload {
        let cacheKey = "\(item.path)_\(Int(maxPixelSize))" as NSString
        let durKey = item.path as NSString

        if let cachedImg = thumbnailCache.object(forKey: cacheKey) {
            let cachedDur = durationCache.object(forKey: durKey) as String?
            return MediaThumbnailPayload(image: cachedImg, durationText: cachedDur)
        }

        if Task.isCancelled {
            return MediaThumbnailPayload(image: nil, durationText: nil)
        }

        return await withCheckedContinuation { continuation in
            let op = BlockOperation()
            op.addExecutionBlock { [weak self, weak op] in
                guard let self = self, op?.isCancelled == false else {
                    continuation.resume(returning: MediaThumbnailPayload(image: nil, durationText: nil))
                    return
                }

                let result: MediaThumbnailPayload
                switch item.mediaKind {
                case .image, .gif:
                    let img = self.downsampleImage(at: item.url, maxPixelSize: maxPixelSize)
                    result = MediaThumbnailPayload(image: img, durationText: nil)
                case .video:
                    let (img, durStr) = self.extractVideoThumbnailAndDuration(for: item, maxPixelSize: maxPixelSize)
                    result = MediaThumbnailPayload(image: img, durationText: durStr)
                default:
                    result = MediaThumbnailPayload(image: nil, durationText: nil)
                }

                if let img = result.image {
                    let cost = Int(img.size.width * img.size.height * 4)
                    self.thumbnailCache.setObject(img, forKey: cacheKey, cost: cost)
                }
                if let dur = result.durationText, !dur.isEmpty {
                    self.durationCache.setObject(dur as NSString, forKey: durKey)
                }
                continuation.resume(returning: result)
            }
            decodeQueue.addOperation(op)
        }
    }

    /// 兼容旧调用：仅取缩略图
    func loadThumbnail(for item: CacheFileItem, maxPixelSize: CGFloat = 260) async -> UIImage? {
        await loadThumbnailPayload(for: item, maxPixelSize: maxPixelSize).image
    }

    static func formatDuration(_ seconds: Double) -> String {
        guard seconds.isFinite && seconds > 0 else { return "" }
        let total = Int(round(seconds))
        let h = total / 3600
        let m = (total % 3600) / 60
        let s = total % 60
        if h > 0 {
            return String(format: "%d:%02d:%02d", h, m, s)
        }
        return String(format: "%02d:%02d", m, s)
    }

    /// 异步加载全屏高清图片（强制规范化为标准 8-bit sRGB，杜绝长截图与 10-bit HEIC 黑屏）
    func loadFullImage(for item: CacheFileItem) async -> UIImage? {
        await Task.detached(priority: .userInitiated) { [weak self] in
            guard let self = self else { return nil }
            if let downsampled = self.downsampleImage(at: item.url, maxPixelSize: 2048) {
                return PhotoCleanerService.normalizeForDisplay(downsampled, maxPixelSize: 2048)
            }
            if let raw = UIImage(contentsOfFile: item.path) {
                return PhotoCleanerService.normalizeForDisplay(raw, maxPixelSize: 2048)
            }
            return nil
        }.value
    }

    /// 异步准备 100% 可供 AVPlayer 播放的视频 URL
    func preparePlayableVideoURL(for item: CacheFileItem) async -> URL? {
        await Task.detached(priority: .userInitiated) { [weak self] in
            guard let self = self else { return nil }
            if let sym = self.symlinkURL(for: item) {
                let asset = AVURLAsset(url: sym)
                if asset.isPlayable && !asset.tracks(withMediaType: .video).isEmpty {
                    return sym
                }
            }
            return self.createReadableTempCopy(for: item, in: self.playbackTempDir)
        }.value
    }

    func playableURL(for item: CacheFileItem) -> URL? {
        symlinkURL(for: item) ?? item.url
    }

    func saveToPhotoLibrary(item: CacheFileItem) async throws {
        guard item.mediaKind.isVisualMedia else {
            throw NSError(domain: "TrollCleaner", code: 1001, userInfo: [NSLocalizedDescriptionKey: "仅支持将图片或视频保存到相册"])
        }

        let status = await PHPhotoLibrary.requestAuthorization(for: .addOnly)
        guard status == .authorized || status == .limited else {
            throw NSError(domain: "TrollCleaner", code: 1002, userInfo: [NSLocalizedDescriptionKey: "未获得相册写入权限，请在系统设置中开启"])
        }

        if item.mediaKind == .video {
            ensureTempDirsExist()
            let copyURL = previewTempDir.appendingPathComponent("save_\(UUID().uuidString).\(item.detectedExtension ?? "mp4")")
            try? fm.removeItem(at: copyURL)
            try fm.copyItem(at: item.url, to: copyURL)
            try? fm.setAttributes([.posixPermissions: 0o644], ofItemAtPath: copyURL.path)
            defer { try? fm.removeItem(at: copyURL) }

            try await PHPhotoLibrary.shared().performChanges {
                PHAssetChangeRequest.creationRequestForAssetFromVideo(atFileURL: copyURL)
            }
        } else {
            let data = try Data(contentsOf: item.url)
            try await PHPhotoLibrary.shared().performChanges {
                let request = PHAssetCreationRequest.forAsset()
                request.addResource(with: .photo, data: data, options: nil)
            }
        }
    }

    // MARK: - QQ / 微信视频缩略图三重可靠解码（低 I/O 占用）

    private func extractVideoThumbnailAndDuration(for item: CacheFileItem, maxPixelSize: CGFloat) -> (UIImage?, String?) {
        // 策略 1：极速查找 QQ / 微信同目录伴生封面图（秒出图、0 视频解码耗时）
        if let companion = findCompanionVideoPoster(for: item),
           let img = downsampleImage(at: companion, maxPixelSize: maxPixelSize) {
            // 尝试顺便读一下软链时长（轻量头部读取）
            var durStr: String?
            if let sym = symlinkURL(for: item) {
                let d = CMTimeGetSeconds(AVURLAsset(url: sym).duration)
                if d.isFinite && d > 0 { durStr = Self.formatDuration(d) }
            }
            return (img, durStr)
        }

        let targetSize = CGSize(width: maxPixelSize, height: maxPixelSize)

        // 策略 2：通过零拷贝带后缀软链使用 AVAssetImageGenerator 解码关键帧
        if let symURL = symlinkURL(for: item),
           let (thumb, duration) = generateVideoThumbnailAndDuration(url: symURL, maxSize: targetSize) {
            return (thumb, duration.map { Self.formatDuration($0) })
        }

        // 策略 3：软链跨容器受限时，对 <= 80MB 视频拷贝 0644 临时副本抓完封面立刻删除副本（避免超大视频挤爆磁盘 I/O）
        if item.size <= 80 * 1024 * 1024,
           let tempCopy = createReadableTempCopy(for: item, in: previewTempDir) {
            defer { try? fm.removeItem(at: tempCopy) }
            if let (thumb, duration) = generateVideoThumbnailAndDuration(url: tempCopy, maxSize: targetSize) {
                return (thumb, duration.map { Self.formatDuration($0) })
            }
        }

        return (nil, nil)
    }

    private func findCompanionVideoPoster(for item: CacheFileItem) -> URL? {
        let dir = (item.path as NSString).deletingLastPathComponent
        let baseName = (item.fileName as NSString).deletingPathExtension
        guard !baseName.isEmpty else { return nil }

        let candidates = [
            "\(baseName).video_thum",
            "\(baseName).jpg",
            "\(baseName).jpeg",
            "\(baseName).png",
            "\(baseName)_thumb.jpg",
            "\(baseName)_cover.jpg",
            "\(baseName).thumb"
        ]

        for name in candidates {
            let full = (dir as NSString).appendingPathComponent(name)
            if full != item.path && fm.fileExists(atPath: full) {
                return URL(fileURLWithPath: full)
            }
        }
        return nil
    }

    private func symlinkURL(for item: CacheFileItem) -> URL? {
        let currentExt = (item.fileName as NSString).pathExtension.lowercased()
        let desiredExt = (item.detectedExtension ?? (item.mediaKind == .video ? "mp4" : "jpg")).lowercased()

        let standardPlayableVideoExts: Set<String> = ["mp4", "mov", "m4v"]
        let standardImageExts: Set<String> = ["jpg", "jpeg", "png", "gif", "webp", "heic"]

        if item.mediaKind == .video && standardPlayableVideoExts.contains(currentExt) {
            return item.url
        }
        if (item.mediaKind == .image || item.mediaKind == .gif) && standardImageExts.contains(currentExt) {
            return item.url
        }

        ensureTempDirsExist()
        let hashName = shortHash(item.path)
        let ext = desiredExt.isEmpty ? (item.mediaKind == .video ? "mp4" : "dat") : desiredExt
        let linkURL = previewTempDir.appendingPathComponent("\(hashName).\(ext)")

        if fm.fileExists(atPath: linkURL.path) {
            return linkURL
        }

        do {
            try fm.createSymbolicLink(at: linkURL, withDestinationURL: item.url)
            return linkURL
        } catch {
            return nil
        }
    }

    private func createReadableTempCopy(for item: CacheFileItem, in directory: URL) -> URL? {
        ensureTempDirsExist()
        let ext = (item.detectedExtension ?? "mp4").lowercased()
        let copyURL = directory.appendingPathComponent("vid_\(shortHash(item.path)).\(ext.isEmpty ? "mp4" : ext)")
        if fm.fileExists(atPath: copyURL.path) {
            return copyURL
        }
        do {
            try fm.copyItem(at: item.url, to: copyURL)
            try? fm.setAttributes([.posixPermissions: 0o644], ofItemAtPath: copyURL.path)
            return copyURL
        } catch {
            return nil
        }
    }

    private func downsampleImage(at url: URL, maxPixelSize: CGFloat) -> UIImage? {
        let sourceOptions = [kCGImageSourceShouldCache: false] as CFDictionary
        guard let source = CGImageSourceCreateWithURL(url as CFURL, sourceOptions) else {
            return nil
        }

        let downsampleOptions: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceShouldCacheImmediately: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceThumbnailMaxPixelSize: maxPixelSize
        ]

        guard let cgImage = CGImageSourceCreateThumbnailAtIndex(source, 0, downsampleOptions as CFDictionary) else {
            return nil
        }
        return UIImage(cgImage: cgImage)
    }

    private func generateVideoThumbnailAndDuration(url: URL, maxSize: CGSize) -> (UIImage, Double?)? {
        let asset = AVURLAsset(url: url, options: [AVURLAssetPreferPreciseDurationAndTimingKey: false])
        let durationSec = CMTimeGetSeconds(asset.duration)
        let validDuration = (durationSec.isFinite && durationSec > 0) ? durationSec : nil

        let generator = AVAssetImageGenerator(asset: asset)
        generator.appliesPreferredTrackTransform = true
        generator.maximumSize = maxSize
        generator.requestedTimeToleranceBefore = .positiveInfinity
        generator.requestedTimeToleranceAfter = .positiveInfinity

        let probeTimes: [CMTime] = [
            CMTime(seconds: min(1.0, (validDuration ?? 1.0) * 0.15), preferredTimescale: 600),
            .zero
        ]

        for t in probeTimes {
            if let cgImage = try? generator.copyCGImage(at: t, actualTime: nil) {
                return (UIImage(cgImage: cgImage), validDuration)
            }
        }
        return nil
    }

    private func shortHash(_ string: String) -> String {
        let digest = SHA256.hash(data: Data(string.utf8))
        return digest.prefix(12).map { String(format: "%02x", $0) }.joined()
    }
}
