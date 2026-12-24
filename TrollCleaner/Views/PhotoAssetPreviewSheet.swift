//
//  PhotoAssetPreviewSheet.swift
//  TrollCleaner
//
//  系统相册图片/视频全屏预览器：支持双指缩放高清图、原生播放相册视频、
//  查看分辨率/体积/拍摄时间/表情包识别依据，以及一键安全移入系统「最近删除」。
//

import SwiftUI
import AVKit

struct PhotoAssetPreviewSheet: View {
    let item: PhotoAssetItem
    let onDelete: (PhotoAssetItem) -> Void

    @Environment(\.dismiss) private var dismiss
    @EnvironmentObject private var photoVM: PhotoCleanerViewModel
    @ObservedObject private var whitelist = WhitelistStore.shared

    @State private var fullImage: UIImage?
    @State private var player: AVPlayer?
    @State private var isLoading: Bool = true
    @State private var zoomScale: CGFloat = 1.0
    @State private var lastZoomScale: CGFloat = 1.0
    @State private var showInfo: Bool = true
    @State private var showCompressorSheet: Bool = false

    private var isWhitelisted: Bool {
        whitelist.isProtected(item.id)
    }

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
                    mediaBody
                        .frame(maxWidth: .infinity, maxHeight: .infinity)

                    if showInfo {
                        VStack(alignment: .leading, spacing: 5) {
                            HStack {
                                Text(item.isVideo ? "相册视频" : "相册图片")
                                    .font(.caption.weight(.bold))
                                    .foregroundColor(.white)
                                if let reason = item.memeReason {
                                    Text("表情包特征：\(reason)")
                                        .font(.caption2.weight(.semibold))
                                        .padding(.horizontal, 6)
                                        .padding(.vertical, 2)
                                        .background(Color.yellow.opacity(0.25))
                                        .foregroundColor(.yellow)
                                        .cornerRadius(4)
                                } else if let bad = item.qualityIssueReason {
                                    Text(bad)
                                        .font(.caption2.weight(.semibold))
                                        .padding(.horizontal, 6)
                                        .padding(.vertical, 2)
                                        .background(Color.orange.opacity(0.25))
                                        .foregroundColor(.orange)
                                        .cornerRadius(4)
                                }
                                Spacer()
                                Text(item.formattedSize)
                                    .font(.caption.weight(.bold))
                                    .foregroundColor(.orange)
                            }

                            HStack(spacing: 12) {
                                Text("分辨率：\(item.resolutionText)")
                                if item.isVideo {
                                    Text("时长：\(item.formattedDuration)")
                                }
                                Spacer()
                                Text(Self.dateFormatter.string(from: item.creationDate))
                            }
                            .font(.caption2)
                            .foregroundColor(.gray)
                        }
                        .padding(.horizontal, 16)
                        .padding(.vertical, 10)
                        .background(Color.black.opacity(0.82))
                    }

                    // 底部操作栏（含白名单保护、视频 HEVC 压缩瘦身、移入最近删除）
                    HStack(spacing: 10) {
                        Button(action: {
                            whitelist.toggleProtection(for: item)
                            UIImpactFeedbackGenerator(style: .medium).impactOccurred()
                        }) {
                            VStack(spacing: 3) {
                                Image(systemName: isWhitelisted ? "lock.shield.fill" : "shield")
                                Text(isWhitelisted ? "已保护" : "白名单")
                                    .font(.caption2)
                            }
                            .frame(width: 62)
                            .padding(.vertical, 8)
                            .background(Color.white.opacity(0.14))
                            .foregroundColor(isWhitelisted ? .yellow : .white)
                            .cornerRadius(10)
                        }

                        if item.isVideo {
                            Button(action: {
                                player?.pause()
                                showCompressorSheet = true
                            }) {
                                HStack(spacing: 4) {
                                    Image(systemName: "wand.and.stars")
                                    Text("压缩瘦身")
                                        .font(.subheadline.weight(.semibold))
                                }
                                .frame(maxWidth: .infinity)
                                .padding(.vertical, 12)
                                .background(Color.blue)
                                .foregroundColor(.white)
                                .cornerRadius(12)
                            }
                        }

                        if !isWhitelisted {
                            Button(action: {
                                player?.pause()
                                onDelete(item)
                                dismiss()
                            }) {
                                HStack(spacing: 5) {
                                    Image(systemName: "trash.fill")
                                    Text(item.isVideo ? "删除 (\(item.formattedSize))" : "移入「最近删除」(\(item.formattedSize))")
                                        .font(.subheadline.weight(.semibold))
                                        .lineLimit(1)
                                }
                                .frame(maxWidth: .infinity)
                                .padding(.vertical, 12)
                                .background(Color.red)
                                .foregroundColor(.white)
                                .cornerRadius(12)
                            }
                        }
                    }
                    .padding(.horizontal, 14)
                    .padding(.vertical, 10)
                    .background(Color.black.opacity(0.92))
                }
            }
            .sheet(isPresented: $showCompressorSheet) {
                VideoCompressorSheet(item: item, photoVM: photoVM) {
                    photoVM.startScan()
                    dismiss()
                }
            }
            .navigationTitle(item.isVideo ? "视频预览" : "照片预览")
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
                    Button(action: { showInfo.toggle() }) {
                        Image(systemName: showInfo ? "info.circle.fill" : "info.circle")
                            .foregroundColor(.white)
                    }
                }
            }
        }
        .navigationViewStyle(.stack)
        .preferredColorScheme(.dark)
        .onAppear(perform: loadAsset)
        .onDisappear {
            player?.pause()
            player = nil
        }
    }

    @ViewBuilder
    private var mediaBody: some View {
        if item.isVideo {
            if let player = player {
                VideoPlayer(player: player)
                    .onAppear { player.play() }
            } else if isLoading {
                ProgressView("正在加载视频...")
                    .tint(.white)
                    .foregroundColor(.white)
            } else {
                Text("无法加载该视频（可能仅存于 iCloud 且当前离线）")
                    .font(.subheadline)
                    .foregroundColor(.gray)
            }
        } else {
            if let img = fullImage {
                GeometryReader { geo in
                    ScrollView([.horizontal, .vertical], showsIndicators: false) {
                        Image(uiImage: img)
                            .resizable()
                            .aspectRatio(contentMode: .fit)
                            // 为透明底黑字/熊猫头 PNG 提供柔和浅灰底色，防止在暗黑预览背景下变“全黑”
                            .background(Color(white: 0.92))
                            .frame(
                                width: geo.size.width * zoomScale,
                                height: geo.size.height * zoomScale
                            )
                            .gesture(
                                MagnificationGesture()
                                    .onChanged { value in
                                        zoomScale = min(max(lastZoomScale * value, 1.0), 5.0)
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
            } else if isLoading {
                ProgressView("正在加载高清原图...")
                    .tint(.white)
                    .foregroundColor(.white)
            } else {
                Text("无法加载此照片")
                    .foregroundColor(.gray)
            }
        }
    }

    private func loadAsset() {
        Task {
            if item.isVideo {
                let playerItem = await PhotoCleanerService.shared.loadPlayerItem(for: item)
                await MainActor.run {
                    if let pi = playerItem {
                        self.player = AVPlayer(playerItem: pi)
                    }
                    self.isLoading = false
                }
            } else {
                let img = await PhotoCleanerService.shared.loadHighResImage(for: item)
                await MainActor.run {
                    self.fullImage = img
                    self.isLoading = false
                }
            }
        }
    }
}

/// 通用的系统相册资产缩略图视图（带缓存与视频时长角标）
struct PhotoAssetThumbnailView: View {
    let item: PhotoAssetItem
    let pixelSize: CGFloat

    @State private var image: UIImage?

    var body: some View {
        ZStack(alignment: .bottomLeading) {
            // 使用柔和浅灰底色，确保透明底黑字/熊猫头 PNG 在网格中清晰可见不发黑
            Color(white: 0.90)

            if let image = image {
                Image(uiImage: image)
                    .resizable()
                    .aspectRatio(contentMode: .fill)
            } else {
                Image(systemName: item.isVideo ? "film" : "photo")
                    .foregroundColor(.secondary)
            }

            if item.isVideo {
                // 居中播放图标，直观辨认视频
                VStack {
                    Spacer()
                    HStack {
                        Spacer()
                        Image(systemName: "play.circle.fill")
                            .font(.title2)
                            .foregroundColor(.white.opacity(0.92))
                            .shadow(radius: 3)
                        Spacer()
                    }
                    Spacer()
                }
            }
        }
        .task(id: item.id) {
            if image == nil {
                image = await PhotoCleanerService.shared.loadThumbnail(for: item, targetPixelSize: pixelSize)
            }
        }
    }
}
