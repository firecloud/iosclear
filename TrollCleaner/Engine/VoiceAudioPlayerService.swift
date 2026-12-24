//
//  VoiceAudioPlayerService.swift
//  TrollCleaner
//
//  QQ / 微信语音（SILK v3 / AMR / MP3 / M4A / WAV / AAC）全格式离线试听与转 .m4a 导出服务：
//  - 若为微信/QQ 专有 SILK v3 (.silk / .slk / .aud / 无后缀)：调用 TSSilkDecoder 离线解码为标准 WAV
//  - 若为 AMR / MP3 / M4A / WAV 等：自动复制至 0644 临时目录规避跨容器播放受限
//  - 支持一键转码导出标准 .m4a 音频分享或保存至「文件」
//

import Foundation
import AVFoundation

@MainActor
final class VoiceAudioPlayerController: NSObject, ObservableObject, AVAudioPlayerDelegate {
    @Published var isLoading: Bool = false
    @Published var isPlaying: Bool = false
    @Published var currentTime: Double = 0
    @Published var duration: Double = 0
    @Published var formatBadge: String = ""
    @Published var errorMessage: String?
    @Published var isExportingM4A: Bool = false

    private var player: AVAudioPlayer?
    private var timer: Timer?
    private var preparedPlayableURL: URL?

    private let tempAudioDir: URL = {
        let dir = URL(fileURLWithPath: NSTemporaryDirectory(), isDirectory: true)
            .appendingPathComponent("TrollCleanerAudio", isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        try? FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: dir.path)
        return dir
    }()

    func load(item: CacheFileItem) {
        stop()
        isLoading = true
        errorMessage = nil

        let sourcePath = item.path
        let detectedExt = (item.detectedExtension ?? (item.fileName as NSString).pathExtension).lowercased()
        let outDir = tempAudioDir

        Task {
            let result: (url: URL?, badge: String, error: String?) = await Task.detached(priority: .userInitiated) {
                let fm = FileManager.default
                try? fm.createDirectory(at: outDir, withIntermediateDirectories: true)

                // 1. 优先探测腾讯 SILK v3（无论后缀是 .silk/.slk/.aud 还是无后缀）
                if TSSilkDecoder.isSilkFile(atPath: sourcePath) {
                    let wavURL = outDir.appendingPathComponent("silk_\(UUID().uuidString).wav")
                    var err: NSError?
                    if TSSilkDecoder.decodeSilkFile(atPath: sourcePath, toWavAtPath: wavURL.path, error: &err) {
                        try? fm.setAttributes([.posixPermissions: 0o644], ofItemAtPath: wavURL.path)
                        return (wavURL, "腾讯 SILK v3 已离线解码播放", nil)
                    } else {
                        return (nil, "SILK v3 语音", err?.localizedDescription ?? "SILK 解码失败")
                    }
                }

                // 2. 其他音频（AMR / MP3 / M4A / WAV / AAC / CAF）：复制带标准后缀的 0644 临时副本
                let ext = detectedExt.isEmpty ? "m4a" : detectedExt
                let copyURL = outDir.appendingPathComponent("aud_\(UUID().uuidString).\(ext)")
                do {
                    try fm.copyItem(atPath: sourcePath, toPath: copyURL.path)
                    try? fm.setAttributes([.posixPermissions: 0o644], ofItemAtPath: copyURL.path)
                    return (copyURL, "\(ext.uppercased()) 语音/音频", nil)
                } catch {
                    return (nil, "音频文件", error.localizedDescription)
                }
            }.value

            self.isLoading = false
            self.formatBadge = result.badge

            guard let audioURL = result.url else {
                self.errorMessage = result.error ?? "无法加载该语音文件"
                return
            }

            do {
                let session = AVAudioSession.sharedInstance()
                try? session.setCategory(.playback, mode: .default)
                try? session.setActive(true)

                let audioPlayer = try AVAudioPlayer(contentsOf: audioURL)
                audioPlayer.delegate = self
                audioPlayer.prepareToPlay()
                self.player = audioPlayer
                self.preparedPlayableURL = audioURL
                self.duration = audioPlayer.duration
                self.currentTime = 0
            } catch {
                self.errorMessage = "系统播放器暂不支持直接播放该编码（\(result.badge)），可尝试直接分享导出。"
            }
        }
    }

    func togglePlayPause() {
        guard let player = player else { return }
        if player.isPlaying {
            player.pause()
            isPlaying = false
            stopTimer()
        } else {
            player.play()
            isPlaying = true
            startTimer()
        }
    }

    func seek(to time: Double) {
        guard let player = player else { return }
        player.currentTime = min(max(0, time), duration)
        currentTime = player.currentTime
    }

    func stop() {
        stopTimer()
        player?.stop()
        player = nil
        isPlaying = false
        currentTime = 0
        if let url = preparedPlayableURL {
            try? FileManager.default.removeItem(at: url)
            preparedPlayableURL = nil
        }
    }

    /// 将当前解码后的语音转码导出为通用标准 .m4a 音频文件（方便分享给微信/保存到文件）
    func exportAsM4A() async -> URL? {
        guard let sourceURL = preparedPlayableURL else { return nil }
        isExportingM4A = true
        defer { isExportingM4A = false }

        let outURL = tempAudioDir.appendingPathComponent("voice_export_\(Int(Date().timeIntervalSince1970)).m4a")
        try? FileManager.default.removeItem(at: outURL)

        let asset = AVURLAsset(url: sourceURL)
        guard let exporter = AVAssetExportSession(asset: asset, presetName: AVAssetExportPresetAppleM4A) else {
            return sourceURL
        }
        exporter.outputURL = outURL
        exporter.outputFileType = .m4a

        return await withCheckedContinuation { continuation in
            exporter.exportAsynchronously {
                if exporter.status == .completed {
                    continuation.resume(returning: outURL)
                } else {
                    continuation.resume(returning: sourceURL)
                }
            }
        }
    }

    private func startTimer() {
        stopTimer()
        timer = Timer.scheduledTimer(withTimeInterval: 0.15, repeats: true) { [weak self] _ in
            Task { @MainActor in
                guard let self = self, let p = self.player else { return }
                self.currentTime = p.currentTime
                if !p.isPlaying {
                    self.isPlaying = false
                    self.stopTimer()
                }
            }
        }
    }

    private func stopTimer() {
        timer?.invalidate()
        timer = nil
    }

    nonisolated func audioPlayerDidFinishPlaying(_ player: AVAudioPlayer, successfully flag: Bool) {
        Task { @MainActor in
            self.isPlaying = false
            self.currentTime = 0
            self.stopTimer()
        }
    }
}
