//
//  MediaPreviewService.swift
//  TrollCleaner
//
//  高性能多媒体预览服务：
//  1. 利用 ImageIO 降采样生成图片/动图缩略图（低内存占用，几千张图流畅滑动）
//  2. 针对 QQ/微信无后缀视频，在专属临时目录创建零拷贝 .mp4 符号链接，使 AVFoundation 原生生成封面并直接播放
//  3. 支持一键将缓存中的图片/视频保存到 iOS 系统相册，以及准备带标准扩展名的临时导出链接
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
    private let fm = FileManager.default

    /// 独立隔离的临时预览目录（TrollStore 无沙盒模式下严禁污染 /var/mobile）
    private let previewTempDir: URL = {
        let base = URL(fileURLWithPath: NSTemporaryDirectory(), isDirectory: true)
        return base.appendingPathComponent("TrollCleanerPreview", isDirectory: true)
    }()

    private init() {
        thumbnailCache.countLimit = 400
        thumbnailCache.totalCostLimit = 80 * 1024 * 1024 // 约 80MB 内存上限
        ensureTempDirExists()
    }

    private func ensureTempDirExists() {
        if !fm.fileExists(atPath: previewTempDir.path) {
            try? fm.createDirectory(at: previewTempDir, withIntermediateDirectories: true)
        }
    }

    /// 清理所有临时软链与缓存（应用启动或退出时调用）
    func clearTemporaryFiles() {
        thumbnailCache.removeAllObjects()
        try? fm.removeItem(at: previewTempDir)
        ensureTempDirExists()
    }

    /// 异步生成指定缓存文件的缩略图（图片/GIF 使用 ImageIO 降采样，视频使用软链 + AVAssetImageGenerator）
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
                guard let playableURL = self.playableURL(for: item) else { return nil }
                return self.generateVideoThumbnail(url: playableURL, maxSize: CGSize(width: maxPixelSize, height: maxPixelSize))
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

    /// 获取可供 AVPlayer 播放或系统分享使用的标准后缀 URL
    /// 如果原文件无扩展名或扩展名混淆，自动创建零拷贝符号链接（不占额外磁盘空间）
    func playableURL(for item: CacheFileItem) -> URL? {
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

        ensureTempDirExists()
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
            // 极端情况下软链失败则回退原路径
            return item.url
        }
    }

    /// 读取视频时长（秒）
    func videoDurationSeconds(for item: CacheFileItem) async -> Double? {
        guard item.mediaKind == .video, let url = playableURL(for: item) else { return nil }
        return await Task.detached(priority: .utility) {
            let asset = AVURLAsset(url: url)
            let duration = asset.duration
            let sec = CMTimeGetSeconds(duration)
            return sec.isFinite && sec > 0 ? sec : nil
        }.value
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
            guard let sourceURL = playableURL(for: item) else {
                throw NSError(domain: "TrollCleaner", code: 1003, userInfo: [NSLocalizedDescriptionKey: "无法准备视频文件"])
            }
            // PHAssetChangeRequest 要求真实文件或可读临时副本（部分系统版本不接受指向跨容器的软链）
            let copyURL = previewTempDir.appendingPathComponent("save_\(UUID().uuidString).\(item.detectedExtension ?? "mp4")")
            try? fm.removeItem(at: copyURL)
            try fm.copyItem(at: item.url, to: copyURL)
            defer { try? fm.removeItem(at: copyURL) }

            try await PHPhotoLibrary.shared().performChanges {
                PHAssetChangeRequest.creationRequestForAssetFromVideo(atFileURL: copyURL)
            }
            _ = sourceURL
        } else {
            let data = try Data(contentsOf: item.url)
            try await PHPhotoLibrary.shared().performChanges {
                let request = PHAssetCreationRequest.forAsset()
                request.addResource(with: .photo, data: data, options: nil)
            }
        }
    }

    // MARK: - 内部解码与哈希辅助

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

    private func generateVideoThumbnail(url: URL, maxSize: CGSize) -> UIImage? {
        let asset = AVURLAsset(url: url)
        let generator = AVAssetImageGenerator(asset: asset)
        generator.appliesPreferredTrackTransform = true
        generator.maximumSize = maxSize
        let time = CMTime(seconds: 0.5, preferredTimescale: 600)
        if let cgImage = try? generator.copyCGImage(at: time, actualTime: nil) {
            return UIImage(cgImage: cgImage)
        }
        if let cgImage = try? generator.copyCGImage(at: .zero, actualTime: nil) {
            return UIImage(cgImage: cgImage)
        }
        return nil
    }

    private func shortHash(_ string: String) -> String {
        let digest = SHA256.hash(data: Data(string.utf8))
        return digest.prefix(12).map { String(format: "%02x", $0) }.joined()
    }
}
