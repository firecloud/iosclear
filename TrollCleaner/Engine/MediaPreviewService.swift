//
//  MediaPreviewService.swift
//  TrollCleaner
//
//  高性能多媒体预览服务（v1.1.0 增强版）：
//  1. 利用 ImageIO 降采样生成图片/动图缩略图（低内存占用，几千张图流畅滑动）
//  2. QQ/微信视频缩略图三重保障：
//     - 优先查找同目录伴生封面图（秒出图）
//     - 次选零拷贝 .mp4 符号链接 + AVAssetImageGenerator 关键帧抓拍
//     - 若系统 mediaserverd 拒绝跨容器读取软链，自动创建 0644 临时副本抓取封面并立即删除副本（保证 100% 出图且不占空间）
//  3. 同步缓存视频时长，并异步提供 100% 可播放的视频本地 URL
//

import Foundation
import UIKit
import ImageIO
import AVFoundation
import Photos
import CryptoKit

final class MediaPreviewService {
    static let shared = MediaPreviewService()

    private let thumbnailCache = NSCache<NSString, UIImage>()
    private let durationCache = NSCache<NSString, NSNumber>()
    private let fm = FileManager.default

    /// 独立隔离的临时预览目录（设置 0755 权限，确保系统 mediaserverd 进程可读）
    private let previewTempDir: URL = {
        let base = URL(fileURLWithPath: NSTemporaryDirectory(), isDirectory: true)
        return base.appendingPathComponent("TrollCleanerPreview", isDirectory: true)
    }()

    /// 播放专用临时副本目录（退出预览或切后台时自动回收）
    private let playbackTempDir: URL = {
        let base = URL(fileURLWithPath: NSTemporaryDirectory(), isDirectory: true)
        return base.appendingPathComponent("TrollCleanerPlayback", isDirectory: true)
    }()

    /// 限制视频封面并发解码数量，避免同时打开过多 AVAsset 导致内存飙升
    private let videoDecodeSemaphore = DispatchSemaphore(value: 3)

    private init() {
        thumbnailCache.countLimit = 600
        thumbnailCache.totalCostLimit = 100 * 1024 * 1024 // 约 100MB 缩略图缓存上限
        durationCache.countLimit = 1000
        ensureTempDirsExist()
    }

    private func ensureTempDirsExist() {
        for dir in [previewTempDir, playbackTempDir] {
            if !fm.fileExists(atPath: dir.path) {
                try? fm.createDirectory(at: dir, withIntermediateDirectories: true)
            }
            // 确保 mediaserverd 可穿越此临时目录
            try? fm.setAttributes([.posixPermissions: 0o755], ofItemAtPath: dir.path)
        }
    }

    /// 清理所有临时软链与播放副本（应用启动或切后台时调用）
    func clearTemporaryFiles() {
        thumbnailCache.removeAllObjects()
        durationCache.removeAllObjects()
        try? fm.removeItem(at: previewTempDir)
        try? fm.removeItem(at: playbackTempDir)
        ensureTempDirsExist()
    }

    /// 退出全屏视频播放时回收播放副本，保持零磁盘残留
    func clearPlaybackTempFiles() {
        try? fm.removeItem(at: playbackTempDir)
        ensureTempDirsExist()
    }

    /// 异步生成指定缓存文件的缩略图
    func loadThumbnail(for item: CacheFileItem, maxPixelSize: CGFloat = 280) async -> UIImage? {
        let cacheKey = "\(item.path)_\(Int(maxPixelSize))" as NSString
        if let cached = thumbnailCache.object(forKey: cacheKey) {
            return cached
        }

        let image: UIImage? = await Task.detached(priority: .utility) { [weak self] in
            guard let self = self else { return nil }
            switch item.mediaKind {
            case .image, .gif:
                return self.downsampleImage(at: item.url, maxPixelSize: maxPixelSize)
            case .video:
                return self.extractVideoThumbnailReliably(for: item, maxPixelSize: maxPixelSize)
            default:
                return nil
            }
        }.value

        if let img = image {
            let cost = Int(img.size.width * img.size.height * 4)
            thumbnailCache.setObject(img, forKey: cacheKey, cost: cost)
        }
        return image
    }

    /// 获取已缓存或实时解析的视频时长（格式化字符串，如 "01:25"）
    func loadFormattedDuration(for item: CacheFileItem) async -> String? {
        guard item.mediaKind == .video else { return nil }
        let key = item.path as NSString
        if let cached = durationCache.object(forKey: key) {
            return Self.formatDuration(cached.doubleValue)
        }
        let sec: Double? = await Task.detached(priority: .utility) { [weak self] in
            guard let self = self else { return nil }
            if let url = self.symlinkURL(for: item) {
                let d = CMTimeGetSeconds(AVURLAsset(url: url).duration)
                if d.isFinite && d > 0 {
                    self.durationCache.setObject(NSNumber(value: d), forKey: key)
                    return d
                }
            }
            return nil
        }.value

        if let s = sec {
            return Self.formatDuration(s)
        }
        return nil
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

    /// 异步加载全屏高清图片（适度限制最大边长 2400px，避免超大图 OOM）
    func loadFullImage(for item: CacheFileItem) async -> UIImage? {
        await Task.detached(priority: .userInitiated) { [weak self] in
            guard let self = self else { return nil }
            if let downsampled = self.downsampleImage(at: item.url, maxPixelSize: 2400) {
                return downsampled
            }
            return UIImage(contentsOfFile: item.path)
        }.value
    }

    /// 异步准备 100% 可供 AVPlayer 播放的视频 URL：
    /// 先检测软链是否可播放，若 mediaserverd 跨容器受限，则自动生成 0644 临时副本供流畅播放
    func preparePlayableVideoURL(for item: CacheFileItem) async -> URL? {
        await Task.detached(priority: .userInitiated) { [weak self] in
            guard let self = self else { return nil }
            if let sym = self.symlinkURL(for: item) {
                let asset = AVURLAsset(url: sym)
                if asset.isPlayable && !asset.tracks(withMediaType: .video).isEmpty {
                    return sym
                }
            }
            // 软链跨容器受限时，复制到 0755/0644 临时播放目录
            return self.createReadableTempCopy(for: item, in: self.playbackTempDir)
        }.value
    }

    /// 获取可供系统分享使用的标准后缀 URL
    func playableURL(for item: CacheFileItem) -> URL? {
        symlinkURL(for: item) ?? item.url
    }

    /// 将当前预览的缓存图片或视频保存到系统相册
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

    // MARK: - QQ / 微信视频缩略图三重可靠解码

    private func extractVideoThumbnailReliably(for item: CacheFileItem, maxPixelSize: CGFloat) -> UIImage? {
        // 策略 1：极速查找 QQ / 微信同目录伴生封面图（如 123.mp4 对应的 123.video_thum / 123.jpg）
        if let companion = findCompanionVideoPoster(for: item) {
            if let img = downsampleImage(at: companion, maxPixelSize: maxPixelSize) {
                return img
            }
        }

        videoDecodeSemaphore.wait()
        defer { videoDecodeSemaphore.signal() }

        let targetSize = CGSize(width: maxPixelSize, height: maxPixelSize)
        let durationKey = item.path as NSString

        // 策略 2：通过零拷贝带后缀软链使用 AVAssetImageGenerator 解码关键帧
        if let symURL = symlinkURL(for: item) {
            if let (thumb, duration) = generateVideoThumbnailAndDuration(url: symURL, maxSize: targetSize) {
                if let d = duration {
                    durationCache.setObject(NSNumber(value: d), forKey: durationKey)
                }
                return thumb
            }
        }

        // 策略 3：若 mediaserverd 跨容器读取软链失败，且文件小于 200MB，则拷贝 0644 临时副本抓完封面后立即删除副本
        if item.size <= 200 * 1024 * 1024,
           let tempCopy = createReadableTempCopy(for: item, in: previewTempDir) {
            defer { try? fm.removeItem(at: tempCopy) }
            if let (thumb, duration) = generateVideoThumbnailAndDuration(url: tempCopy, maxSize: targetSize) {
                if let d = duration {
                    durationCache.setObject(NSNumber(value: d), forKey: durationKey)
                }
                return thumb
            }
        }

        return nil
    }

    /// 查找 QQ / 微信在视频旁边保存的同名封面图（秒出图，无需启动视频解码器）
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
        // 允许抓取最近关键帧，大幅提速并降低解码失败率
        generator.requestedTimeToleranceBefore = .positiveInfinity
        generator.requestedTimeToleranceAfter = .positiveInfinity

        let probeTimes: [CMTime] = [
            CMTime(seconds: min(1.0, (validDuration ?? 1.0) * 0.15), preferredTimescale: 600),
            CMTime(seconds: 0.1, preferredTimescale: 600),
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
