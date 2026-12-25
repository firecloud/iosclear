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

private struct MonthPhotoSection: Identifiable {
    let id: String
    let title: String
    let items: [PhotoAssetItem]
    let totalBytes: Int64
}

struct PhotoCategoryDetailView: View {
    let categoryType: PhotoCategoryType

    @ObservedObject var viewModel: PhotoCleanerViewModel
    @ObservedObject private var whitelist = WhitelistStore.shared

    @State private var sortMode: PhotoGridSortMode = .sizeDesc
    @State private var groupByMonth: Bool = false
    @State private var selectedIds: Set<String> = []
    @State private var selectedBytes: Int64 = 0
    @State private var cachedItems: [PhotoAssetItem] = []
    @State private var cachedMonthSections: [MonthPhotoSection] = []
    @State private var cachedTotalBytes: Int64 = 0
    @State private var previewContext: PhotoPreviewContext?
    @State private var displayLimit: Int = 240
    @State private var isDeleting: Bool = false
    @State private var isBatchSelecting: Bool = false
    @State private var isConvertingLive: Bool = false
    @State private var convertProgressText: String = ""
    @State private var showConvertLiveConfirm: Bool = false
    @State private var isCompressingPhotos: Bool = false
    @State private var photoCompressProgressText: String = ""
    @State private var showCompressPhotosConfirm: Bool = false
    @State private var showBatchVideoCompressSheet: Bool = false
    @State private var batchVideoTargets: [PhotoAssetItem] = []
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
        rebuildMonthSectionsIfNeeded()
    }

    private func rebuildMonthSectionsIfNeeded() {
        guard groupByMonth else {
            cachedMonthSections = []
            return
        }
        let cal = Calendar.current
        let grouped = Dictionary(grouping: cachedItems) { item -> String in
            let comps = cal.dateComponents([.year, .month], from: item.creationDate)
            return String(format: "%04d年%02d月", comps.year ?? 2000, comps.month ?? 1)
        }
        cachedMonthSections = grouped.map { key, list in
            MonthPhotoSection(id: key, title: key, items: list, totalBytes: list.reduce(0) { $0 + $1.fileSize })
        }.sorted { $0.id > $1.id }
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
                        if groupByMonth {
                            LazyVStack(alignment: .leading, spacing: 12) {
                                ForEach(cachedMonthSections) { section in
                                    VStack(alignment: .leading, spacing: 6) {
                                        HStack {
                                            Text(section.title)
                                                .font(.subheadline.weight(.bold))
                                            Text("\(section.items.count) 项 · \(ByteFormatHelper.string(from: section.totalBytes))")
                                                .font(.caption)
                                                .foregroundColor(.secondary)
                                            Spacer()
                                            Button("全选本月") {
                                                selectMonthItems(section.items)
                                            }
                                            .font(.caption.weight(.semibold))
                                            .foregroundColor(.orange)
                                        }
                                        .padding(.horizontal, 12)
                                        .padding(.top, 6)

                                        LazyVGrid(columns: columns, spacing: 3) {
                                            let slice = Array(section.items.prefix(150))
                                            ForEach(Array(slice.enumerated()), id: \.element.id) { idx, item in
                                                photoGridCell(item, onTapPreview: {
                                                    previewContext = PhotoPreviewContext(items: slice, initialIndex: idx)
                                                })
                                            }
                                        }
                                        .padding(.horizontal, 3)
                                    }
                                }
                            }
                        } else {
                            let visibleSlice = Array(cachedItems.prefix(displayLimit))

                            LazyVGrid(columns: columns, spacing: 3) {
                                ForEach(Array(visibleSlice.enumerated()), id: \.element.id) { idx, item in
                                    photoGridCell(item, onTapPreview: {
                                        previewContext = PhotoPreviewContext(items: visibleSlice, initialIndex: idx)
                                    })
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
        .onChange(of: groupByMonth) { _ in rebuildMonthSectionsIfNeeded() }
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
        .sheet(item: $previewContext) { ctx in
            PhotoAssetPreviewSheet(
                items: ctx.items,
                initialIndex: ctx.initialIndex,
                isSelectedCheck: { id in selectedIds.contains(id) },
                onToggleSelect: { toggled in toggleSelect(toggled) },
                onDelete: { deleted in performDelete(items: [deleted]) }
            )
        }
        .sheet(isPresented: $showBatchVideoCompressSheet) {
            BatchVideoCompressorSheet(videos: batchVideoTargets, photoVM: viewModel) {
                selectedIds.removeAll()
                selectedBytes = 0
                viewModel.startScan()
            }
        }
        .alert("确认批量 HEIF 无损感压缩选中的 \(selectedIds.count) 张照片？", isPresented: $showCompressPhotosConfirm) {
            Button("开始压缩（保留时间与定位）") {
                performBatchCompressPhotos()
            }
            Button("取消", role: .cancel) {}
        } message: {
            Text("将把 >400KB 的大图转为高画质 HEIF（至少省 18% 才替换），原图安全移入「最近删除」，通常可省 60%~75% 空间。")
        }
        .alert("确认将选中的 \(selectedIds.count) 张实况照片转为静态高清图？", isPresented: $showConvertLiveConfirm) {
            Button("立即转换（保留原图省一半空间）") {
                performConvertLivePhotos()
            }
            Button("取消", role: .cancel) {}
        } message: {
            Text("将提取原始高清静态画面并保留原拍摄日期与 GPS 定位，原实况照片安全移入「最近删除」，预计可省 50%~65% 空间。")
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

                Button(action: { groupByMonth.toggle() }) {
                    Text(groupByMonth ? "按月✓" : "按月")
                        .font(.caption.weight(.semibold))
                        .padding(.horizontal, 8)
                        .padding(.vertical, 4)
                        .background(groupByMonth ? Color.purple : Color.purple.opacity(0.12))
                        .foregroundColor(groupByMonth ? .white : .purple)
                        .cornerRadius(8)
                }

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

            // 视频分类专属：多选批量排队 HEVC 硬件压缩瘦身
            if (categoryType == .largeVideos || categoryType == .allVideos || categoryType == .screenRecordings) && !cachedItems.isEmpty {
                HStack(spacing: 10) {
                    Image(systemName: "wand.and.stars")
                        .foregroundColor(.blue)
                    Text("勾选多个大视频一键排队 HEVC 压小，省 60%~80% 不删回忆")
                        .font(.caption2)
                        .foregroundColor(.secondary)
                    Spacer()
                    Button(action: {
                        let chosen = cachedItems.filter { selectedIds.contains($0.id) && $0.isVideo }
                        let targets = chosen.isEmpty ? Array(cachedItems.prefix(10)) : chosen
                        if !targets.isEmpty {
                            batchVideoTargets = targets
                            showBatchVideoCompressSheet = true
                        }
                    }) {
                        Text(selectedIds.isEmpty ? "压缩前10大视频" : "批量压缩(\(selectedIds.count))")
                            .font(.caption.weight(.semibold))
                            .padding(.horizontal, 10)
                            .padding(.vertical, 6)
                            .background(Color.blue)
                            .foregroundColor(.white)
                            .cornerRadius(8)
                    }
                }
                .padding(.top, 4)
            }

            // 静态大图分类专属：HEIF 无损感批量照片瘦身
            if (categoryType == .allPhotos || categoryType == .selfies || categoryType == .portraits || categoryType == .screenshots) && !cachedItems.isEmpty {
                HStack(spacing: 10) {
                    Image(systemName: "photo.fill")
                        .foregroundColor(.teal)
                    if isCompressingPhotos {
                        ProgressView().scaleEffect(0.8)
                        Text(photoCompressProgressText)
                            .font(.caption)
                            .foregroundColor(.secondary)
                    } else {
                        Text("勾选大体积照片可一键转高画质 HEIF，保图省 60%~75% 空间")
                            .font(.caption2)
                            .foregroundColor(.secondary)
                    }
                    Spacer()
                    Button(action: {
                        if !selectedIds.isEmpty {
                            showCompressPhotosConfirm = true
                        } else {
                            // 自动挑选前 30 张最大的图
                            let topBig = Array(cachedItems.filter { $0.fileSize >= 1_000_000 && !whitelist.isProtected($0.id) }.prefix(30))
                            if !topBig.isEmpty {
                                selectedIds = Set(topBig.map { $0.id })
                                selectedBytes = topBig.reduce(0) { $0 + $1.fileSize }
                                showCompressPhotosConfirm = true
                            }
                        }
                    }) {
                        Text(selectedIds.isEmpty ? "压前30大图" : "HEIF瘦身(\(selectedIds.count))")
                            .font(.caption.weight(.semibold))
                            .padding(.horizontal, 10)
                            .padding(.vertical, 6)
                            .background(Color.teal)
                            .foregroundColor(.white)
                            .cornerRadius(8)
                    }
                    .disabled(isCompressingPhotos)
                }
                .padding(.top, 4)
            }

            // 实况照片专属工具条：一键批量转静态高清照片（保留原图省一半空间）
            if categoryType == .livePhotos && !cachedItems.isEmpty {
                HStack(spacing: 10) {
                    Image(systemName: "livephoto.slash")
                        .foregroundColor(.orange)
                    if isConvertingLive {
                        ProgressView().scaleEffect(0.8)
                        Text(convertProgressText)
                            .font(.caption)
                            .foregroundColor(.secondary)
                    } else {
                        Text("勾选实况照片可一键转为高清静态图，不丢回忆直省一半空间")
                            .font(.caption2)
                            .foregroundColor(.secondary)
                    }
                    Spacer()
                    Button(action: {
                        if selectedIds.isEmpty { toggleSelectAll() }
                        if !selectedIds.isEmpty { showConvertLiveConfirm = true }
                    }) {
                        Text(selectedIds.isEmpty ? "全选并转静图" : "转静图(\(selectedIds.count))")
                            .font(.caption.weight(.semibold))
                            .padding(.horizontal, 10)
                            .padding(.vertical, 6)
                            .background(Color.orange)
                            .foregroundColor(.white)
                            .cornerRadius(8)
                    }
                    .disabled(isConvertingLive)
                }
                .padding(.top, 4)
            }
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 10)
        .background(Color(.secondarySystemGroupedBackground))
    }

    private func photoGridCell(_ item: PhotoAssetItem, onTapPreview: @escaping () -> Void) -> some View {
        let isProtected = whitelist.isProtected(item.id)
        let isSelected = !isProtected && selectedIds.contains(item.id)
        return GeometryReader { geo in
            ZStack(alignment: .bottomLeading) {
                PhotoAssetThumbnailView(item: item, pixelSize: 260)
                    .frame(width: geo.size.width, height: geo.size.width)
                    .clipped()

                // 底部渐变信息条（体积 + 视频时长 / 表情包标签 / 废片标签）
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
                    } else if let bad = item.qualityIssueReason, categoryType == .badQuality {
                        Text(bad)
                            .font(.system(size: 8.5, weight: .semibold))
                            .foregroundColor(.orange)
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

                // 右上角勾选圆点或白名单金色盾牌锁
                VStack {
                    HStack {
                        Spacer()
                        if isProtected {
                            Image(systemName: "lock.shield.fill")
                                .font(.system(size: 18))
                                .foregroundColor(.yellow)
                                .padding(6)
                                .background(Color.black.opacity(0.45))
                                .clipShape(Circle())
                                .padding(4)
                        } else {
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
                    }
                    Spacer()
                }
            }
            .contentShape(Rectangle())
            .onTapGesture(perform: onTapPreview)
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
        guard !cachedItems.isEmpty, selectedIds.count > 0 else { return false }
        return selectedIds.count >= cachedItems.count
    }

    private func toggleSelect(_ item: PhotoAssetItem) {
        guard !whitelist.isProtected(item.id) else { return }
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
        guard !isBatchSelecting else { return }
        UIImpactFeedbackGenerator(style: .medium).impactOccurred()
        if isAllSelected {
            selectedIds.removeAll()
            selectedBytes = 0
            return
        }

        let items = cachedItems
        let protected = WhitelistStore.shared.protectedIdsSnapshot()
        if items.count <= 500 {
            var newIds = Set<String>()
            newIds.reserveCapacity(items.count)
            var bytes: Int64 = 0
            for item in items where !protected.contains(item.id) {
                newIds.insert(item.id)
                bytes += item.fileSize
            }
            selectedIds = newIds
            selectedBytes = bytes
            return
        }

        // 大相册全选切后台线程无锁构建，主线程 0 毫秒卡顿
        isBatchSelecting = true
        Task {
            let (newIds, bytes) = await Task.detached(priority: .userInitiated) {
                var set = Set<String>()
                set.reserveCapacity(items.count)
                var sum: Int64 = 0
                for item in items where !protected.contains(item.id) {
                    set.insert(item.id)
                    sum += item.fileSize
                }
                return (set, sum)
            }.value
            await MainActor.run {
                self.selectedIds = newIds
                self.selectedBytes = bytes
                self.isBatchSelecting = false
            }
        }
    }

    private func selectMonthItems(_ monthItems: [PhotoAssetItem]) {
        UIImpactFeedbackGenerator(style: .medium).impactOccurred()
        let protected = WhitelistStore.shared.protectedIdsSnapshot()
        for item in monthItems where !protected.contains(item.id) {
            if selectedIds.insert(item.id).inserted {
                selectedBytes += item.fileSize
            }
        }
    }

    private func performBatchCompressPhotos() {
        let targets = cachedItems.filter { selectedIds.contains($0.id) && !$0.isVideo }
        guard !targets.isEmpty else { return }
        isCompressingPhotos = true
        IdleTimerGuard.shared.beginKeepAwake()
        photoCompressProgressText = "正在压缩 (0/\(targets.count))..."

        Task {
            let report = await PhotoImageCompressorService.shared.batchCompressPhotos(targets) { done, total in
                Task { @MainActor in
                    self.photoCompressProgressText = "HEIF 压缩 (\(done)/\(total))..."
                }
            }
            await MainActor.run {
                IdleTimerGuard.shared.endKeepAwake()
                self.isCompressingPhotos = false
                self.selectedIds.removeAll()
                self.selectedBytes = 0
                if report.compressedCount > 0 {
                    StorageLedgerStore.shared.recordClean(
                        moduleTitle: "相册照片 HEIF 批量压缩",
                        deletedCount: report.compressedCount,
                        freedBytes: report.savedBytes
                    )
                    viewModel.totalFreedBytesInSession += report.savedBytes
                    viewModel.startScan()
                }
                resultAlertMessage = "成功压缩 \(report.compressedCount) 张大照片（跳过 \(report.skippedSmallOrProtectedCount) 张小图/白名单），原图已移入「最近删除」，预计净省 \(ByteFormatHelper.string(from: report.savedBytes))！"
            }
        }
    }

    private func performConvertLivePhotos() {
        let targets = cachedItems.filter { selectedIds.contains($0.id) && $0.isLivePhoto }
        guard !targets.isEmpty else { return }
        isConvertingLive = true
        IdleTimerGuard.shared.beginKeepAwake()
        convertProgressText = "正在转换 (0/\(targets.count))..."

        Task {
            let report = await LivePhotoConverterService.shared.convertToStillPhotos(targets) { done, total in
                Task { @MainActor in
                    self.convertProgressText = "正在转静态高清图 (\(done)/\(total))..."
                }
            }
            await MainActor.run {
                IdleTimerGuard.shared.endKeepAwake()
                self.isConvertingLive = false
                self.selectedIds.removeAll()
                self.selectedBytes = 0
                if report.convertedCount > 0 {
                    StorageLedgerStore.shared.recordClean(
                        moduleTitle: "实况照片转静态高清图",
                        deletedCount: report.convertedCount,
                        freedBytes: report.estimatedSavedBytes
                    )
                    viewModel.totalFreedBytesInSession += report.estimatedSavedBytes
                    viewModel.startScan()
                }
                resultAlertMessage = "成功将 \(report.convertedCount) 张实况照片转为静态高清照片（保留拍摄时间与定位），原实况已移入「最近删除」，预计净省 \(ByteFormatHelper.string(from: report.estimatedSavedBytes))！"
            }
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
