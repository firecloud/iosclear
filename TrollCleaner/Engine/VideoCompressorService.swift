//
//  VideoCompressorService.swift
//  TrollCleaner
//
//  相册大视频 HEVC (H.265) 硬件加速压缩瘦身服务：
//  - 使用 iOS 硬件编码器 AVAssetExportSession 快速压小 4K / 高码率大视频（通常节省 60%~80%）
//  - 支持三档预设：HEVC 1080p 高清 / HEVC 720p 省空间 / H.264 1080p 兼容
//  - 替换原视频时完整保留原视频的 creationDate（拍摄时间）、location（GPS 定位）与收藏状态，
//    并将原视频安全移入系统「最近删除」
//

import Foundation
import Photos
import AVFoundation

enum VideoCompressionPreset: String, CaseIterable, Identifiable {
    case hevc1080p = "HEVC 1080p（推荐·画质无损感）"
    case hevc720p = "HEVC 720p（极致省空间）"
    case h2641080p = "H.264 1080p（通用兼容）"

    var id: String { rawValue }

    var avPresetName: String {
        switch self {
        case .hevc1080p: return AVAssetExportPresetHEVC1920x1080
        case .hevc720p: return AVAssetExportPreset1280x720
        case .h2641080p: return AVAssetExportPreset1920x1080
        }
    }

    var shortNote: String {
        switch self {
        case .hevc1080p: return "H.265 高清编码，兼顾画质与体积，通常省 60%~75%"
        case .hevc720p: return "720p 轻量编码，适合超长录屏或群发视频，通常省 75%~85%"
        case .h2641080p: return "H.264 1080p 编码，适合需要导出给旧设备播放的视频"
        }
    }
}

struct VideoCompressionOutcome {
    let outputURL: URL
    let originalBytes: Int64
    let compressedBytes: Int64

    var savedBytes: Int64 {
        max(0, originalBytes - compressedBytes)
    }

    var savedPercentage: Int {
        guard originalBytes > 0 else { return 0 }
        return max(0, Int(round(Double(savedBytes) / Double(originalBytes) * 100.0)))
    }
}

@MainActor
final class VideoCompressorController: ObservableObject {
    @Published var isCompressing: Bool = false
    @Published var progress: Double = 0
    @Published var statusText: String = "选择压缩方案并开始硬件瘦身"
    @Published var outcome: VideoCompressionOutcome?
    @Published var errorMessage: String?
    @Published var isReplacingOriginal: Bool = false

    private var exportSession: AVAssetExportSession?
    private var progressTimer: Timer?

    private let tempDir: URL = {
        let dir = URL(fileURLWithPath: NSTemporaryDirectory(), isDirectory: true)
            .appendingPathComponent("TrollCleanerVideoCompress", isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        try? FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: dir.path)
        return dir
    }()

    func startCompression(for item: PhotoAssetItem, preset: VideoCompressionPreset) {
        cancel()
        isCompressing = true
        IdleTimerGuard.shared.beginKeepAwake()
        progress = 0.02
        statusText = "正在读取原视频轨道..."
        errorMessage = nil
        outcome = nil

        Task {
            guard let avAsset = await loadAVAsset(for: item.asset) else {
                self.isCompressing = false
                self.errorMessage = "无法读取该视频文件（可能位于 iCloud 且未下载到本地）"
                return
            }

            // 如果设备不支持目标 HEVC preset，自动降级为最高画质或 1080p
            let compatiblePresets = AVAssetExportSession.exportPresets(compatibleWith: avAsset)
            let chosenPreset: String
            if compatiblePresets.contains(preset.avPresetName) {
                chosenPreset = preset.avPresetName
            } else if compatiblePresets.contains(AVAssetExportPresetHEVCHighestQuality) {
                chosenPreset = AVAssetExportPresetHEVCHighestQuality
            } else if compatiblePresets.contains(AVAssetExportPreset1920x1080) {
                chosenPreset = AVAssetExportPreset1920x1080
            } else {
                chosenPreset = AVAssetExportPresetMediumQuality
            }

            guard let session = AVAssetExportSession(asset: avAsset, presetName: chosenPreset) else {
                self.isCompressing = false
                self.errorMessage = "系统无法为该视频创建硬件转码会话"
                return
            }

            let outURL = tempDir.appendingPathComponent("compressed_\(UUID().uuidString).mp4")
            try? FileManager.default.removeItem(at: outURL)

            session.outputURL = outURL
            session.outputFileType = .mp4
            session.shouldOptimizeForNetworkUse = true
            self.exportSession = session
            self.statusText = "正在硬件加速转码压缩..."

            startProgressPolling()

            await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
                session.exportAsynchronously {
                    continuation.resume()
                }
            }

            stopProgressPolling()
            IdleTimerGuard.shared.endKeepAwake()
            self.isCompressing = false

            if session.status == .completed {
                let compSize = DiskUsageHelper.statFile(atPath: outURL.path)?.physicalSize
                    ?? ((try? FileManager.default.attributesOfItem(atPath: outURL.path)[.size] as? Int64) ?? 0)
                self.progress = 1.0
                self.statusText = "压缩完成，请先预览确认画质再决定是否替换原视频"
                self.outcome = VideoCompressionOutcome(
                    outputURL: outURL,
                    originalBytes: item.fileSize,
                    compressedBytes: compSize
                )
            } else if session.status == .cancelled {
                self.statusText = "已取消压缩"
                try? FileManager.default.removeItem(at: outURL)
            } else {
                self.errorMessage = session.error?.localizedDescription ?? "视频转码失败"
                try? FileManager.default.removeItem(at: outURL)
            }
        }
    }

    /// 保存压缩后视频到相册（完整保留拍摄日期/定位/收藏），并将原大视频安全移入「最近删除」
    func saveAndReplaceOriginal(
        originalItem: PhotoAssetItem,
        deleteOriginal: Bool,
        photoVM: PhotoCleanerViewModel
    ) async throws -> Int64 {
        guard let out = outcome else {
            throw NSError(domain: "VideoCompressor", code: 1, userInfo: [NSLocalizedDescriptionKey: "没有可保存的压缩视频"])
        }
        isReplacingOriginal = true
        defer { isReplacingOriginal = false }

        let origDate = originalItem.asset.creationDate
        let origLocation = originalItem.asset.location
        let origFavorite = originalItem.asset.isFavorite

        try await PHPhotoLibrary.shared().performChanges {
            let creation = PHAssetCreationRequest.forAsset()
            creation.addResource(with: .video, fileURL: out.outputURL, options: nil)
            creation.creationDate = origDate
            creation.location = origLocation
            creation.isFavorite = origFavorite

            if deleteOriginal {
                PHAssetChangeRequest.deleteAssets([originalItem.asset] as NSFastEnumeration)
            }
        }

        cleanupTempOutput()

        if deleteOriginal {
            // 记录节省空间至账本并通知刷新
            let saved = out.savedBytes
            StorageLedgerStore.shared.recordClean(moduleTitle: "视频 HEVC 压缩瘦身", deletedCount: 1, freedBytes: saved)
            photoVM.totalFreedBytesInSession += saved
            return saved
        }
        return 0
    }

    /// 针对 QQ / 微信等 App 缓存大视频执行 HEVC 硬件压缩（压缩后可一键存相册并删原缓存）
    func startCacheVideoCompression(for item: CacheFileItem, preset: VideoCompressionPreset) {
        cancel()
        isCompressing = true
        IdleTimerGuard.shared.beginKeepAwake()
        progress = 0.02
        statusText = "正在准备聊天缓存视频轨道..."
        errorMessage = nil
        outcome = nil

        Task {
            guard let playableURL = await MediaPreviewService.shared.preparePlayableVideoURL(for: item) else {
                IdleTimerGuard.shared.endKeepAwake()
                self.isCompressing = false
                self.errorMessage = "无法读取该缓存视频流"
                return
            }

            let avAsset = AVURLAsset(url: playableURL)
            let compatiblePresets = AVAssetExportSession.exportPresets(compatibleWith: avAsset)
            let chosenPreset: String
            if compatiblePresets.contains(preset.avPresetName) {
                chosenPreset = preset.avPresetName
            } else if compatiblePresets.contains(AVAssetExportPresetHEVCHighestQuality) {
                chosenPreset = AVAssetExportPresetHEVCHighestQuality
            } else if compatiblePresets.contains(AVAssetExportPreset1920x1080) {
                chosenPreset = AVAssetExportPreset1920x1080
            } else {
                chosenPreset = AVAssetExportPresetMediumQuality
            }

            guard let session = AVAssetExportSession(asset: avAsset, presetName: chosenPreset) else {
                IdleTimerGuard.shared.endKeepAwake()
                self.isCompressing = false
                self.errorMessage = "无法为该缓存视频创建硬件转码会话"
                return
            }

            let outURL = tempDir.appendingPathComponent("cache_comp_\(UUID().uuidString).mp4")
            try? FileManager.default.removeItem(at: outURL)

            session.outputURL = outURL
            session.outputFileType = .mp4
            session.shouldOptimizeForNetworkUse = true
            self.exportSession = session
            self.statusText = "正在硬件加速压缩聊天视频..."
            startProgressPolling()

            await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
                session.exportAsynchronously { continuation.resume() }
            }

            stopProgressPolling()
            IdleTimerGuard.shared.endKeepAwake()
            self.isCompressing = false

            if session.status == .completed {
                let compSize = DiskUsageHelper.statFile(atPath: outURL.path)?.physicalSize
                    ?? ((try? FileManager.default.attributesOfItem(atPath: outURL.path)[.size] as? Int64) ?? 0)
                self.progress = 1.0
                self.statusText = "压缩完成，可先预览确认画质再保存至相册"
                self.outcome = VideoCompressionOutcome(
                    outputURL: outURL,
                    originalBytes: item.size,
                    compressedBytes: compSize
                )
            } else if session.status == .cancelled {
                self.statusText = "已取消压缩"
                try? FileManager.default.removeItem(at: outURL)
            } else {
                self.errorMessage = session.error?.localizedDescription ?? "视频转码失败"
                try? FileManager.default.removeItem(at: outURL)
            }
        }
    }

    /// 将压缩后的缓存视频存入系统相册（并可选择同时删除原大缓存释放空间）
    func saveCompressedCacheVideo(
        originalItem: CacheFileItem,
        deleteOriginalCache: Bool
    ) async throws -> Int64 {
        guard let out = outcome else {
            throw NSError(domain: "VideoCompressor", code: 2, userInfo: [NSLocalizedDescriptionKey: "没有可保存的压缩视频"])
        }
        isReplacingOriginal = true
        defer { isReplacingOriginal = false }

        let status = await PHPhotoLibrary.requestAuthorization(for: .addOnly)
        guard status == .authorized || status == .limited else {
            throw NSError(domain: "VideoCompressor", code: 3, userInfo: [NSLocalizedDescriptionKey: "未获得相册写入权限"])
        }

        try await PHPhotoLibrary.shared().performChanges {
            let req = PHAssetCreationRequest.forAsset()
            req.addResource(with: .video, fileURL: out.outputURL, options: nil)
            req.creationDate = originalItem.modificationDate
        }

        let savedBytes = out.savedBytes
        cleanupTempOutput()

        if deleteOriginalCache {
            _ = await CleanerService.shared.deleteFiles([originalItem])
            StorageLedgerStore.shared.recordClean(moduleTitle: "聊天视频压缩瘦身", deletedCount: 1, freedBytes: savedBytes)
            return savedBytes
        }
        return 0
    }

    /// 供批量排队压缩使用的异步单条相册视频压缩（压缩并替换原视频，返回净节省字节数）
    func compressAndReplaceSingleAlbumVideo(
        item: PhotoAssetItem,
        preset: VideoCompressionPreset
    ) async throws -> (savedBytes: Int64, skipped: Bool) {
        guard !WhitelistStore.shared.isProtected(item.id) else {
            return (0, true)
        }
        guard let avAsset = await loadAVAsset(for: item.asset) else {
            throw NSError(domain: "VideoCompressor", code: 4, userInfo: [NSLocalizedDescriptionKey: "无法读取视频轨道"])
        }
        let compatiblePresets = AVAssetExportSession.exportPresets(compatibleWith: avAsset)
        let chosenPreset = compatiblePresets.contains(preset.avPresetName)
            ? preset.avPresetName
            : (compatiblePresets.contains(AVAssetExportPresetHEVCHighestQuality) ? AVAssetExportPresetHEVCHighestQuality : AVAssetExportPreset1920x1080)

        guard let session = AVAssetExportSession(asset: avAsset, presetName: chosenPreset) else {
            throw NSError(domain: "VideoCompressor", code: 5, userInfo: [NSLocalizedDescriptionKey: "创建转码会话失败"])
        }

        let outURL = tempDir.appendingPathComponent("batch_\(UUID().uuidString).mp4")
        try? FileManager.default.removeItem(at: outURL)
        defer { try? FileManager.default.removeItem(at: outURL) }

        session.outputURL = outURL
        session.outputFileType = .mp4
        session.shouldOptimizeForNetworkUse = true
        self.exportSession = session
        startProgressPolling()

        await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
            session.exportAsynchronously { continuation.resume() }
        }
        stopProgressPolling()

        guard session.status == .completed else {
            throw session.error ?? NSError(domain: "VideoCompressor", code: 6, userInfo: [NSLocalizedDescriptionKey: "转码中断或失败"])
        }

        let compSize = DiskUsageHelper.statFile(atPath: outURL.path)?.physicalSize
            ?? ((try? FileManager.default.attributesOfItem(atPath: outURL.path)[.size] as? Int64) ?? 0)
        // 如果压完没有至少省出 12%，跳过替换避免画质白损
        guard compSize > 0 && compSize < Int64(Double(item.fileSize) * 0.88) else {
            return (0, true)
        }

        let origDate = item.asset.creationDate
        let origLoc = item.asset.location
        let origFav = item.asset.isFavorite

        try await PHPhotoLibrary.shared().performChanges {
            let creation = PHAssetCreationRequest.forAsset()
            creation.addResource(with: .video, fileURL: outURL, options: nil)
            creation.creationDate = origDate
            creation.location = origLoc
            creation.isFavorite = origFav
            PHAssetChangeRequest.deleteAssets([item.asset] as NSFastEnumeration)
        }

        return (max(0, item.fileSize - compSize), false)
    }

    func cancel() {
        stopProgressPolling()
        if isCompressing {
            IdleTimerGuard.shared.endKeepAwake()
        }
        exportSession?.cancelExport()
        exportSession = nil
        isCompressing = false
    }

    func cleanupTempOutput() {
        if let url = outcome?.outputURL {
            try? FileManager.default.removeItem(at: url)
        }
        outcome = nil
    }

    private func startProgressPolling() {
        stopProgressPolling()
        progressTimer = Timer.scheduledTimer(withTimeInterval: 0.15, repeats: true) { [weak self] _ in
            Task { @MainActor in
                guard let self = self, let s = self.exportSession else { return }
                self.progress = Double(s.progress)
            }
        }
    }

    private func stopProgressPolling() {
        progressTimer?.invalidate()
        progressTimer = nil
    }

    private func loadAVAsset(for phAsset: PHAsset) async -> AVAsset? {
        await withCheckedContinuation { continuation in
            let opts = PHVideoRequestOptions()
            opts.version = .current
            opts.deliveryMode = .highQualityFormat
            opts.isNetworkAccessAllowed = true
            var didResume = false
            PHImageManager.default().requestAVAsset(forVideo: phAsset, options: opts) { asset, _, _ in
                if !didResume {
                    didResume = true
                    continuation.resume(returning: asset)
                }
            }
        }
    }
}
