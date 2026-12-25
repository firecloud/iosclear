//
//  PhotoAssetPreviewSheet.swift
//  TrollCleaner
//
//  系统相册图片/视频全屏预览器（v2.2.0 左右滑动连看 + 边看边勾选/边删切下张 + 视频HEVC压缩）：
//  - 支持多图/视频左右轻扫或顶部按钮切上一项/下一项
//  - 底部直接提供：勾选待删、白名单保护、视频 HEVC 压缩瘦身、移入最近删除并自动切下一张
//

import SwiftUI
import AVKit
import UIKit

/// 相册多项预览上下文包装器
struct PhotoPreviewContext: Identifiable {
    let id = UUID()
    let items: [PhotoAssetItem]
    let initialIndex: Int
}

struct PhotoAssetPreviewSheet: View {
    @State private var items: [PhotoAssetItem]
    @State private var currentIndex: Int
    let isSelectedCheck: ((String) -> Bool)?
    let onToggleSelect: ((PhotoAssetItem) -> Void)?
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
    @State private var selectionTick: Int = 0

    private static let dateFormatter: DateFormatter = {
        let f = DateFormatter()
        f.dateFormat = "yyyy-MM-dd HH:mm:ss"
        return f
    }()

    /// 多图连看初始化器
    init(
        items: [PhotoAssetItem],
        initialIndex: Int = 0,
        isSelectedCheck: ((String) -> Bool)? = nil,
        onToggleSelect: ((PhotoAssetItem) -> Void)? = nil,
        onDelete: @escaping (PhotoAssetItem) -> Void
    ) {
        let safeIdx = max(0, min(initialIndex, max(0, items.count - 1)))
        self._items = State(initialValue: items)
        self._currentIndex = State(initialValue: safeIdx)
        self.isSelectedCheck = isSelectedCheck
        self.onToggleSelect = onToggleSelect
        self.onDelete = onDelete
    }

    /// 兼容单项初始化器
    init(item: PhotoAssetItem, onDelete: @escaping (PhotoAssetItem) -> Void) {
        self.init(items: [item], initialIndex: 0, isSelectedCheck: nil, onToggleSelect: nil, onDelete: onDelete)
    }

    private var item: PhotoAssetItem {
        let idx = max(0, min(currentIndex, max(0, items.count - 1)))
        return items[idx]
    }

    private var isWhitelisted: Bool {
        whitelist.isProtected(item.id)
    }

    private var isCurrentSelected: Bool {
        _ = selectionTick
        return isSelectedCheck?(item.id) ?? false
    }

    private var hasPrevious: Bool { currentIndex > 0 }
    private var hasNext: Bool { currentIndex < items.count - 1 }

    var body: some View {
        NavigationView {
            ZStack {
                Color.black.ignoresSafeArea()

                if items.isEmpty {
                    Text("已浏览完毕").foregroundColor(.gray)
                } else {
                    VStack(spacing: 0) {
                        if items.count > 1 {
                            HStack {
                                Button(action: { if hasPrevious { goToIndex(currentIndex - 1) } }) {
                                    HStack(spacing: 4) {
                                        Image(systemName: "chevron.left")
                                        Text("上一张")
                                    }
                                    .font(.caption.weight(.semibold))
                                    .foregroundColor(hasPrevious ? .white : .gray.opacity(0.4))
                                    .padding(.horizontal, 10)
                                    .padding(.vertical, 6)
                                }
                                .disabled(!hasPrevious)

                                Spacer()
                                Text("左右滑动连看")
                                    .font(.caption2)
                                    .foregroundColor(.gray)
                                Spacer()

                                Button(action: { if hasNext { goToIndex(currentIndex + 1) } }) {
                                    HStack(spacing: 4) {
                                        Text("下一张")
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

                        mediaBody
                            .frame(maxWidth: .infinity, maxHeight: .infinity)
                            .simultaneousGesture(
                                DragGesture(minimumDistance: 50, coordinateSpace: .local)
                                    .onEnded { val in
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

                        // 底部操作栏（边看边勾选 + 白名单 + 视频压缩 + 移入最近删除并切下一张）
                        HStack(spacing: 8) {
                            if let onToggle = onToggleSelect, !isWhitelisted {
                                Button(action: {
                                    onToggle(item)
                                    selectionTick += 1
                                }) {
                                    VStack(spacing: 3) {
                                        Image(systemName: isCurrentSelected ? "checkmark.circle.fill" : "circle")
                                        Text(isCurrentSelected ? "已勾选" : "勾选")
                                            .font(.caption2)
                                    }
                                    .frame(width: 56)
                                    .padding(.vertical, 8)
                                    .background(Color.white.opacity(0.14))
                                    .foregroundColor(isCurrentSelected ? .accentColor : .white)
                                    .cornerRadius(10)
                                }
                            }

                            Button(action: {
                                whitelist.toggleProtection(for: item)
                                UIImpactFeedbackGenerator(style: .medium).impactOccurred()
                            }) {
                                VStack(spacing: 3) {
                                    Image(systemName: isWhitelisted ? "lock.shield.fill" : "shield")
                                    Text(isWhitelisted ? "已保护" : "白名单")
                                        .font(.caption2)
                                }
                                .frame(width: 56)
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
                                        Text("压缩")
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
                                Button(action: deleteCurrentAndAdvance) {
                                    HStack(spacing: 5) {
                                        Image(systemName: "trash.fill")
                                        Text(items.count > 1 ? "删并下张" : "删除 (\(item.formattedSize))")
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
                        .padding(.horizontal, 12)
                        .padding(.vertical, 10)
                        .background(Color.black.opacity(0.92))
                    }
                }
            }
            .sheet(isPresented: $showCompressorSheet) {
                VideoCompressorSheet(item: item, photoVM: photoVM) {
                    photoVM.startScan()
                    dismiss()
                }
            }
            .navigationTitle(items.count > 1 ? "\(currentIndex + 1) / \(items.count) · \(item.formattedSize)" : (item.isVideo ? "视频预览" : "照片预览"))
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

    private func goToIndex(_ newIndex: Int) {
        guard newIndex >= 0 && newIndex < items.count && newIndex != currentIndex else { return }
        UIImpactFeedbackGenerator(style: .light).impactOccurred()
        player?.pause()
        player = nil
        fullImage = nil
        zoomScale = 1.0
        lastZoomScale = 1.0
        isLoading = true
        currentIndex = newIndex
        loadAsset()
    }

    private func deleteCurrentAndAdvance() {
        let target = item
        player?.pause()
        player = nil
        onDelete(target)
        items.remove(at: currentIndex)
        if items.isEmpty {
            dismiss()
            return
        }
        if currentIndex >= items.count {
            currentIndex = items.count - 1
        }
        fullImage = nil
        zoomScale = 1.0
        lastZoomScale = 1.0
        isLoading = true
        loadAsset()
    }

    private func loadAsset() {
        guard !items.isEmpty else { return }
        let target = item
        let targetId = target.id
        isLoading = true

        Task {
            if target.isVideo {
                let playerItem = await PhotoCleanerService.shared.loadPlayerItem(for: target)
                await MainActor.run {
                    guard !items.isEmpty && item.id == targetId else { return }
                    if let pi = playerItem {
                        self.player = AVPlayer(playerItem: pi)
                    }
                    self.isLoading = false
                }
            } else {
                let img = await PhotoCleanerService.shared.loadHighResImage(for: target)
                await MainActor.run {
                    guard !items.isEmpty && item.id == targetId else { return }
                    self.fullImage = img
                    self.isLoading = false
                }
            }
        }
    }
}

/// 通用的系统相册资产缩略图视图（带缓存与视频播放图标）
struct PhotoAssetThumbnailView: View {
    let item: PhotoAssetItem
    let pixelSize: CGFloat

    @State private var image: UIImage?

    var body: some View {
        ZStack(alignment: .bottomLeading) {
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
