//
//  MediaPreviewSheet.swift
//  TrollCleaner
//
//  全能全屏缓存预览器（v2.0.0 旗舰完全体）：
//  - 图片 / GIF：8-bit sRGB 高清解码、双指缩放、浅灰衬底防透明黑字变黑、一键存相册
//  - 视频：零拷贝软链 + 跨容器 0644 自动降级原生播放
//  - 语音（QQ/微信 SILK v3 / AMR / MP3 / M4A / WAV）：内置离线解码试听播放器 + 一键转 .m4a 导出
//  - 文档（PDF/Word/Excel/PPT/TXT）：内置原生 QuickLook 在线翻页预览
//  - 压缩包（ZIP/IPA/TIPA）：零解压直接列出内部文件与体积清单
//  - 保护白名单：底部一键加入/移出防误删保险箱
//

import SwiftUI
import AVKit

struct MediaPreviewSheet: View {
    let item: CacheFileItem
    let onDelete: (CacheFileItem) -> Void

    @Environment(\.dismiss) private var dismiss
    @ObservedObject private var whitelist = WhitelistStore.shared
    @StateObject private var voicePlayer = VoiceAudioPlayerController()

    @State private var fullImage: UIImage?
    @State private var isLoadingMedia: Bool = true
    @State private var player: AVPlayer?
    @State private var videoErrorText: String?

    @State private var zipEntries: [ZipEntryInfo] = []
    @State private var isLoadingZip: Bool = false
    @State private var quickLookURL: URL?
    @State private var showQuickLook: Bool = false

    @State private var zoomScale: CGFloat = 1.0
    @State private var lastZoomScale: CGFloat = 1.0
    @State private var showInfoPanel: Bool = false
    @State private var showShareSheet: Bool = false
    @State private var shareURL: URL?
    @State private var showDeleteConfirm: Bool = false

    @State private var isSavingPhoto: Bool = false
    @State private var alertTitle: String = ""
    @State private var alertMessage: String?

    private static let dateFormatter: DateFormatter = {
        let f = DateFormatter()
        f.dateFormat = "yyyy-MM-dd HH:mm:ss"
        return f
    }()

    private var isWhitelisted: Bool {
        whitelist.isProtected(item.path)
    }

    private var isZipLike: Bool {
        let ext = (item.detectedExtension ?? (item.fileName as NSString).pathExtension).lowercased()
        return item.mediaKind == .archive || ["zip", "ipa", "tipa", "docx", "xlsx", "pptx"].contains(ext)
    }

    private var supportsQuickLook: Bool {
        let ext = (item.detectedExtension ?? (item.fileName as NSString).pathExtension).lowercased()
        let qlExts: Set<String> = ["pdf", "doc", "docx", "xls", "xlsx", "ppt", "pptx", "txt", "rtf", "csv", "md", "pages", "numbers", "key", "html"]
        return item.mediaKind == .document || qlExts.contains(ext)
    }

    var body: some View {
        NavigationView {
            ZStack {
                Color.black.ignoresSafeArea()

                VStack(spacing: 0) {
                    previewContent
                        .frame(maxWidth: .infinity, maxHeight: .infinity)

                    if showInfoPanel {
                        infoDrawer
                            .transition(.move(edge: .bottom).combined(with: .opacity))
                    }

                    bottomActionBar
                }
            }
            .navigationTitle(item.mediaKind.rawValue + "预览")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .navigationBarLeading) {
                    Button("关闭") {
                        cleanupPlayers()
                        dismiss()
                    }
                    .foregroundColor(.white)
                }

                ToolbarItem(placement: .navigationBarTrailing) {
                    Button(action: {
                        withAnimation(.easeInOut(duration: 0.2)) {
                            showInfoPanel.toggle()
                        }
                    }) {
                        Image(systemName: showInfoPanel ? "info.circle.fill" : "info.circle")
                            .foregroundColor(.white)
                    }
                }
            }
        }
        .navigationViewStyle(.stack)
        .preferredColorScheme(.dark)
        .onAppear(perform: loadMedia)
        .onDisappear {
            cleanupPlayers()
        }
        .sheet(isPresented: $showShareSheet) {
            if let url = shareURL {
                ShareSheet(activityItems: [url])
            }
        }
        .sheet(isPresented: $showQuickLook) {
            if let qlURL = quickLookURL {
                QuickLookPreviewSheet(fileURL: qlURL)
            }
        }
        .alert("确认删除此缓存文件？", isPresented: $showDeleteConfirm) {
            Button("永久删除 (\(item.formattedSize))", role: .destructive) {
                cleanupPlayers()
                onDelete(item)
                dismiss()
            }
            Button("取消", role: .cancel) {}
        } message: {
            Text(item.relativePath)
        }
        .alert(alertTitle, isPresented: Binding(
            get: { alertMessage != nil },
            set: { if !$0 { alertMessage = nil } }
        )) {
            Button("好的", role: .cancel) {}
        } message: {
            Text(alertMessage ?? "")
        }
    }

    // MARK: - 主预览画布

    @ViewBuilder
    private var previewContent: some View {
        if item.mediaKind == .video {
            if let player = player {
                VideoPlayer(player: player)
                    .onAppear { player.play() }
            } else if let err = videoErrorText {
                VStack(spacing: 12) {
                    Image(systemName: "video.slash")
                        .font(.largeTitle)
                        .foregroundColor(.orange)
                    Text(err)
                        .font(.subheadline)
                        .foregroundColor(.white.opacity(0.8))
                        .multilineTextAlignment(.center)
                        .padding(.horizontal)
                }
            } else {
                ProgressView("正在准备视频流...")
                    .tint(.white)
                    .foregroundColor(.white)
            }
        } else if item.mediaKind == .image || item.mediaKind == .gif {
            if let image = fullImage {
                GeometryReader { geo in
                    ScrollView([.horizontal, .vertical], showsIndicators: false) {
                        Image(uiImage: image)
                            .resizable()
                            .aspectRatio(contentMode: .fit)
                            .background(Color(white: 0.92))
                            .frame(
                                width: geo.size.width * zoomScale,
                                height: geo.size.height * zoomScale
                            )
                            .gesture(
                                MagnificationGesture()
                                    .onChanged { value in
                                        let next = lastZoomScale * value
                                        zoomScale = min(max(next, 1.0), 5.0)
                                    }
                                    .onEnded { _ in lastZoomScale = zoomScale }
                            )
                            .onTapGesture(count: 2) {
                                withAnimation(.spring()) {
                                    if zoomScale > 1.05 {
                                        zoomScale = 1.0
                                        lastZoomScale = 1.0
                                    } else {
                                        zoomScale = 2.5
                                        lastZoomScale = 2.5
                                    }
                                }
                            }
                    }
                }
            } else if isLoadingMedia {
                ProgressView("正在解码图片...")
                    .tint(.white)
                    .foregroundColor(.white)
            } else {
                VStack(spacing: 10) {
                    Image(systemName: "photo.fill")
                        .font(.largeTitle)
                        .foregroundColor(.gray)
                    Text("无法直接解码此图片，可能是加密或损坏缓存")
                        .font(.subheadline)
                        .foregroundColor(.secondary)
                }
            }
        } else if item.mediaKind == .audio {
            // QQ / 微信语音（含 SILK v3 离线解码）试听播放器
            voicePlayerCard
        } else {
            // 文档在线 QuickLook 预览 + ZIP 压缩包目录透视
            documentAndArchivePreview
        }
    }

    // MARK: - 语音试听与转 M4A 卡片

    private var voicePlayerCard: some View {
        VStack(spacing: 20) {
            ZStack {
                Circle()
                    .fill(Color.orange.opacity(0.2))
                    .frame(width: 96, height: 96)
                Image(systemName: voicePlayer.isPlaying ? "waveform" : "mic.fill")
                    .font(.system(size: 40))
                    .foregroundColor(.orange)
            }

            VStack(spacing: 6) {
                Text(item.fileName)
                    .font(.headline)
                    .foregroundColor(.white)
                    .lineLimit(2)
                    .multilineTextAlignment(.center)
                    .padding(.horizontal, 24)

                Text(voicePlayer.formatBadge.isEmpty ? item.hintLabel : voicePlayer.formatBadge)
                    .font(.caption.weight(.semibold))
                    .padding(.horizontal, 10)
                    .padding(.vertical, 4)
                    .background(Color.orange.opacity(0.22))
                    .foregroundColor(.orange)
                    .cornerRadius(8)
            }

            if voicePlayer.isLoading {
                ProgressView("正在离线解码语音（支持腾讯 SILK v3 / AMR）...")
                    .tint(.white)
                    .foregroundColor(.white)
            } else if let err = voicePlayer.errorMessage {
                Text(err)
                    .font(.caption)
                    .foregroundColor(.orange)
                    .multilineTextAlignment(.center)
                    .padding(.horizontal, 28)
            } else {
                VStack(spacing: 12) {
                    Slider(
                        value: Binding(
                            get: { voicePlayer.currentTime },
                            set: { voicePlayer.seek(to: $0) }
                        ),
                        in: 0...max(0.1, voicePlayer.duration)
                    )
                    .tint(.orange)
                    .padding(.horizontal, 28)

                    HStack {
                        Text(MediaPreviewService.formatDuration(voicePlayer.currentTime).isEmpty ? "00:00" : MediaPreviewService.formatDuration(voicePlayer.currentTime))
                        Spacer()
                        Text(MediaPreviewService.formatDuration(voicePlayer.duration).isEmpty ? "00:00" : MediaPreviewService.formatDuration(voicePlayer.duration))
                    }
                    .font(.caption.monospacedDigit())
                    .foregroundColor(.gray)
                    .padding(.horizontal, 30)

                    HStack(spacing: 24) {
                        Button(action: { voicePlayer.togglePlayPause() }) {
                            HStack(spacing: 8) {
                                Image(systemName: voicePlayer.isPlaying ? "pause.fill" : "play.fill")
                                Text(voicePlayer.isPlaying ? "暂停试听" : "播放语音")
                                    .fontWeight(.semibold)
                            }
                            .padding(.horizontal, 24)
                            .padding(.vertical, 12)
                            .background(Color.orange)
                            .foregroundColor(.white)
                            .cornerRadius(24)
                        }

                        Button(action: exportVoiceM4A) {
                            HStack(spacing: 6) {
                                if voicePlayer.isExportingM4A {
                                    ProgressView().tint(.white).scaleEffect(0.8)
                                } else {
                                    Image(systemName: "arrow.down.doc.fill")
                                }
                                Text("转 M4A 导出")
                                    .fontWeight(.semibold)
                            }
                            .padding(.horizontal, 18)
                            .padding(.vertical, 12)
                            .background(Color.white.opacity(0.16))
                            .foregroundColor(.white)
                            .cornerRadius(24)
                        }
                        .disabled(voicePlayer.isExportingM4A)
                    }
                }
            }
        }
        .padding(.vertical, 24)
    }

    // MARK: - 文档 QuickLook 与 ZIP 压缩包内容透视

    private var documentAndArchivePreview: some View {
        ScrollView {
            VStack(spacing: 16) {
                Image(systemName: item.mediaKind.systemIcon)
                    .font(.system(size: 52))
                    .foregroundColor(item.mediaKind.badgeColor)
                    .padding(.top, 28)

                Text(item.fileName)
                    .font(.headline)
                    .foregroundColor(.white)
                    .multilineTextAlignment(.center)
                    .padding(.horizontal, 24)

                Text("\(item.hintLabel) · \(item.formattedSize)")
                    .font(.subheadline)
                    .foregroundColor(.gray)

                // 原生 QuickLook 文档在线预览按钮
                if supportsQuickLook {
                    Button(action: openQuickLook) {
                        HStack(spacing: 8) {
                            Image(systemName: "doc.text.magnifyingglass")
                            Text("原生在线翻看文档内容 (QuickLook)")
                                .fontWeight(.semibold)
                        }
                        .padding(.horizontal, 22)
                        .padding(.vertical, 12)
                        .background(Color.teal)
                        .foregroundColor(.white)
                        .cornerRadius(12)
                    }
                }

                // 压缩包内部文件清单（无需解压直接查看里面有什么！）
                if isZipLike {
                    VStack(alignment: .leading, spacing: 8) {
                        HStack {
                            Label("压缩包内部文件清单 (\(zipEntries.count))", systemImage: "archivebox.fill")
                                .font(.subheadline.weight(.semibold))
                                .foregroundColor(.white)
                            Spacer()
                            if isLoadingZip { ProgressView().scaleEffect(0.8).tint(.white) }
                        }

                        if zipEntries.isEmpty && !isLoadingZip {
                            Text("未能读取内部目录（可能是加密压缩包或非标准 ZIP 格式）")
                                .font(.caption)
                                .foregroundColor(.gray)
                        } else {
                            ForEach(zipEntries.prefix(80)) { entry in
                                HStack {
                                    Text(entry.fileName)
                                        .font(.caption)
                                        .foregroundColor(.white.opacity(0.9))
                                        .lineLimit(2)
                                    Spacer(minLength: 8)
                                    Text(ByteFormatHelper.string(from: Int64(entry.uncompressedSize)))
                                        .font(.caption2.monospacedDigit())
                                        .foregroundColor(.orange)
                                }
                                Divider().background(Color.white.opacity(0.12))
                            }
                            if zipEntries.count > 80 {
                                Text("…其余 \(zipEntries.count - 80) 项已省略")
                                    .font(.caption2)
                                    .foregroundColor(.gray)
                            }
                        }
                    }
                    .padding(14)
                    .background(Color.white.opacity(0.08))
                    .cornerRadius(12)
                    .padding(.horizontal, 16)
                }

                Text(item.relativePath)
                    .font(.caption)
                    .foregroundColor(.secondary)
                    .multilineTextAlignment(.center)
                    .padding(.horizontal, 24)
                    .padding(.bottom, 20)
            }
        }
    }

    // MARK: - 详细信息抽屉

    private var infoDrawer: some View {
        VStack(alignment: .leading, spacing: 6) {
            infoLine(title: "识别类型", value: item.hintLabel)
            infoLine(title: "文件大小", value: item.formattedSize)
            infoLine(title: "修改时间", value: Self.dateFormatter.string(from: item.modificationDate))
            infoLine(title: "所属容器", value: item.containerLabel)
            infoLine(title: "相对路径", value: item.relativePath)
            infoLine(title: "保护状态", value: isWhitelisted ? "已加入防误删白名单" : item.safetyLevel.title)
        }
        .padding(14)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Color(.systemGray6).opacity(0.95))
    }

    private func infoLine(title: String, value: String) -> some View {
        HStack(alignment: .top, spacing: 8) {
            Text(title)
                .font(.caption.weight(.semibold))
                .foregroundColor(.secondary)
                .frame(width: 60, alignment: .leading)
            Text(value)
                .font(.caption)
                .foregroundColor(.primary)
                .textSelection(.enabled)
            Spacer(minLength: 0)
        }
    }

    // MARK: - 底部工具栏

    private var bottomActionBar: some View {
        HStack(spacing: 10) {
            if item.mediaKind.isVisualMedia {
                Button(action: saveToAlbum) {
                    VStack(spacing: 4) {
                        if isSavingPhoto { ProgressView().scaleEffect(0.8).tint(.white) }
                        else { Image(systemName: "square.and.arrow.down") }
                        Text("存相册").font(.caption2)
                    }
                    .frame(maxWidth: .infinity)
                    .foregroundColor(.white)
                }
                .disabled(isSavingPhoto)
            }

            // 保护白名单切换按钮
            Button(action: {
                whitelist.toggleProtection(for: item)
                UIImpactFeedbackGenerator(style: .medium).impactOccurred()
            }) {
                VStack(spacing: 4) {
                    Image(systemName: isWhitelisted ? "lock.shield.fill" : "shield")
                    Text(isWhitelisted ? "已加白名单" : "加白名单")
                        .font(.caption2)
                }
                .frame(maxWidth: .infinity)
                .foregroundColor(isWhitelisted ? .yellow : .white)
            }

            Button(action: prepareShare) {
                VStack(spacing: 4) {
                    Image(systemName: "square.and.arrow.up")
                    Text("分享导出").font(.caption2)
                }
                .frame(maxWidth: .infinity)
                .foregroundColor(.white)
            }

            if item.isDeletable && !isWhitelisted {
                Button(action: { showDeleteConfirm = true }) {
                    VStack(spacing: 4) {
                        Image(systemName: "trash.fill")
                        Text("删除 (\(item.formattedSize))")
                            .font(.caption2)
                            .lineLimit(1)
                    }
                    .frame(maxWidth: .infinity)
                    .foregroundColor(.red)
                }
            }
        }
        .padding(.vertical, 12)
        .padding(.horizontal, 12)
        .background(Color.black.opacity(0.88))
    }

    // MARK: - 加载与操作

    private func cleanupPlayers() {
        player?.pause()
        player = nil
        voicePlayer.stop()
        MediaPreviewService.shared.clearPlaybackTempFiles()
        QuickLookTempPreparer.cleanup()
    }

    private func loadMedia() {
        if item.mediaKind == .video {
            isLoadingMedia = true
            Task {
                if let url = await MediaPreviewService.shared.preparePlayableVideoURL(for: item) {
                    await MainActor.run {
                        self.player = AVPlayer(url: url)
                        self.isLoadingMedia = false
                    }
                } else {
                    await MainActor.run {
                        self.videoErrorText = "无法准备视频播放流，可能是未下载完整的缓存片段"
                        self.isLoadingMedia = false
                    }
                }
            }
        } else if item.mediaKind == .image || item.mediaKind == .gif {
            Task {
                let loaded = await MediaPreviewService.shared.loadFullImage(for: item)
                await MainActor.run {
                    self.fullImage = loaded
                    self.isLoadingMedia = false
                }
            }
        } else if item.mediaKind == .audio {
            isLoadingMedia = false
            voicePlayer.load(item: item)
        } else {
            isLoadingMedia = false
            if isZipLike {
                isLoadingZip = true
                let path = item.path
                Task {
                    let entries = await Task.detached(priority: .userInitiated) {
                        ZipContentsInspector.inspectEntries(atPath: path)
                    }.value
                    await MainActor.run {
                        self.zipEntries = entries
                        self.isLoadingZip = false
                    }
                }
            }
        }
    }

    private func openQuickLook() {
        if let url = QuickLookTempPreparer.preparePreviewableURL(for: item) {
            quickLookURL = url
            showQuickLook = true
        } else {
            alertTitle = "预览失败"
            alertMessage = "无法准备临时文档副本，可尝试点击底部「分享导出」使用其他应用打开。"
        }
    }

    private func exportVoiceM4A() {
        Task {
            if let url = await voicePlayer.exportAsM4A() {
                await MainActor.run {
                    shareURL = url
                    showShareSheet = true
                }
            }
        }
    }

    private func saveToAlbum() {
        isSavingPhoto = true
        Task {
            do {
                try await MediaPreviewService.shared.saveToPhotoLibrary(item: item)
                await MainActor.run {
                    isSavingPhoto = false
                    alertTitle = "保存成功"
                    alertMessage = "已将该缓存\(item.mediaKind.rawValue)保存到手机系统相册，现在可以放心清理缓存了。"
                }
            } catch {
                await MainActor.run {
                    isSavingPhoto = false
                    alertTitle = "保存失败"
                    alertMessage = error.localizedDescription
                }
            }
        }
    }

    private func prepareShare() {
        if let url = MediaPreviewService.shared.playableURL(for: item) {
            shareURL = url
        } else {
            shareURL = item.url
        }
        showShareSheet = true
    }
}
