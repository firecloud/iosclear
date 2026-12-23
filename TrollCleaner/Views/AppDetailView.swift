//
//  AppDetailView.swift
//  TrollCleaner
//
//  单个应用的深度分析与清理控制台（v1.2.0 极速响应重构版）：
//  - 勾选状态彻底交由 O(1) 增量 CacheSelectionStore 管理，微信/QQ 十万级文件下点选图片/视频毫秒级打勾零卡顿
//  - 底部清理条独立为 FloatingCleanBar 子视图，勾选变动不再重绘整个父界面
//  - 分类详情页缓存筛选结果，聊天视频与聊天图片默认 3 列大图缩略图网格浏览
//

import SwiftUI
import UIKit

enum AppDetailTab: String, CaseIterable, Identifiable {
    case categories = "分类清理"
    case mediaGallery = "图片与视频"
    case directory = "目录浏览"

    var id: String { rawValue }
}

struct AppDetailView: View {
    let app: AppContainerInfo

    @EnvironmentObject private var viewModel: CleanerViewModel

    @State private var selectedTab: AppDetailTab = .categories
    @State private var scanResult: AppDeepScanResult?
    @State private var isScanning: Bool = false
    @State private var progressInfo = DeepScanProgress(scannedCount: 0, totalBytesFound: 0, visualMediaCount: 0, currentDirectory: "准备扫描...")
    @State private var scanTask: Task<Void, Never>?

    /// 使用 @State 持有 O(1) 勾选存储引用，使 AppDetailView 本身不订阅勾选频繁变动（点选时父视图 0 次重绘！）
    @State private var selection = CacheSelectionStore()

    @State private var previewItem: CacheFileItem?
    @State private var isCleaning: Bool = false
    @State private var cleanSummaryMessage: String?

    var body: some View {
        ZStack(alignment: .bottom) {
            VStack(spacing: 0) {
                headerSummarySection

                if isScanning {
                    scanningPlaceholder
                } else if let result = scanResult {
                    switch selectedTab {
                    case .categories:
                        CategoryListTabView(
                            result: result,
                            selection: selection,
                            onJumpToGallery: { selectedTab = .mediaGallery },
                            onPreview: { item in previewItem = item }
                        )
                    case .mediaGallery:
                        MediaGalleryView(
                            mediaItems: result.visualMediaItems,
                            selection: selection,
                            onPreview: { item in previewItem = item }
                        )
                    case .directory:
                        DirectoryBrowserView(
                            allFiles: result.allFiles,
                            selection: selection,
                            onPreview: { item in previewItem = item }
                        )
                    }
                } else {
                    Spacer()
                }
            }
            .background(Color(.systemGroupedBackground).ignoresSafeArea())

            if scanResult != nil && !isScanning {
                FloatingCleanBar(
                    selection: selection,
                    isCleaning: isCleaning,
                    onConfirmClean: {
                        if let result = scanResult {
                            let items = selection.resolvedItems(from: result.fileByPath)
                            executeClean(items: items)
                        }
                    }
                )
            }
        }
        .navigationTitle(app.displayName)
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .navigationBarTrailing) {
                Button(action: { startDeepScan(forceRefresh: true) }) {
                    Image(systemName: "arrow.clockwise")
                }
                .disabled(isScanning || isCleaning)
            }
        }
        .onAppear {
            if let cached = viewModel.deepScanCache[app.bundleIdentifier] {
                self.scanResult = cached
            } else {
                startDeepScan(forceRefresh: false)
            }
        }
        .onDisappear {
            scanTask?.cancel()
        }
        .sheet(item: $previewItem) { item in
            MediaPreviewSheet(item: item) { deletedItem in
                executeClean(items: [deletedItem])
            }
        }
        .alert("清理完成", isPresented: Binding(
            get: { cleanSummaryMessage != nil },
            set: { if !$0 { cleanSummaryMessage = nil } }
        )) {
            Button("好的", role: .cancel) {}
        } message: {
            Text(cleanSummaryMessage ?? "")
        }
    }

    // MARK: - 顶部概览与分段切换器

    private var headerSummarySection: some View {
        VStack(spacing: 10) {
            HStack(spacing: 12) {
                AppIconView(app: app, size: 46)
                VStack(alignment: .leading, spacing: 3) {
                    HStack(spacing: 6) {
                        Text(app.displayName)
                            .font(.headline)
                            .lineLimit(1)
                        if app.profile.isSocialPriority {
                            Text(app.profile.rawValue)
                                .font(.caption2.weight(.semibold))
                                .padding(.horizontal, 6)
                                .padding(.vertical, 2)
                                .background(Color.accentColor.opacity(0.15))
                                .foregroundColor(.accentColor)
                                .cornerRadius(5)
                        }
                    }

                    if let result = scanResult {
                        Text("共 \(result.scannedFileCount) 文件 · 含 \(result.visualMediaItems.count) 个图片/视频 · 可清理 \(ByteFormatHelper.string(from: result.cleanableSize))")
                            .font(.caption)
                            .foregroundColor(.secondary)
                    } else {
                        Text(app.bundleIdentifier)
                            .font(.caption)
                            .foregroundColor(.secondary)
                    }
                }
                Spacer()
            }

            Picker("视图模式", selection: $selectedTab) {
                ForEach(AppDetailTab.allCases) { tab in
                    Text(tabTitle(tab)).tag(tab)
                }
            }
            .pickerStyle(.segmented)
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 10)
        .background(Color(.secondarySystemGroupedBackground))
    }

    private func tabTitle(_ tab: AppDetailTab) -> String {
        if tab == .mediaGallery, let count = scanResult?.visualMediaItems.count, count > 0 {
            return "图片与视频(\(count))"
        }
        return tab.rawValue
    }

    // MARK: - 扫描中动画视图

    private var scanningPlaceholder: some View {
        VStack(spacing: 16) {
            Spacer()
            ProgressView().scaleEffect(1.3)
            Text("正在穿透识别容器与无后缀图片/视频...")
                .font(.headline)
            VStack(spacing: 6) {
                Text("已分析 \(progressInfo.scannedCount) 个文件 · \(ByteFormatHelper.string(from: progressInfo.totalBytesFound))")
                    .font(.subheadline)
                    .foregroundColor(.primary)
                Text("已发现可视图片/视频：\(progressInfo.visualMediaCount) 个")
                    .font(.subheadline.weight(.semibold))
                    .foregroundColor(.accentColor)
                Text(progressInfo.currentDirectory)
                    .font(.caption)
                    .foregroundColor(.secondary)
                    .lineLimit(1)
                    .padding(.horizontal, 24)
            }
            Spacer()
        }
        .frame(maxWidth: .infinity)
    }

    // MARK: - 扫描与清理逻辑

    private func startDeepScan(forceRefresh: Bool) {
        if !forceRefresh, let cached = viewModel.deepScanCache[app.bundleIdentifier] {
            self.scanResult = cached
            return
        }

        scanTask?.cancel()
        isScanning = true
        selection.clearAll()
        progressInfo = DeepScanProgress(scannedCount: 0, totalBytesFound: 0, visualMediaCount: 0, currentDirectory: "正在打开容器...")

        scanTask = Task {
            let result = await ContainerScanner.shared.deepScan(app: app) { progress in
                Task { @MainActor in
                    self.progressInfo = progress
                }
            }
            if !Task.isCancelled {
                self.scanResult = result
                self.isScanning = false
                viewModel.updateDeepScanResult(result)
            }
        }
    }

    private func executeClean(items: [CacheFileItem]) {
        guard !items.isEmpty else { return }
        isCleaning = true

        Task {
            let report = await CleanerService.shared.deleteFiles(items)
            await MainActor.run {
                isCleaning = false
                selection.removeDeletedPaths(report.deletedPaths)

                viewModel.recordCleanedFiles(for: app.bundleIdentifier, report: report)
                if let updated = viewModel.deepScanCache[app.bundleIdentifier] {
                    self.scanResult = updated
                }

                var msg = "成功清理 \(report.deletedCount) 个文件，释放空间 \(ByteFormatHelper.string(from: report.freedBytes))。"
                if report.skippedProtectedCount > 0 {
                    msg += "\n已自动保护跳过 \(report.skippedProtectedCount) 个核心数据文件。"
                }
                if report.failedCount > 0 {
                    msg += "\n另有 \(report.failedCount) 个文件被系统占用未能删除：\(report.firstErrorMessage ?? "权限受限")"
                }
                cleanSummaryMessage = msg
            }
        }
    }
}

/// 独立的底部悬浮清理栏（仅自己监听 CacheSelectionStore 增量计数与确认弹窗，0 毫秒响应）
private struct FloatingCleanBar: View {
    @ObservedObject var selection: CacheSelectionStore
    let isCleaning: Bool
    let onConfirmClean: () -> Void

    @State private var showCleanConfirm: Bool = false

    var body: some View {
        HStack(spacing: 12) {
            VStack(alignment: .leading, spacing: 2) {
                Text(selection.selectedCount == 0 ? "请选择需要清理的缓存" : "已选 \(selection.selectedCount) 项")
                    .font(.caption)
                    .foregroundColor(.secondary)
                Text(ByteFormatHelper.string(from: selection.selectedBytes))
                    .font(.headline.weight(.bold))
                    .foregroundColor(selection.selectedCount == 0 ? .secondary : .orange)
            }

            Spacer()

            if selection.selectedCount > 0 {
                Button("清空勾选") {
                    selection.clearAll()
                }
                .font(.caption.weight(.medium))
                .foregroundColor(.secondary)
            }

            Button(action: { showCleanConfirm = true }) {
                HStack(spacing: 6) {
                    if isCleaning {
                        ProgressView().tint(.white).scaleEffect(0.8)
                    } else {
                        Image(systemName: "trash.fill")
                    }
                    Text(isCleaning ? "清理中..." : "立即清理")
                        .fontWeight(.semibold)
                }
                .padding(.horizontal, 18)
                .padding(.vertical, 11)
                .background(selection.selectedCount == 0 || isCleaning ? Color.gray : Color.red)
                .foregroundColor(.white)
                .cornerRadius(12)
            }
            .disabled(selection.selectedCount == 0 || isCleaning)
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 12)
        .background(.ultraThinMaterial)
        .overlay(Divider(), alignment: .top)
        .confirmationDialog(
            "确认清理选中的 \(selection.selectedCount) 个文件？",
            isPresented: $showCleanConfirm,
            titleVisibility: .visible
        ) {
            Button("确认删除并释放 \(ByteFormatHelper.string(from: selection.selectedBytes))", role: .destructive) {
                onConfirmClean()
            }
            Button("取消", role: .cancel) {}
        } message: {
            Text("核心数据库与账号配置已自动锁定保护，仅删除您勾选的可清理文件。删除后无法恢复。")
        }
    }
}

/// 独立的分类列表页签视图
private struct CategoryListTabView: View {
    let result: AppDeepScanResult
    @ObservedObject var selection: CacheSelectionStore
    let onJumpToGallery: () -> Void
    let onPreview: (CacheFileItem) -> Void

    var body: some View {
        List {
            Section {
                HStack(spacing: 10) {
                    Button(action: {
                        UIImpactFeedbackGenerator(style: .medium).impactOccurred()
                        selection.selectMany(result.safeCacheItems)
                    }) {
                        HStack(spacing: 6) {
                            Image(systemName: "checkmark.seal.fill")
                            VStack(alignment: .leading, spacing: 1) {
                                Text("一键勾选安全缓存")
                                    .font(.caption.weight(.semibold))
                                Text(ByteFormatHelper.string(from: result.safeCacheSize))
                                    .font(.caption2)
                                    .opacity(0.85)
                            }
                        }
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 10)
                        .padding(.horizontal, 8)
                        .background(Color.green.opacity(0.15))
                        .foregroundColor(.green)
                        .cornerRadius(10)
                    }
                    .buttonStyle(.plain)

                    Button(action: onJumpToGallery) {
                        HStack(spacing: 6) {
                            Image(systemName: "photo.on.rectangle.angled")
                            VStack(alignment: .leading, spacing: 1) {
                                Text("去画廊看图播视频")
                                    .font(.caption.weight(.semibold))
                                Text("\(result.visualMediaItems.count) 个媒体")
                                    .font(.caption2)
                                    .opacity(0.85)
                            }
                        }
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 10)
                        .padding(.horizontal, 8)
                        .background(Color.blue.opacity(0.15))
                        .foregroundColor(.blue)
                        .cornerRadius(10)
                    }
                    .buttonStyle(.plain)
                }
                .listRowInsets(EdgeInsets(top: 8, leading: 12, bottom: 8, trailing: 12))
            }

            Section(header: Text("按内容分类（点击分类可查看每个文件并预览）")) {
                ForEach(result.categorizedGroups) { group in
                    NavigationLink(destination: CategoryDetailFileListView(
                        group: group,
                        selection: selection,
                        onPreview: onPreview
                    )) {
                        HStack(spacing: 12) {
                            Button(action: { toggleCategorySelection(group) }) {
                                Image(systemName: categoryCheckIcon(group))
                                    .font(.title3)
                                    .foregroundColor(group.category == .protectedData ? .red : .accentColor)
                            }
                            .buttonStyle(.plain)
                            .disabled(group.category == .protectedData)

                            Image(systemName: group.category.systemIcon)
                                .font(.title3)
                                .foregroundColor(group.category.tintColor)
                                .frame(width: 28)

                            VStack(alignment: .leading, spacing: 3) {
                                HStack {
                                    Text(group.category.rawValue)
                                        .font(.subheadline.weight(.semibold))
                                    Spacer()
                                    Text(ByteFormatHelper.string(from: group.totalSize))
                                        .font(.subheadline.weight(.bold))
                                        .foregroundColor(group.category == .protectedData ? .secondary : .primary)
                                }
                                Text("\(group.items.count) 个文件 · \(group.category.subtitle)")
                                    .font(.caption2)
                                    .foregroundColor(.secondary)
                                    .lineLimit(2)
                            }
                        }
                        .padding(.vertical, 4)
                    }
                }
            }

            Section {
                Color.clear.frame(height: 64)
                    .listRowBackground(Color.clear)
            }
        }
        .listStyle(.insetGrouped)
    }

    private func categoryCheckIcon(_ group: CategoryGroup) -> String {
        if group.category == .protectedData { return "lock.shield.fill" }
        var deletableCount = 0
        var selectedCount = 0
        for item in group.items where item.isDeletable {
            deletableCount += 1
            if selection.contains(item.path) { selectedCount += 1 }
        }
        if deletableCount == 0 { return "lock.fill" }
        if selectedCount == 0 { return "circle" }
        if selectedCount == deletableCount { return "checkmark.circle.fill" }
        return "minus.circle.fill"
    }

    private func toggleCategorySelection(_ group: CategoryGroup) {
        UIImpactFeedbackGenerator(style: .light).impactOccurred()
        let deletables = group.items.filter { $0.isDeletable }
        let allSelected = !deletables.isEmpty && deletables.allSatisfy { selection.contains($0.path) }
        if allSelected {
            selection.deselectMany(deletables)
        } else {
            selection.selectMany(deletables)
        }
    }
}

/// 单个业务分类的展开文件清单页（缓存筛选结果，微信/QQ 图片视频网格打勾毫秒级丝滑响应）
private struct CategoryDetailFileListView: View {
    let group: CategoryGroup
    @ObservedObject var selection: CacheSelectionStore
    let onPreview: (CacheFileItem) -> Void

    @State private var searchText: String = ""
    @State private var displayLimit: Int = 200
    @State private var useGridLayout: Bool
    @State private var cachedItems: [CacheFileItem] = []

    private let gridColumns = [
        GridItem(.flexible(), spacing: 3),
        GridItem(.flexible(), spacing: 3),
        GridItem(.flexible(), spacing: 3)
    ]

    init(group: CategoryGroup, selection: CacheSelectionStore, onPreview: @escaping (CacheFileItem) -> Void) {
        self.group = group
        self.selection = selection
        self.onPreview = onPreview
        let isVisualCat = (group.category == .chatVideos || group.category == .chatImages || group.category == .stickersAndAvatars || group.category == .socialFeeds)
        self._useGridLayout = State(initialValue: isVisualCat)
        self._cachedItems = State(initialValue: group.items)
    }

    private var hasVisualMedia: Bool {
        group.items.contains { $0.mediaKind.isVisualMedia }
    }

    var body: some View {
        Group {
            if useGridLayout && hasVisualMedia {
                ScrollView {
                    HStack {
                        Text("共 \(cachedItems.count) 项 · \(ByteFormatHelper.string(from: group.totalSize)) · 点图预览 / 点圆点勾选")
                            .font(.caption)
                            .foregroundColor(.secondary)
                        Spacer()
                    }
                    .padding(.horizontal, 12)
                    .padding(.vertical, 8)

                    LazyVGrid(columns: gridColumns, spacing: 3) {
                        ForEach(Array(cachedItems.prefix(displayLimit))) { item in
                            MediaThumbnailCell(
                                item: item,
                                isSelected: selection.contains(item.path),
                                isSelectionMode: false,
                                onTapCell: { onPreview(item) },
                                onTapCheck: {
                                    UIImpactFeedbackGenerator(style: .light).impactOccurred()
                                    selection.toggle(item)
                                }
                            )
                        }
                    }
                    .padding(.horizontal, 3)

                    if cachedItems.count > displayLimit {
                        Button("加载更多（剩余 \(cachedItems.count - displayLimit) 项）") {
                            displayLimit += 200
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
                .background(Color(.systemGroupedBackground).ignoresSafeArea())
            } else {
                List {
                    if group.category == .protectedData {
                        Section {
                            HStack(spacing: 10) {
                                Image(systemName: "lock.shield.fill")
                                    .foregroundColor(.red)
                                Text("此分类包含聊天记录数据库与登录配置文件，系统已锁定禁止勾选删除，以防数据损坏。")
                                    .font(.caption)
                                    .foregroundColor(.secondary)
                            }
                        }
                    }

                    Section(header: Text("共 \(cachedItems.count) 个文件 · \(ByteFormatHelper.string(from: group.totalSize))")) {
                        ForEach(Array(cachedItems.prefix(displayLimit))) { item in
                            FileItemRowView(
                                item: item,
                                isSelected: selection.contains(item.path),
                                onToggleSelect: {
                                    UIImpactFeedbackGenerator(style: .light).impactOccurred()
                                    selection.toggle(item)
                                },
                                onTapPreview: { onPreview(item) }
                            )
                        }

                        if cachedItems.count > displayLimit {
                            Button("加载更多（剩余 \(cachedItems.count - displayLimit) 项）") {
                                displayLimit += 200
                            }
                            .font(.subheadline.weight(.medium))
                        }
                    }
                }
                .listStyle(.insetGrouped)
            }
        }
        .navigationTitle(group.category.rawValue)
        .searchable(text: $searchText, prompt: "按文件名、目录或类型搜索")
        .onChange(of: searchText) { newQuery in
            rebuildFilteredItems(query: newQuery)
        }
        .onChange(of: group.items.count) { _ in
            rebuildFilteredItems(query: searchText)
        }
        .toolbar {
            ToolbarItem(placement: .navigationBarTrailing) {
                HStack(spacing: 12) {
                    if hasVisualMedia {
                        Button(action: { useGridLayout.toggle() }) {
                            Image(systemName: useGridLayout ? "list.bullet" : "square.grid.2x2")
                        }
                    }
                    if group.category != .protectedData {
                        Button(isAllSelected ? "取消全选" : "全选本类") {
                            toggleAll()
                        }
                    }
                }
            }
        }
    }

    private func rebuildFilteredItems(query: String) {
        let q = query.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        if q.isEmpty {
            cachedItems = group.items
        } else {
            cachedItems = group.items.filter {
                $0.fileName.lowercased().contains(q) ||
                $0.relativePath.lowercased().contains(q) ||
                $0.hintLabel.lowercased().contains(q)
            }
        }
    }

    private var isAllSelected: Bool {
        let deletables = cachedItems.filter { $0.isDeletable }
        return !deletables.isEmpty && deletables.allSatisfy { selection.contains($0.path) }
    }

    private func toggleAll() {
        UIImpactFeedbackGenerator(style: .medium).impactOccurred()
        let deletables = cachedItems.filter { $0.isDeletable }
        if isAllSelected {
            selection.deselectMany(deletables)
        } else {
            selection.selectMany(deletables)
        }
    }
}
