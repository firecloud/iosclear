//
//  AppDetailView.swift
//  TrollCleaner
//
//  单个应用的深度分析与清理控制台：
//  - 三大视图自由切换：1.「分类清理」 2.「媒体画廊（看图片/播视频）」 3.「目录浏览」
//  - 支持一键勾选全部安全缓存、按分类细选、多选媒体清理、保护区防误删
//  - 底部悬浮实时统计选中体积，一键确认安全清理
//

import SwiftUI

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

    @State private var selectedPaths: Set<String> = []
    @State private var previewItem: CacheFileItem?
    @State private var showCleanConfirm: Bool = false
    @State private var isCleaning: Bool = false
    @State private var cleanSummaryMessage: String?

    private var selectedItems: [CacheFileItem] {
        guard let result = scanResult else { return [] }
        return result.allFiles.filter { selectedPaths.contains($0.path) && $0.isDeletable }
    }

    private var selectedTotalBytes: Int64 {
        selectedItems.reduce(0) { $0 + $1.size }
    }

    var body: some View {
        ZStack(alignment: .bottom) {
            VStack(spacing: 0) {
                // 顶部应用概要卡片 + 三段视图切换
                headerSummarySection

                // 主内容区
                if isScanning {
                    scanningPlaceholder
                } else if let result = scanResult {
                    switch selectedTab {
                    case .categories:
                        categoryListView(result: result)
                    case .mediaGallery:
                        MediaGalleryView(
                            mediaItems: result.visualMediaItems,
                            selectedPaths: $selectedPaths,
                            onPreview: { item in
                                previewItem = item
                            }
                        )
                    case .directory:
                        DirectoryBrowserView(
                            allFiles: result.allFiles,
                            selectedPaths: $selectedPaths,
                            onPreview: { item in
                                previewItem = item
                            }
                        )
                    }
                } else {
                    Spacer()
                }
            }
            .background(Color(.systemGroupedBackground).ignoresSafeArea())

            // 底部悬浮清理栏
            if scanResult != nil && !isScanning {
                floatingCleanBar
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
                // 对 QQ/微信等社交 App，若已识别出大量图片视频，默认突出画廊提示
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
        .confirmationDialog(
            "确认清理选中的 \(selectedItems.count) 个文件？",
            isPresented: $showCleanConfirm,
            titleVisibility: .visible
        ) {
            Button("确认删除并释放 \(ByteFormatHelper.string(from: selectedTotalBytes))", role: .destructive) {
                executeClean(items: selectedItems)
            }
            Button("取消", role: .cancel) {}
        } message: {
            Text("核心数据库与账号配置已自动锁定保护，仅删除您勾选的可清理文件。删除后无法恢复。")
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
            ProgressView()
                .scaleEffect(1.3)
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

    // MARK: - 分类清理视图

    private func categoryListView(result: AppDeepScanResult) -> some View {
        List {
            // 快捷操作卡片：一键选中全部安全缓存 / 直达图片视频画廊
            Section {
                HStack(spacing: 10) {
                    Button(action: { selectAllSafeCache(result: result) }) {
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

                    Button(action: { selectedTab = .mediaGallery }) {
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

            // 业务分类列表
            Section(header: Text("按内容分类（点击分类可查看每个文件并预览）")) {
                ForEach(result.categorizedGroups) { group in
                    NavigationLink(destination: CategoryDetailFileListView(
                        group: group,
                        selectedPaths: $selectedPaths,
                        onPreview: { item in previewItem = item }
                    )) {
                        HStack(spacing: 12) {
                            // 左侧快捷勾选分类（保护区锁定不可勾）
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

            // 底部留白避免遮挡
            Section {
                Color.clear.frame(height: 64)
                    .listRowBackground(Color.clear)
            }
        }
        .listStyle(.insetGrouped)
    }

    // MARK: - 底部悬浮清理栏

    private var floatingCleanBar: some View {
        HStack(spacing: 12) {
            VStack(alignment: .leading, spacing: 2) {
                Text(selectedItems.isEmpty ? "请选择需要清理的缓存" : "已选 \(selectedItems.count) 项")
                    .font(.caption)
                    .foregroundColor(.secondary)
                Text(ByteFormatHelper.string(from: selectedTotalBytes))
                    .font(.headline.weight(.bold))
                    .foregroundColor(selectedItems.isEmpty ? .secondary : .orange)
            }

            Spacer()

            if !selectedPaths.isEmpty {
                Button("清空勾选") {
                    selectedPaths.removeAll()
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
                .background(selectedItems.isEmpty || isCleaning ? Color.gray : Color.red)
                .foregroundColor(.white)
                .cornerRadius(12)
            }
            .disabled(selectedItems.isEmpty || isCleaning)
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 12)
        .background(.ultraThinMaterial)
        .overlay(Divider(), alignment: .top)
    }

    // MARK: - 扫描与清理业务逻辑

    private func startDeepScan(forceRefresh: Bool) {
        if !forceRefresh, let cached = viewModel.deepScanCache[app.bundleIdentifier] {
            self.scanResult = cached
            return
        }

        scanTask?.cancel()
        isScanning = true
        selectedPaths.removeAll()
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

    private func selectAllSafeCache(result: AppDeepScanResult) {
        for item in result.safeCacheItems {
            selectedPaths.insert(item.path)
        }
    }

    private func categoryCheckIcon(_ group: CategoryGroup) -> String {
        if group.category == .protectedData { return "lock.shield.fill" }
        let deletables = group.items.filter { $0.isDeletable }
        guard !deletables.isEmpty else { return "lock.fill" }
        let selectedCount = deletables.filter { selectedPaths.contains($0.path) }.count
        if selectedCount == 0 { return "circle" }
        if selectedCount == deletables.count { return "checkmark.circle.fill" }
        return "minus.circle.fill"
    }

    private func toggleCategorySelection(_ group: CategoryGroup) {
        let deletables = group.items.filter { $0.isDeletable }
        let allSelected = !deletables.isEmpty && deletables.allSatisfy { selectedPaths.contains($0.path) }
        if allSelected {
            for item in deletables { selectedPaths.remove(item.path) }
        } else {
            for item in deletables { selectedPaths.insert(item.path) }
        }
    }

    private func executeClean(items: [CacheFileItem]) {
        guard !items.isEmpty else { return }
        isCleaning = true

        Task {
            let report = await CleanerService.shared.deleteFiles(items)
            await MainActor.run {
                isCleaning = false
                for path in report.deletedPaths {
                    selectedPaths.remove(path)
                }

                // 同步更新当前界面和全局缓存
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

/// 单个业务分类的展开文件清单页（对 QQ/微信「聊天视频」「聊天图片」默认采用大图缩略图网格，一键切换网格/列表）
private struct CategoryDetailFileListView: View {
    let group: CategoryGroup
    @Binding var selectedPaths: Set<String>
    let onPreview: (CacheFileItem) -> Void

    @State private var searchText: String = ""
    @State private var displayLimit: Int = 200
    @State private var useGridLayout: Bool

    private let gridColumns = [
        GridItem(.flexible(), spacing: 3),
        GridItem(.flexible(), spacing: 3),
        GridItem(.flexible(), spacing: 3)
    ]

    init(group: CategoryGroup, selectedPaths: Binding<Set<String>>, onPreview: @escaping (CacheFileItem) -> Void) {
        self.group = group
        self._selectedPaths = selectedPaths
        self.onPreview = onPreview
        let isVisualCat = (group.category == .chatVideos || group.category == .chatImages || group.category == .stickersAndAvatars || group.category == .socialFeeds)
        self._useGridLayout = State(initialValue: isVisualCat)
    }

    private var filteredItems: [CacheFileItem] {
        let q = searchText.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        if q.isEmpty { return group.items }
        return group.items.filter {
            $0.fileName.lowercased().contains(q) ||
            $0.relativePath.lowercased().contains(q) ||
            $0.hintLabel.lowercased().contains(q)
        }
    }

    private var hasVisualMedia: Bool {
        group.items.contains { $0.mediaKind.isVisualMedia }
    }

    var body: some View {
        Group {
            if useGridLayout && hasVisualMedia {
                ScrollView {
                    HStack {
                        Text("共 \(filteredItems.count) 项 · \(ByteFormatHelper.string(from: group.totalSize)) · 点图直接看/播放")
                            .font(.caption)
                            .foregroundColor(.secondary)
                        Spacer()
                    }
                    .padding(.horizontal, 12)
                    .padding(.vertical, 8)

                    LazyVGrid(columns: gridColumns, spacing: 3) {
                        ForEach(Array(filteredItems.prefix(displayLimit))) { item in
                            MediaThumbnailCell(
                                item: item,
                                isSelected: selectedPaths.contains(item.path),
                                isSelectionMode: false,
                                onTapCell: { onPreview(item) },
                                onTapCheck: {
                                    guard item.isDeletable else { return }
                                    if selectedPaths.contains(item.path) {
                                        selectedPaths.remove(item.path)
                                    } else {
                                        selectedPaths.insert(item.path)
                                    }
                                }
                            )
                        }
                    }
                    .padding(.horizontal, 3)

                    if filteredItems.count > displayLimit {
                        Button("加载更多（剩余 \(filteredItems.count - displayLimit) 项）") {
                            displayLimit += 200
                        }
                        .font(.subheadline.weight(.medium))
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 12)
                        .background(Color(.secondarySystemGroupedBackground))
                        .cornerRadius(10)
                        .padding(12)
                    }

                    Color.clear.frame(height: 80)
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

                    Section(header: Text("共 \(filteredItems.count) 个文件 · \(ByteFormatHelper.string(from: group.totalSize))")) {
                        ForEach(Array(filteredItems.prefix(displayLimit))) { item in
                            FileItemRowView(
                                item: item,
                                isSelected: selectedPaths.contains(item.path),
                                onToggleSelect: {
                                    guard item.isDeletable else { return }
                                    if selectedPaths.contains(item.path) {
                                        selectedPaths.remove(item.path)
                                    } else {
                                        selectedPaths.insert(item.path)
                                    }
                                },
                                onTapPreview: { onPreview(item) }
                            )
                        }

                        if filteredItems.count > displayLimit {
                            Button("加载更多（剩余 \(filteredItems.count - displayLimit) 项）") {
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

    private var isAllSelected: Bool {
        let deletables = filteredItems.filter { $0.isDeletable }
        return !deletables.isEmpty && deletables.allSatisfy { selectedPaths.contains($0.path) }
    }

    private func toggleAll() {
        let deletables = filteredItems.filter { $0.isDeletable }
        if isAllSelected {
            for item in deletables { selectedPaths.remove(item.path) }
        } else {
            for item in deletables { selectedPaths.insert(item.path) }
        }
    }
}
