//
//  MediaPreviewSheet.swift
//  TrollCleaner
//
//  全屏媒体预览器：
//  - 图片 / GIF：支持高清加载、双指缩放、双击还原
//  - 视频（含 QQ/微信无后缀视频）：通过零拷贝 .mp4 软链交由原生 AVPlayer 流畅播放
//  - 底部提供：查看文件来源路径与真实类型、保存到系统相册、系统分享导出、单独删除清理
//

import SwiftUI
import AVKit

struct MediaPreviewSheet: View {
    let item: CacheFileItem
    let onDelete: (CacheFileItem) -> Void

    @Environment(\.dismiss) private var dismiss

    @State private var fullImage: UIImage?
    @State private var isLoadingMedia: Bool = true
    @State private var player: AVPlayer?
    @State private var videoErrorText: String?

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

    var body: some View {
        NavigationView {
            ZStack {
                Color.black.ignoresSafeArea()

                VStack(spacing: 0) {
                    // 主预览区
                    previewContent
                        .frame(maxWidth: .infinity, maxHeight: .infinity)

                    // 展开的文件详情面板
                    if showInfoPanel {
                        infoDrawer
                            .transition(.move(edge: .bottom).combined(with: .opacity))
                    }

                    // 底部快捷操作栏
                    bottomActionBar
                }
            }
            .navigationTitle(item.mediaKind.rawValue + "预览")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .navigationBarLeading) {
                    Button("关闭") {
                        player?.pause()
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
            player?.pause()
            player = nil
            MediaPreviewService.shared.clearPlaybackTempFiles()
        }
        .sheet(isPresented: $showShareSheet) {
            if let url = shareURL {
                ShareSheet(activityItems: [url])
            }
        }
        .confirmationDialog(
            "确认删除此缓存文件？",
            isPresented: $showDeleteConfirm,
            titleVisibility: .visible
        ) {
            Button("永久删除 (\(item.formattedSize))", role: .destructive) {
                player?.pause()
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
                    .onAppear {
                        player.play()
                    }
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
                                    .onEnded { _ in
                                        lastZoomScale = zoomScale
                                    }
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
        } else {
            // 非图像/视频文件的通用详情预览卡片
            VStack(spacing: 16) {
                Image(systemName: item.mediaKind.systemIcon)
                    .font(.system(size: 54))
                    .foregroundColor(item.mediaKind.badgeColor)

                Text(item.fileName)
                    .font(.headline)
                    .foregroundColor(.white)
                    .multilineTextAlignment(.center)
                    .padding(.horizontal, 24)

                Text("\(item.hintLabel) · \(item.formattedSize)")
                    .font(.subheadline)
                    .foregroundColor(.gray)

                Text(item.relativePath)
                    .font(.caption)
                    .foregroundColor(.secondary)
                    .multilineTextAlignment(.center)
                    .padding(.horizontal, 24)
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
            infoLine(title: "安全等级", value: item.safetyLevel.title)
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
        HStack(spacing: 16) {
            // 保存到系统相册（仅图片/动图/视频）
            if item.mediaKind.isVisualMedia {
                Button(action: saveToAlbum) {
                    VStack(spacing: 4) {
                        if isSavingPhoto {
                            ProgressView().scaleEffect(0.8).tint(.white)
                        } else {
                            Image(systemName: "square.and.arrow.down")
                        }
                        Text("存到相册")
                            .font(.caption2)
                    }
                    .frame(maxWidth: .infinity)
                    .foregroundColor(.white)
                }
                .disabled(isSavingPhoto)
            }

            // 导出/分享
            Button(action: prepareShare) {
                VStack(spacing: 4) {
                    Image(systemName: "square.and.arrow.up")
                    Text("分享导出")
                        .font(.caption2)
                }
                .frame(maxWidth: .infinity)
                .foregroundColor(.white)
            }

            // 单独清理删除
            if item.isDeletable {
                Button(action: { showDeleteConfirm = true }) {
                    VStack(spacing: 4) {
                        Image(systemName: "trash.fill")
                        Text("删除 (\(item.formattedSize))")
                            .font(.caption2)
                    }
                    .frame(maxWidth: .infinity)
                    .foregroundColor(.red)
                }
            }
        }
        .padding(.vertical, 12)
        .padding(.horizontal, 16)
        .background(Color.black.opacity(0.88))
    }

    // MARK: - 加载与操作逻辑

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
        } else {
            isLoadingMedia = false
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
