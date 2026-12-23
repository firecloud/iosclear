//
//  MediaGalleryView.swift
//  TrollCleaner
//
//  相册式媒体画廊：专治 QQ / 微信等 App 缓存里成百上千的无后缀图片与短视频。
//  支持按类型与大文件筛选、按体积/时间排序、点击缩略图直接全屏预览或播放视频、批量多选清理。
//

import SwiftUI

enum MediaFilterType: String, CaseIterable, Identifiable {
    case all = "全部"
    case images = "图片"
    case videos = "视频"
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

            if filteredItems.isEmpty {
                VStack(spacing: 12) {
                    Spacer()
                    Image(systemName: "photo.on.rectangle.angled")
                        .font(.system(size: 42))
                        .foregroundColor(.secondary)
                    Text("当前筛选条件下没有发现图片或视频缓存")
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
                        }) {
                            Text(type.rawValue)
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

/// 单个媒体缩略图网格单元
private struct MediaThumbnailCell: View {
    let item: CacheFileItem
    let isSelected: Bool
    let isSelectionMode: Bool
    let onTapCell: () -> Void
    let onTapCheck: () -> Void

    @State private var thumbnail: UIImage?

    var body: some View {
        GeometryReader { geo in
            ZStack(alignment: .bottomLeading) {
                // 缩略图背景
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

                // 底部渐变信息条（体积 + 视频/GIF 标识）
                LinearGradient(
                    colors: [Color.clear, Color.black.opacity(0.68)],
                    startPoint: .top,
                    endPoint: .bottom
                )
                .frame(height: 30)

                HStack(spacing: 4) {
                    if item.mediaKind == .video {
                        Image(systemName: "play.fill")
                            .font(.system(size: 9))
                    } else if item.mediaKind == .gif {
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
                }
                .foregroundColor(.white)
                .padding(.horizontal, 5)
                .padding(.bottom, 4)

                // 选中高亮遮罩
                if isSelected {
                    Color.accentColor.opacity(0.28)
                        .overlay(
                            RoundedRectangle(cornerRadius: 2)
                                .stroke(Color.accentColor, lineWidth: 2.5)
                        )
                }

                // 右上角勾选圆点（即使非多选模式也允许直接点右上角勾选，点击图主体直接看大图）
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
                thumbnail = await MediaPreviewService.shared.loadThumbnail(for: item, maxPixelSize: 260)
            }
        }
    }
}
