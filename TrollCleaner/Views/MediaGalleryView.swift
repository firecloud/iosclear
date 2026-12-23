//
//  MediaGalleryView.swift
//  TrollCleaner
//
//  相册式媒体画廊（v1.1.0 增强版）：
//  - 专治 QQ / 微信等 App 缓存里的无后缀图片与短视频
//  - 视频直接显示高清封面缩略图 + 居中播放图标 + 视频时长角标
//  - 新增「疑似表情包」智能视觉筛选，一键从聊天图片中剥离无意义斗图/熊猫头/动图
//

import SwiftUI

enum MediaFilterType: String, CaseIterable, Identifiable {
    case all = "全部"
    case videos = "视频"
    case images = "图片"
    case memes = "疑似表情包"
    case gifs = "动图"
    case large = "大文件(>5MB)"

    var id: String { rawValue }
}

enum MediaSortType: String, CaseIterable, Identifiable {
    case sizeDesc = "从大到小"
    case newest = "最新优先"
    case oldest = "最旧优先"

    var id: String { rawValue }
}

struct MediaGalleryView: View {
    let mediaItems: [CacheFileItem]
    @Binding var selectedPaths: Set<String>
    let onPreview: (CacheFileItem) -> Void

    @State private var filter: MediaFilterType = .all
    @State private var sortType: MediaSortType = .sizeDesc
    @State private var isSelectionMode: Bool = false
    @State private var displayLimit: Int = 240

    /// 缓存识别出的疑似表情包路径与理由（按需点击「疑似表情包」时异步扫描，不拖慢首次进入）
    @State private var memeReasonsMap: [String: String] = [:]
    @State private var isScanningMemes: Bool = false
    @State private var hasScannedMemes: Bool = false

    private let columns = [
        GridItem(.flexible(), spacing: 3),
        GridItem(.flexible(), spacing: 3),
        GridItem(.flexible(), spacing: 3)
    ]

    private var filteredItems: [CacheFileItem] {
        let base: [CacheFileItem]
        switch filter {
        case .all:
            base = mediaItems
        case .images:
            base = mediaItems.filter { $0.mediaKind == .image }
        case .videos:
            base = mediaItems.filter { $0.mediaKind == .video }
        case .memes:
            base = mediaItems.filter { memeReasonsMap[$0.path] != nil }
        case .gifs:
            base = mediaItems.filter { $0.mediaKind == .gif }
        case .large:
            base = mediaItems.filter { $0.size >= 5 * 1024 * 1024 }
        }

        switch sortType {
        case .sizeDesc:
            return base.sorted { $0.size > $1.size }
        case .newest:
            return base.sorted { $0.modificationDate > $1.modificationDate }
        case .oldest:
            return base.sorted { $0.modificationDate < $1.modificationDate }
        }
    }

    var body: some View {
        VStack(spacing: 0) {
            // 顶部筛选与多选控制条
            controlHeader

            if filter == .memes && isScanningMemes {
                VStack(spacing: 12) {
                    Spacer()
                    ProgressView()
                        .scaleEffect(1.2)
                    Text("正在视觉识别聊天缓存中的无意义表情包与斗图...")
                        .font(.subheadline)
                        .foregroundColor(.secondary)
                    Spacer()
                }
                .frame(maxWidth: .infinity)
                .padding(.vertical, 60)
            } else if filteredItems.isEmpty {
                VStack(spacing: 12) {
                    Spacer()
                    Image(systemName: filter == .memes ? "face.smiling" : "photo.on.rectangle.angled")
                        .font(.system(size: 42))
                        .foregroundColor(.secondary)
                    Text(filter == .memes ? "未在当前缓存中检出明显表情包或斗图" : "当前筛选条件下没有发现图片或视频缓存")
                        .font(.subheadline)
                        .foregroundColor(.secondary)
                    Spacer()
                }
                .frame(maxWidth: .infinity)
                .padding(.vertical, 60)
            } else {
                ScrollView {
                    let visibleSlice = Array(filteredItems.prefix(displayLimit))

                    LazyVGrid(columns: columns, spacing: 3) {
                        ForEach(visibleSlice) { item in
                            MediaThumbnailCell(
                                item: item,
                                memeTag: filter == .memes ? memeReasonsMap[item.path] : nil,
                                isSelected: selectedPaths.contains(item.path),
                                isSelectionMode: isSelectionMode,
                                onTapCell: {
                                    if isSelectionMode {
                                        toggleSelect(item)
                                    } else {
                                        onPreview(item)
                                    }
                                },
                                onTapCheck: {
                                    toggleSelect(item)
                                }
                            )
                        }
                    }
                    .padding(.horizontal, 3)

                    if filteredItems.count > displayLimit {
                        Button(action: {
                            displayLimit += 240
                        }) {
                            Text("继续加载更多（剩余 \(filteredItems.count - displayLimit) 项）")
                                .font(.subheadline.weight(.medium))
                                .frame(maxWidth: .infinity)
                                .padding(.vertical, 12)
                                .background(Color(.secondarySystemGroupedBackground))
                                .cornerRadius(10)
                                .padding(12)
                        }
                    }

                    // 为底部清理浮栏留白
                    Color.clear.frame(height: 80)
                }
            }
        }
    }

    // MARK: - 顶部筛选条

    private var controlHeader: some View {
        VStack(spacing: 8) {
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 8) {
                    ForEach(MediaFilterType.allCases) { type in
                        Button(action: {
                            filter = type
                            displayLimit = 240
                            if type == .memes && !hasScannedMemes && !isScanningMemes {
                                runMemeDetection()
                            }
                        }) {
                            HStack(spacing: 4) {
                                if type == .memes {
                                    Image(systemName: "face.smiling.fill")
                                        .font(.caption2)
                                }
                                Text(type.rawValue)
                            }
                            .font(.caption.weight(.semibold))
                            .padding(.horizontal, 12)
                            .padding(.vertical, 6)
                            .background(filter == type ? Color.accentColor : Color(.secondarySystemGroupedBackground))
                            .foregroundColor(filter == type ? .white : .primary)
                            .cornerRadius(16)
                        }
                    }
                }
                .padding(.horizontal, 12)
            }

            HStack(spacing: 10) {
                let totalFilteredSize = filteredItems.reduce(Int64(0)) { $0 + $1.size }
                Text("共 \(filteredItems.count) 项 · \(ByteFormatHelper.string(from: totalFilteredSize))")
                    .font(.caption)
                    .foregroundColor(.secondary)

                Spacer()

                Menu {
                    Picker("排序", selection: $sortType) {
                        ForEach(MediaSortType.allCases) { s in
                            Text(s.rawValue).tag(s)
                        }
                    }
                } label: {
                    HStack(spacing: 3) {
                        Image(systemName: "arrow.up.arrow.down")
                        Text(sortType.rawValue)
                    }
                    .font(.caption.weight(.medium))
                }

                Button(action: {
                    isSelectionMode.toggle()
                }) {
                    Text(isSelectionMode ? "完成" : "批量勾选")
                        .font(.caption.weight(.semibold))
                        .padding(.horizontal, 9)
                        .padding(.vertical, 4)
                        .background(isSelectionMode ? Color.accentColor : Color.accentColor.opacity(0.14))
                        .foregroundColor(isSelectionMode ? .white : .accentColor)
                        .cornerRadius(8)
                }

                if isSelectionMode && !filteredItems.isEmpty {
                    Button(action: toggleSelectAllFiltered) {
                        Text(isAllFilteredSelected ? "取消全选" : "全选本类")
                            .font(.caption.weight(.semibold))
                            .foregroundColor(.orange)
                    }
                }
            }
            .padding(.horizontal, 12)
        }
        .padding(.vertical, 8)
        .background(Color(.systemGroupedBackground))
    }

    private func runMemeDetection() {
        isScanningMemes = true
        let candidates = mediaItems.filter { $0.mediaKind == .image || $0.mediaKind == .gif }

        Task {
            var found: [String: String] = [:]
            for item in candidates {
                let thumb = await MediaPreviewService.shared.loadThumbnail(for: item, maxPixelSize: 64)
                let eval = await Task.detached(priority: .userInitiated) {
                    MemeDetectorEngine.evaluateCacheFile(item: item, thumbnail: thumb)
                }.value
                if eval.isMeme {
                    found[item.path] = eval.reason
                }
            }
            await MainActor.run {
                self.memeReasonsMap = found
                self.hasScannedMemes = true
                self.isScanningMemes = false
            }
        }
    }

    private var isAllFilteredSelected: Bool {
        let paths = filteredItems.map { $0.path }
        return !paths.isEmpty && paths.allSatisfy { selectedPaths.contains($0) }
    }

    private func toggleSelect(_ item: CacheFileItem) {
        guard item.isDeletable else { return }
        if selectedPaths.contains(item.path) {
            selectedPaths.remove(item.path)
        } else {
            selectedPaths.insert(item.path)
        }
    }

    private func toggleSelectAllFiltered() {
        if isAllFilteredSelected {
            for item in filteredItems {
                selectedPaths.remove(item.path)
            }
        } else {
            for item in filteredItems where item.isDeletable {
                selectedPaths.insert(item.path)
            }
        }
    }
}

/// 单个媒体缩略图网格单元（含 QQ/微信视频缩略图、居中播放图标与时长标签）
struct MediaThumbnailCell: View {
    let item: CacheFileItem
    var memeTag: String? = nil
    let isSelected: Bool
    let isSelectionMode: Bool
    let onTapCell: () -> Void
    let onTapCheck: () -> Void

    @State private var thumbnail: UIImage?
    @State private var durationText: String?

    var body: some View {
        GeometryReader { geo in
            ZStack(alignment: .bottomLeading) {
                Color(.systemGray5)

                if let thumbnail = thumbnail {
                    Image(uiImage: thumbnail)
                        .resizable()
                        .aspectRatio(contentMode: .fill)
                        .frame(width: geo.size.width, height: geo.size.width)
                        .clipped()
                } else {
                    VStack(spacing: 4) {
                        Image(systemName: item.mediaKind.systemIcon)
                            .font(.title3)
                            .foregroundColor(.secondary)
                        Text(item.mediaKind.rawValue)
                            .font(.caption2)
                            .foregroundColor(.secondary)
                    }
                    .frame(width: geo.size.width, height: geo.size.width)
                }

                // 视频居中半透明播放按钮（直观看清是视频）
                if item.mediaKind == .video {
                    VStack {
                        Spacer()
                        HStack {
                            Spacer()
                            Image(systemName: "play.circle.fill")
                                .font(.title2)
                                .foregroundColor(.white.opacity(0.92))
                                .shadow(color: .black.opacity(0.5), radius: 3)
                            Spacer()
                        }
                        Spacer()
                    }
                }

                // 底部渐变信息条（体积 + 视频时长 / GIF / 表情包依据）
                LinearGradient(
                    colors: [Color.clear, Color.black.opacity(0.75)],
                    startPoint: .top,
                    endPoint: .bottom
                )
                .frame(height: memeTag != nil ? 38 : 30)

                VStack(alignment: .leading, spacing: 1) {
                    if let tag = memeTag {
                        Text(tag)
                            .font(.system(size: 8.5, weight: .semibold))
                            .foregroundColor(.yellow)
                            .lineLimit(1)
                    }
                    HStack(spacing: 4) {
                        if item.mediaKind == .gif {
                            Text("GIF")
                                .font(.system(size: 8, weight: .bold))
                                .padding(.horizontal, 3)
                                .padding(.vertical, 1)
                                .background(Color.purple.opacity(0.85))
                                .cornerRadius(3)
                        }
                        Text(item.formattedSize)
                            .font(.system(size: 10, weight: .semibold, design: .rounded))
                        Spacer()
                        if let dur = durationText, !dur.isEmpty {
                            Text(dur)
                                .font(.system(size: 9.5, weight: .bold, design: .rounded))
                        }
                    }
                    .foregroundColor(.white)
                }
                .padding(.horizontal, 5)
                .padding(.bottom, 4)

                if isSelected {
                    Color.accentColor.opacity(0.28)
                        .overlay(
                            RoundedRectangle(cornerRadius: 2)
                                .stroke(Color.accentColor, lineWidth: 2.5)
                        )
                }

                // 右上角勾选圆点
                VStack {
                    HStack {
                        Spacer()
                        Button(action: onTapCheck) {
                            Image(systemName: isSelected ? "checkmark.circle.fill" : "circle")
                                .font(.system(size: 20))
                                .foregroundColor(isSelected ? .accentColor : .white.opacity(0.9))
                                .background(
                                    Circle()
                                        .fill(isSelected ? Color.white : Color.black.opacity(0.35))
                                        .padding(2)
                                )
                        }
                        .padding(5)
                    }
                    Spacer()
                }
            }
            .contentShape(Rectangle())
            .onTapGesture(perform: onTapCell)
        }
        .aspectRatio(1, contentMode: .fit)
        .clipped()
        .task(id: item.path) {
            if thumbnail == nil {
                thumbnail = await MediaPreviewService.shared.loadThumbnail(for: item, maxPixelSize: 280)
            }
            if item.mediaKind == .video && durationText == nil {
                durationText = await MediaPreviewService.shared.loadFormattedDuration(for: item)
            }
        }
    }
}
