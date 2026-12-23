//
//  PhotoCategoryDetailView.swift
//  TrollCleaner
//
//  相册分类网格清理页（如「疑似表情包/斗图」「超大视频」「屏幕截图」「屏幕录制」「实况照片」等）：
//  支持按体积/时间排序、一键全选/清空、点击全屏预览或播放、底部一键移入系统「最近删除」。
//

import SwiftUI
import UIKit

enum PhotoGridSortMode: String, CaseIterable, Identifiable {
    case sizeDesc = "体积从大到小"
    case newest = "最新拍摄"
    case oldest = "最早拍摄"

    var id: String { rawValue }
}

struct PhotoCategoryDetailView: View {
    let categoryType: PhotoCategoryType

    @ObservedObject var viewModel: PhotoCleanerViewModel

    @State private var sortMode: PhotoGridSortMode = .sizeDesc
    @State private var selectedIds: Set<String> = []
    @State private var selectedBytes: Int64 = 0
    @State private var cachedItems: [PhotoAssetItem] = []
    @State private var cachedTotalBytes: Int64 = 0
    @State private var previewItem: PhotoAssetItem?
    @State private var displayLimit: Int = 240
    @State private var isDeleting: Bool = false
    @State private var resultAlertMessage: String?

    private let columns = [
        GridItem(.flexible(), spacing: 3),
        GridItem(.flexible(), spacing: 3),
        GridItem(.flexible(), spacing: 3)
    ]

    private func rebuildCachedItems() {
        let base = viewModel.categorySummary(for: categoryType)?.items ?? []
        let sorted: [PhotoAssetItem]
        switch sortMode {
        case .sizeDesc:
            sorted = base.sorted { $0.fileSize > $1.fileSize }
        case .newest:
            sorted = base.sorted { $0.creationDate > $1.creationDate }
        case .oldest:
            sorted = base.sorted { $0.creationDate < $1.creationDate }
        }
        cachedItems = sorted
        cachedTotalBytes = sorted.reduce(0) { $0 + $1.fileSize }
    }

    var body: some View {
        ZStack(alignment: .bottom) {
            VStack(spacing: 0) {
                // 顶部说明与筛选栏
                topBar

                if cachedItems.isEmpty {
                    VStack(spacing: 12) {
                        Spacer()
                        Image(systemName: "checkmark.circle.fill")
                            .font(.system(size: 44))
                            .foregroundColor(.green)
                        Text("该分类下非常干净，暂无待清理项目")
                            .font(.subheadline)
                            .foregroundColor(.secondary)
                        Spacer()
                    }
                    .frame(maxWidth: .infinity)
                } else {
                    ScrollView {
                        let visibleSlice = Array(cachedItems.prefix(displayLimit))

                        LazyVGrid(columns: columns, spacing: 3) {
                            ForEach(visibleSlice) { item in
                                photoGridCell(item)
                            }
                        }
                        .padding(.horizontal, 3)

                        if cachedItems.count > displayLimit {
                            Button("继续加载更多（剩余 \(cachedItems.count - displayLimit) 项）") {
                                displayLimit += 240
                            }
                            .font(.subheadline.weight(.medium))
                            .frame(maxWidth: .infinity)
                            .padding(.vertical, 12)
                            .background(Color(.secondarySystemGroupedBackground))
                            .cornerRadius(10)
                            .padding(12)
                        }

                        Color.clear.frame(height: 82)
                    }
                }
            }
            .background(Color(.systemGroupedBackground).ignoresSafeArea())

            if !cachedItems.isEmpty {
                bottomDeleteBar
            }
        }
        .navigationTitle(categoryType.rawValue)
        .navigationBarTitleDisplayMode(.inline)
        .onAppear { rebuildCachedItems() }
        .onChange(of: sortMode) { _ in rebuildCachedItems() }
        .onChange(of: viewModel.categorySummary(for: categoryType)?.items.count ?? 0) { _ in rebuildCachedItems() }
        .toolbar {
            ToolbarItem(placement: .navigationBarTrailing) {
                if !cachedItems.isEmpty {
                    Button(isAllSelected ? "取消全选" : "全选本类") {
                        toggleSelectAll()
                    }
                }
            }
        }
        .sheet(item: $previewItem) { item in
            PhotoAssetPreviewSheet(item: item) { deleted in
                performDelete(items: [deleted])
            }
        }
        .alert("相册清理结果", isPresented: Binding(
            get: { resultAlertMessage != nil },
            set: { if !$0 { resultAlertMessage = nil } }
        )) {
            Button("好的", role: .cancel) {}
        } message: {
            Text(resultAlertMessage ?? "")
        }
    }

    private var topBar: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(categoryType.subtitle)
                .font(.caption)
                .foregroundColor(.secondary)

            HStack {
                Text("共 \(cachedItems.count) 项 · \(ByteFormatHelper.string(from: cachedTotalBytes))")
                    .font(.caption.weight(.semibold))
                    .foregroundColor(.primary)

                Spacer()

                Menu {
                    Picker("排序方式", selection: $sortMode) {
                        ForEach(PhotoGridSortMode.allCases) { mode in
                            Text(mode.rawValue).tag(mode)
                        }
                    }
                } label: {
                    HStack(spacing: 4) {
                        Image(systemName: "arrow.up.arrow.down")
                        Text(sortMode.rawValue)
                    }
                    .font(.caption.weight(.semibold))
                }
            }
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 10)
        .background(Color(.secondarySystemGroupedBackground))
    }

    private func photoGridCell(_ item: PhotoAssetItem) -> some View {
        let isSelected = selectedIds.contains(item.id)
        return GeometryReader { geo in
            ZStack(alignment: .bottomLeading) {
                PhotoAssetThumbnailView(item: item, pixelSize: 260)
                    .frame(width: geo.size.width, height: geo.size.width)
                    .clipped()

                // 底部渐变信息条（体积 + 视频时长 / 表情包标签）
                LinearGradient(
                    colors: [Color.clear, Color.black.opacity(0.72)],
                    startPoint: .top,
                    endPoint: .bottom
                )
                .frame(height: 36)

                VStack(alignment: .leading, spacing: 1) {
                    if let reason = item.memeReason, categoryType == .memes {
                        Text(reason)
                            .font(.system(size: 8.5, weight: .semibold))
                            .foregroundColor(.yellow)
                            .lineLimit(1)
                    }
                    HStack(spacing: 4) {
                        Text(item.formattedSize)
                            .font(.system(size: 10, weight: .bold, design: .rounded))
                        Spacer()
                        if item.isVideo {
                            Text(item.formattedDuration)
                                .font(.system(size: 9.5, weight: .semibold, design: .rounded))
                        } else if item.isLivePhoto {
                            Image(systemName: "livephoto")
                                .font(.system(size: 9.5))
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
                        Button(action: { toggleSelect(item) }) {
                            Image(systemName: isSelected ? "checkmark.circle.fill" : "circle")
                                .font(.system(size: 21))
                                .foregroundColor(isSelected ? .accentColor : .white.opacity(0.92))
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
            .onTapGesture {
                previewItem = item
            }
        }
        .aspectRatio(1, contentMode: .fit)
        .clipped()
    }

    private var bottomDeleteBar: some View {
        HStack(spacing: 12) {
            VStack(alignment: .leading, spacing: 2) {
                Text(selectedIds.isEmpty ? "点右上角圆点勾选 · 点图预览" : "已选 \(selectedIds.count) 项")
                    .font(.caption)
                    .foregroundColor(.secondary)
                Text(ByteFormatHelper.string(from: selectedBytes))
                    .font(.headline.weight(.bold))
                    .foregroundColor(selectedIds.isEmpty ? .secondary : .orange)
            }

            Spacer()

            if !selectedIds.isEmpty {
                Button("清空") {
                    selectedIds.removeAll()
                    selectedBytes = 0
                }
                .font(.caption)
                .foregroundColor(.secondary)
            }

            Button(action: {
                let itemsToDelete = cachedItems.filter { selectedIds.contains($0.id) }
                performDelete(items: itemsToDelete)
            }) {
                HStack(spacing: 6) {
                    if isDeleting {
                        ProgressView().tint(.white).scaleEffect(0.8)
                    } else {
                        Image(systemName: "trash.fill")
                    }
                    Text(isDeleting ? "删除中..." : "移入最近删除")
                        .fontWeight(.semibold)
                }
                .padding(.horizontal, 16)
                .padding(.vertical, 11)
                .background(selectedIds.isEmpty || isDeleting ? Color.gray : Color.red)
                .foregroundColor(.white)
                .cornerRadius(12)
            }
            .disabled(selectedIds.isEmpty || isDeleting)
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 12)
        .background(.ultraThinMaterial)
        .overlay(Divider(), alignment: .top)
    }

    private var isAllSelected: Bool {
        !cachedItems.isEmpty && selectedIds.count == cachedItems.count
    }

    private func toggleSelect(_ item: PhotoAssetItem) {
        UIImpactFeedbackGenerator(style: .light).impactOccurred()
        if selectedIds.contains(item.id) {
            selectedIds.remove(item.id)
            selectedBytes = max(0, selectedBytes - item.fileSize)
        } else {
            selectedIds.insert(item.id)
            selectedBytes += item.fileSize
        }
    }

    private func toggleSelectAll() {
        UIImpactFeedbackGenerator(style: .medium).impactOccurred()
        if isAllSelected {
            selectedIds.removeAll()
            selectedBytes = 0
        } else {
            selectedIds = Set(cachedItems.map { $0.id })
            selectedBytes = cachedTotalBytes
        }
    }

    private func performDelete(items: [PhotoAssetItem]) {
        guard !items.isEmpty else { return }
        isDeleting = true
        Task {
            do {
                let res = try await viewModel.deletePhotoItems(items)
                await MainActor.run {
                    isDeleting = false
                    for item in items {
                        if selectedIds.remove(item.id) != nil {
                            selectedBytes = max(0, selectedBytes - item.fileSize)
                        }
                    }
                    rebuildCachedItems()
                    resultAlertMessage = "已将 \(res.count) 项移入系统「最近删除」，预计可释放 \(ByteFormatHelper.string(from: res.freedBytes))（在系统相册清空最近删除后空间立即释放，30 天内可找回）。"
                }
            } catch {
                await MainActor.run {
                    isDeleting = false
                    resultAlertMessage = "删除取消或失败：\(error.localizedDescription)"
                }
            }
        }
    }
}
