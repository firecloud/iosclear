//
//  MediaPreviewSheet.swift
//  TrollCleaner
//
//  全能全屏缓存预览器（v2.2.0 左右连看边删边勾 + 缓存视频HEVC压缩）：
//  - 支持多图/视频左右轻扫或按钮一键切换上一项 / 下一项，底部可直接勾选待删、删完自动跳下一项
//  - 图片 / GIF：8-bit sRGB 高清解码、双指缩放、浅灰衬底防透明黑字变黑、存相册
//  - 视频：原生播放 + 聊天大视频 HEVC 硬件压缩存相册并删原缓存
//  - 语音（SILK v3 / AMR / MP3 / M4A / WAV）：离线解码试听 + 转 .m4a 导出
//  - 文档（PDF/Office/TXT）QuickLook 在线预览 + ZIP 免解压清单 + 白名单保护
//

import SwiftUI
import AVKit
import UIKit

/// 多项预览定位包装器（用于 .sheet(item:) 一键传入上下文列表与起始下标）
struct MediaPreviewContext: Identifiable {
    let id = UUID()
    let items: [CacheFileItem]
    let initialIndex: Int
}

struct MediaPreviewSheet: View {
    @State private var items: [CacheFileItem]
    @State private var currentIndex: Int
    let selection: CacheSelectionStore?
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
    @State private var showCacheCompressor: Bool = false

    @State private var zoomScale: CGFloat = 1.0
    @State private var lastZoomScale: CGFloat = 1.0
    @State private var showInfoPanel: Bool = false
    @State private var showShareSheet: Bool = false
    @State private var shareURL: URL?
    @State private var showDeleteConfirm: Bool = false

    @State private var isSavingPhoto: Bool = false
    @State private var alertTitle: String = ""
    @State private var alertMessage: String?
    /// 局部刷新标记，用于切换勾选状态时立即刷新按钮图标
    @State private var selectionTick: Int = 0

    private static let dateFormatter: DateFormatter = {
        let f = DateFormatter()
        f.dateFormat = "yyyy-MM-dd HH:mm:ss"
        return f
    }()

    /// 多项连看初始化器
    init(
        items: [CacheFileItem],
        initialIndex: Int = 0,
        selection: CacheSelectionStore? = nil,
        onDelete: @escaping (CacheFileItem) -> Void
    ) {
        let safeList = items
        let safeIdx = max(0, min(initialIndex, max(0, safeList.count - 1)))
        self._items = State(initialValue: safeList)
        self._currentIndex = State(initialValue: safeIdx)
        self.selection = selection
        self.onDelete = onDelete
    }

    /// 兼容单项初始化器
    init(
        item: CacheFileItem,
        selection: CacheSelectionStore? = nil,
        onDelete: @escaping (CacheFileItem) -> Void
    ) {
        self.init(items: [item], initialIndex: 0, selection: selection, onDelete: onDelete)
    }

    private var item: CacheFileItem {
        let safeIdx = max(0, min(currentIndex, max(0, items.count - 1)))
        return items[safeIdx]
    }

    private var isWhitelisted: Bool {
        whitelist.isProtected(item.path)
    }

    private var isCurrentSelected: Bool {
        _ = selectionTick
        return selection?.contains(item.path) ?? false
    }

    private var hasPrevious: Bool { currentIndex > 0 }
    private var hasNext: Bool { currentIndex < items.count - 1 }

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

                if items.isEmpty {
                    Text("已浏览完毕")
                        .foregroundColor(.gray)
                } else {
                    VStack(spacing: 0) {
                        // 多项连看导航条（支持点击快速上一项/下一项 + 顶部显示体积与进度）
                        if items.count > 1 {
                            pagerBar
                        }

                        previewContent
                            .frame(maxWidth: .infinity, maxHeight: .infinity)
                            .simultaneousGesture(
                                DragGesture(minimumDistance: 50, coordinateSpace: .local)
                                    .onEnded { val in
                                        // 仅在未放大图片且水平滑动幅度明显大于垂直滑动时触发切页，避免与缩放/滚动冲突
                                        guard zoomScale <= 1.05, items.count > 1 else { return }
                                        let dx = val.translation.width
                                        let dy = val.translation.height
                                        guard abs(dx) > abs(dy) * 1.6, abs(dx) > 60 else { return }
                                        if dx < 0 && hasNext {
                                            goToIndex(currentIndex + 1)
                                        } else if dx > 0 && hasPrevious {
                                            goToIndex(currentIndex - 1)
                                        }
                                    }
                            )

                        if showInfoPanel {
                            infoDrawer
                                .transition(.move(edge: .bottom).combined(with: .opacity))
                        }

                        bottomActionBar
                    }
                }
            }
            .navigationTitle(items.count > 1 ? "\(currentIndex + 1) / \(items.count) · \(item.formattedSize)" : (item.mediaKind.rawValue + "预览"))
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
        .onAppear(perform: loadCurrentMedia)
        .onDisappear { cleanupPlayers() }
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
        .sheet(isPresented: $showCacheCompressor) {
            CacheVideoCompressorSheet(item: item) {
                deleteCurrentAndAdvance(skipActualDelete: true)
            }
        }
        .alert("确认删除此缓存文件？", isPresented: $showDeleteConfirm) {
            Button("永久删除 (\(item.formattedSize))", role: .destructive) {
                deleteCurrentAndAdvance(skipActualDelete: false)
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

    // MARK: - 顶部连看快捷切换条

    private var pagerBar: some View {
        HStack {
            Button(action: { if hasPrevious { goToIndex(currentIndex - 1) } }) {
                HStack(spacing: 4) {
                    Image(systemName: "chevron.left")
                    Text("上一项")
                }
                .font(.caption.weight(.semibold))
                .foregroundColor(hasPrevious ? .white : .gray.opacity(0.4))
                .padding(.horizontal, 10)
                .padding(.vertical, 6)
            }
            .disabled(!hasPrevious)

            Spacer()

            Text("左右滑动连看 · \(item.mediaKind.rawValue)")
                .font(.caption2)
                .foregroundColor(.gray)

            Spacer()

            Button(action: { if hasNext { goToIndex(currentIndex + 1) } }) {
                HStack(spacing: 4) {
                    Text("下一项")
                    Image(systemName: "chevron.right")
                }
                .font(.caption.weight(.semibold))
                .foregroundColor(hasNext ? .white : .gray.opacity(0.4))
                .padding(.horizontal, 10)
                .padding(.vertical, 6)
            }
            .disabled(!hasNext)
        }
        .padding(.horizontal, 8)
        .background(Color.white.opacity(0.08))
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
            voicePlayerCard
        } else {
            documentAndArchivePreview
        }
    }

    // MARK: - 语音试听卡片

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

    // MARK: - 底部工具栏（边看边勾选 + 压缩视频 + 存相册 + 白名单 + 分享 + 删除并切下一项）

    private var bottomActionBar: some View {
        HStack(spacing: 8) {
            // 边看边勾选待删（无需退回网格再找）
            if let sel = selection, item.isDeletable && !isWhitelisted {
                Button(action: {
                    UIImpactFeedbackGenerator(style: .light).impactOccurred()
                    sel.toggle(item)
                    selectionTick += 1
                }) {
                    VStack(spacing: 4) {
                        Image(systemName: isCurrentSelected ? "checkmark.circle.fill" : "circle")
                        Text(isCurrentSelected ? "已勾待删" : "勾选待删")
                            .font(.caption2)
                    }
                    .frame(maxWidth: .infinity)
                    .foregroundColor(isCurrentSelected ? .accentColor : .white)
                }
            }

            if item.mediaKind == .video {
                Button(action: {
                    player?.pause()
                    showCacheCompressor = true
                }) {
                    VStack(spacing: 4) {
                        Image(systemName: "wand.and.stars")
                        Text("压缩存相册").font(.caption2)
                    }
                    .frame(maxWidth: .infinity)
                    .foregroundColor(.cyan)
                }
            } else if item.mediaKind.isVisualMedia {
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

            Button(action: {
                whitelist.toggleProtection(for: item)
                UIImpactFeedbackGenerator(style: .medium).impactOccurred()
            }) {
                VStack(spacing: 4) {
                    Image(systemName: isWhitelisted ? "lock.shield.fill" : "shield")
                    Text(isWhitelisted ? "已保护" : "白名单").font(.caption2)
                }
                .frame(maxWidth: .infinity)
                .foregroundColor(isWhitelisted ? .yellow : .white)
            }

            Button(action: prepareShare) {
                VStack(spacing: 4) {
                    Image(systemName: "square.and.arrow.up")
                    Text("分享").font(.caption2)
                }
                .frame(maxWidth: .infinity)
                .foregroundColor(.white)
            }

            if item.isDeletable && !isWhitelisted {
                Button(action: { showDeleteConfirm = true }) {
                    VStack(spacing: 4) {
                        Image(systemName: "trash.fill")
                        Text(items.count > 1 ? "删并下项" : "删除")
                            .font(.caption2)
                    }
                    .frame(maxWidth: .infinity)
                    .foregroundColor(.red)
                }
            }
        }
        .padding(.vertical, 12)
        .padding(.horizontal, 10)
        .background(Color.black.opacity(0.90))
    }

    // MARK: - 切页、加载与删后自动跳转逻辑

    private func goToIndex(_ newIndex: Int) {
        guard newIndex >= 0 && newIndex < items.count && newIndex != currentIndex else { return }
        UIImpactFeedbackGenerator(style: .light).impactOccurred()
        cleanupPlayers()
        zoomScale = 1.0
        lastZoomScale = 1.0
        fullImage = nil
        videoErrorText = nil
        zipEntries = []
        currentIndex = newIndex
        loadCurrentMedia()
    }

    private func deleteCurrentAndAdvance(skipActualDelete: Bool) {
        let target = item
        cleanupPlayers()
        if !skipActualDelete {
            onDelete(target)
        }
        items.remove(at: currentIndex)
        if items.isEmpty {
            dismiss()
            return
        }
        if currentIndex >= items.count {
            currentIndex = items.count - 1
        }
        zoomScale = 1.0
        lastZoomScale = 1.0
        fullImage = nil
        videoErrorText = nil
        zipEntries = []
        loadCurrentMedia()
    }

    private func cleanupPlayers() {
        player?.pause()
        player = nil
        voicePlayer.stop()
        MediaPreviewService.shared.clearPlaybackTempFiles()
        QuickLookTempPreparer.cleanup()
    }

    private func loadCurrentMedia() {
        guard !items.isEmpty else { return }
        let target = item
        let targetPath = target.path

        if target.mediaKind == .video {
            isLoadingMedia = true
            Task {
                if let url = await MediaPreviewService.shared.preparePlayableVideoURL(for: target) {
                    await MainActor.run {
                        guard !items.isEmpty && item.path == targetPath else { return }
                        self.player = AVPlayer(url: url)
                        self.isLoadingMedia = false
                    }
                } else {
                    await MainActor.run {
                        guard !items.isEmpty && item.path == targetPath else { return }
                        self.videoErrorText = "无法准备视频播放流，可能是未下载完整的缓存片段"
                        self.isLoadingMedia = false
                    }
                }
            }
        } else if target.mediaKind == .image || target.mediaKind == .gif {
            isLoadingMedia = true
            Task {
                let loaded = await MediaPreviewService.shared.loadFullImage(for: target)
                await MainActor.run {
                    guard !items.isEmpty && item.path == targetPath else { return }
                    self.fullImage = loaded
                    self.isLoadingMedia = false
                }
            }
        } else if target.mediaKind == .audio {
            isLoadingMedia = false
            voicePlayer.load(item: target)
        } else {
            isLoadingMedia = false
            if isZipLike {
                isLoadingZip = true
                Task {
                    let entries = await Task.detached(priority: .userInitiated) {
                        ZipContentsInspector.inspectEntries(atPath: targetPath)
                    }.value
                    await MainActor.run {
                        guard !items.isEmpty && item.path == targetPath else { return }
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
            alertMessage = "无法准备临时文档副本，可尝试点击底部「分享」使用其他应用打开。"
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
