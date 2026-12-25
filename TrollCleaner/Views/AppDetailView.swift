//
//  AppDetailView.swift
//  TrollCleaner
//
//  单个应用的深度分析与清理控制台（v1.3.0 响应式状态与稳定删除重构版）：
//  1. 引入独立共享控制器 AppDetailController，统一驱动「分类清理 / 分类子页 / 图片与视频 / 目录浏览」
//  2. 修复「在视频选择界面选完视频回到上一级点立即删除无效」：
//     - 全工程删除确认改用 iOS 15 100% 稳定的原生 .alert 对话框
//     - 分类子页（视频/图片选择界面）底部直接内置立即清理栏，选完当场可删，退回上一级点删除同样 100% 生效
//  3. 修复「在视频预览界面点删除后，回到选择界面该视频仍残留」：
//     - 分类子页不再使用静态值快照，而是实时响应式读取最新 scanResult，删除关闭预览的瞬间立即消失
//  4. 保持 CacheSelectionStore O(1) 增量计数与独立订阅，微信/QQ 十万文件打勾零卡顿
//

import SwiftUI
import UIKit

enum AppDetailTab: String, CaseIterable, Identifiable {
    case categories = "分类清理"
    case mediaGallery = "图片与视频"
    case directory = "目录浏览"

    var id: String { rawValue }
}

/// 单应用详情页共享响应式控制器（仅在扫描/清理完成后发布变化，不因单次打勾触发整页重绘）
@MainActor
final class AppDetailController: ObservableObject {
    @Published var scanResult: AppDeepScanResult?
    @Published var isScanning: Bool = false
    @Published var isCleaning: Bool = false
    @Published var cleanProgress: CleanProgress?
    @Published var progressInfo = DeepScanProgress(
        scannedCount: 0,
        totalBytesFound: 0,
        visualMediaCount: 0,
        currentDirectory: "准备扫描..."
    )
    /// 每次扫描或删除后递增，通知所有子视图精准同步最新列表
    @Published var dataRevision: Int = 0

    /// O(1) 增量勾选存储（独立于 controller 的 objectWillChange，确保打勾零卡顿）
    let selection = CacheSelectionStore()

    private var scanTask: Task<Void, Never>?

    func loadOrScan(app: AppContainerInfo, viewModel: CleanerViewModel, forceRefresh: Bool) {
        if !forceRefresh, let cached = viewModel.deepScanCache[app.bundleIdentifier] {
            self.scanResult = cached
            self.dataRevision += 1
            return
        }

        scanTask?.cancel()
        isScanning = true
        IdleTimerGuard.shared.beginKeepAwake()
        selection.clearAll()
        progressInfo = DeepScanProgress(scannedCount: 0, totalBytesFound: 0, visualMediaCount: 0, currentDirectory: "正在打开容器...")

        scanTask = Task {
            let result = await ContainerScanner.shared.deepScan(app: app) { [weak self] progress in
                Task { @MainActor in
                    self?.progressInfo = progress
                }
            }
            IdleTimerGuard.shared.endKeepAwake()
            if !Task.isCancelled {
                self.scanResult = result
                self.isScanning = false
                self.dataRevision += 1
                viewModel.updateDeepScanResult(result)
            } else {
                self.isScanning = false
            }
        }
    }

    func cancelScanningIfNeeded() {
        if isScanning {
            scanTask?.cancel()
            isScanning = false
        }
    }

    /// 清理当前选中的所有文件（无论在视频选择子页还是上一级详情页点击均 100% 生效）
    func cleanCurrentSelection(app: AppContainerInfo, viewModel: CleanerViewModel, onFinished: @escaping (String) -> Void) {
        guard let result = scanResult else { return }
        let items = selection.resolvedItems(from: result.fileByPath)
        guard !items.isEmpty else {
            selection.clearAll()
            return
        }
        executeClean(items: items, app: app, viewModel: viewModel, onFinished: onFinished)
    }

    /// 执行清理指定文件并实时同步所有子视图（含预览页单删后立刻移除该项）
    func executeClean(items: [CacheFileItem], app: AppContainerInfo, viewModel: CleanerViewModel, onFinished: @escaping (String) -> Void) {
        guard !items.isEmpty, !isCleaning else { return }
        isCleaning = true
        cleanProgress = CleanProgress(processedCount: 0, totalCount: items.count, deletedCount: 0, freedBytes: 0)
        IdleTimerGuard.shared.beginKeepAwake()

        Task {
            let report = await CleanerService.shared.deleteFiles(items) { [weak self] prog in
                Task { @MainActor in
                    self?.cleanProgress = prog
                }
            }
            await MainActor.run {
                IdleTimerGuard.shared.endKeepAwake()
                self.isCleaning = false
                self.cleanProgress = nil

                // 先同步更新全局 ViewModel，再立即写回本控制器并递增 revision 触发全部子页面瞬间移除已删项
                viewModel.recordCleanedFiles(for: app.bundleIdentifier, report: report)
                StorageLedgerStore.shared.recordClean(
                    moduleTitle: app.displayName,
                    deletedCount: report.deletedCount,
                    freedBytes: report.freedBytes
                )
                if let updated = viewModel.deepScanCache[app.bundleIdentifier] {
                    self.scanResult = updated
                } else if let current = self.scanResult {
                    let remaining = current.allFiles.filter { !report.deletedPaths.contains($0.path) }
                    self.scanResult = AppDeepScanResult(
                        app: current.app,
                        allFiles: remaining,
                        scannedDate: current.scannedDate,
                        scannedFileCount: remaining.count
                    )
                }
                let lookup = self.scanResult?.fileByPath ?? [:]
                self.selection.removeDeletedPaths(report.deletedPaths, remainingLookup: lookup)
                self.dataRevision += 1

                var msg = "成功清理 \(report.deletedCount) 个文件，释放空间 \(ByteFormatHelper.string(from: report.freedBytes))。"
                if report.skippedProtectedCount > 0 {
                    msg += "\n已自动保护跳过 \(report.skippedProtectedCount) 个核心数据文件。"
                }
                if report.failedCount > 0 {
                    msg += "\n另有 \(report.failedCount) 个文件被系统占用未能删除：\(report.firstErrorMessage ?? "权限受限")"
                }
                onFinished(msg)
            }
        }
    }

    /// 实时查询某业务分类当前的最新分组（杜绝推送子页使用过期快照）
    func currentGroup(for category: CacheCategory) -> CategoryGroup? {
        scanResult?.categorizedGroups.first(where: { $0.category == category })
    }
}

struct AppDetailView: View {
    let app: AppContainerInfo

    @EnvironmentObject private var viewModel: CleanerViewModel
    @StateObject private var controller = AppDetailController()

    @State private var selectedTab: AppDetailTab = .categories
    @State private var previewContext: MediaPreviewContext?
    @State private var cleanAlertMessage: String?
    @State private var exportShareURL: URL?
    @State private var isExportingBatch: Bool = false
    @State private var exportProgressText: String = ""

    var body: some View {
        ZStack(alignment: .bottom) {
            VStack(spacing: 0) {
                headerSummarySection

                if controller.isScanning {
                    scanningPlaceholder
                } else if let result = controller.scanResult {
                    switch selectedTab {
                    case .categories:
                        CategoryListTabView(
                            app: app,
                            result: result,
                            controller: controller,
                            selection: controller.selection,
                            onJumpToGallery: { selectedTab = .mediaGallery },
                            onPreview: { item in previewContext = MediaPreviewContext(items: [item], initialIndex: 0) }
                        )
                    case .mediaGallery:
                        MediaGalleryView(
                            mediaItems: result.visualMediaItems,
                            dataRevision: controller.dataRevision,
                            selection: controller.selection,
                            onPreviewContext: { ctx in previewContext = ctx }
                        )
                    case .directory:
                        DirectoryBrowserView(
                            appName: app.displayName,
                            allFiles: result.allFiles,
                            selection: controller.selection,
                            onPreview: { item in previewContext = MediaPreviewContext(items: [item], initialIndex: 0) }
                        )
                    }
                } else {
                    Spacer()
                }
            }
            .background(Color(.systemGroupedBackground).ignoresSafeArea())

            if controller.scanResult != nil && !controller.isScanning {
                FloatingCleanBar(
                    selection: controller.selection,
                    isCleaning: controller.isCleaning || isExportingBatch,
                    cleanProgress: controller.cleanProgress,
                    exportStatusText: isExportingBatch ? exportProgressText : nil,
                    onBatchSaveToAlbum: { runBatchSaveToAlbum() },
                    onBatchExportZip: { runBatchExportZip() },
                    onConfirmClean: {
                        controller.cleanCurrentSelection(app: app, viewModel: viewModel) { msg in
                            cleanAlertMessage = msg
                        }
                    }
                )
            }
        }
        .navigationTitle(app.displayName)
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .navigationBarTrailing) {
                Button(action: {
                    controller.loadOrScan(app: app, viewModel: viewModel, forceRefresh: true)
                }) {
                    Image(systemName: "arrow.clockwise")
                }
                .disabled(controller.isScanning || controller.isCleaning)
            }
        }
        .onAppear {
            if controller.scanResult == nil && !controller.isScanning {
                controller.loadOrScan(app: app, viewModel: viewModel, forceRefresh: false)
            } else if let cached = viewModel.deepScanCache[app.bundleIdentifier],
                      cached.scannedFileCount != controller.scanResult?.scannedFileCount {
                controller.scanResult = cached
                controller.dataRevision += 1
            }
        }
        .sheet(item: $previewContext) { ctx in
            MediaPreviewSheet(
                items: ctx.items,
                initialIndex: ctx.initialIndex,
                selection: controller.selection
            ) { deletedItem in
                controller.executeClean(items: [deletedItem], app: app, viewModel: viewModel) { msg in
                    cleanAlertMessage = msg
                }
            }
        }
        .sheet(isPresented: Binding(
            get: { exportShareURL != nil },
            set: { if !$0 { exportShareURL = nil } }
        )) {
            if let url = exportShareURL {
                ShareSheet(activityItems: [url])
            }
        }
        .alert("清理完成", isPresented: Binding(
            get: { cleanAlertMessage != nil },
            set: { if !$0 { cleanAlertMessage = nil } }
        )) {
            Button("好的", role: .cancel) {}
        } message: {
            Text(cleanAlertMessage ?? "")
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

                    if let result = controller.scanResult {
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
        if tab == .mediaGallery, let count = controller.scanResult?.visualMediaItems.count, count > 0 {
            return "图片与视频(\(count))"
        }
        return tab.rawValue
    }

    // MARK: - 批量保存至相册与打包 ZIP 导出

    private func runBatchSaveToAlbum() {
        guard let result = controller.scanResult else { return }
        let items = controller.selection.resolvedItems(from: result.fileByPath)
        guard !items.isEmpty else { return }
        isExportingBatch = true
        IdleTimerGuard.shared.beginKeepAwake()
        exportProgressText = "正在存相册..."

        Task {
            let report = await BatchExportService.shared.batchSaveToPhotoLibrary(items: items) { done, total in
                Task { @MainActor in
                    self.exportProgressText = "存相册 \(done)/\(total)"
                }
            }
            await MainActor.run {
                IdleTimerGuard.shared.endKeepAwake()
                self.isExportingBatch = false
                self.exportProgressText = ""
                var msg = "已成功将 \(report.savedCount) 个图片/视频保存到手机系统相册。"
                if report.skippedNonMediaCount > 0 {
                    msg += "\n已跳过 \(report.skippedNonMediaCount) 个非媒体文件（文档/语音可使用「打包 ZIP 导出」）。"
                }
                if report.failedCount > 0 {
                    msg += "\n另有 \(report.failedCount) 个保存失败：\(report.firstError ?? "格式不支持")"
                }
                self.cleanAlertMessage = msg
            }
        }
    }

    private func runBatchExportZip() {
        guard let result = controller.scanResult else { return }
        let items = controller.selection.resolvedItems(from: result.fileByPath)
        guard !items.isEmpty else { return }
        isExportingBatch = true
        IdleTimerGuard.shared.beginKeepAwake()
        exportProgressText = "正在打包 ZIP..."

        Task {
            do {
                let zipURL = try await BatchExportService.shared.createZipArchive(
                    from: items,
                    archivePrefix: app.displayName
                ) { done, total in
                    Task { @MainActor in
                        self.exportProgressText = "打包 \(done)/\(total)"
                    }
                }
                await MainActor.run {
                    IdleTimerGuard.shared.endKeepAwake()
                    self.isExportingBatch = false
                    self.exportProgressText = ""
                    self.exportShareURL = zipURL
                }
            } catch {
                await MainActor.run {
                    IdleTimerGuard.shared.endKeepAwake()
                    self.isExportingBatch = false
                    self.exportProgressText = ""
                    self.cleanAlertMessage = "打包 ZIP 失败：\(error.localizedDescription)"
                }
            }
        }
    }

    // MARK: - 扫描中动画视图

    private var scanningPlaceholder: some View {
        VStack(spacing: 16) {
            Spacer()
            ProgressView().scaleEffect(1.3)
            Text("正在穿透识别容器与无后缀图片/视频...")
                .font(.headline)
            VStack(spacing: 6) {
                Text("已分析 \(controller.progressInfo.scannedCount) 个文件 · \(ByteFormatHelper.string(from: controller.progressInfo.totalBytesFound))")
                    .font(.subheadline)
                    .foregroundColor(.primary)
                Text("已发现可视图片/视频：\(controller.progressInfo.visualMediaCount) 个")
                    .font(.subheadline.weight(.semibold))
                    .foregroundColor(.accentColor)
                Text(controller.progressInfo.currentDirectory)
                    .font(.caption)
                    .foregroundColor(.secondary)
                    .lineLimit(1)
                    .padding(.horizontal, 24)
            }
            Spacer()
        }
        .frame(maxWidth: .infinity)
    }
}

/// 独立的底部悬浮清理栏（含实时清理进度条 + 批量导出/存相册菜单 + O(1) 增量计数 + 原生 .alert 确认）
struct FloatingCleanBar: View {
    @ObservedObject var selection: CacheSelectionStore
    let isCleaning: Bool
    var cleanProgress: CleanProgress? = nil
    var exportStatusText: String? = nil
    var onBatchSaveToAlbum: (() -> Void)? = nil
    var onBatchExportZip: (() -> Void)? = nil
    let onConfirmClean: () -> Void

    @State private var showCleanConfirm: Bool = false

    var body: some View {
        VStack(spacing: 8) {
            // 清理进行中：展示醒目的实时进度条、已处理项数/总数与实时已释放体积
            if let prog = cleanProgress, isCleaning {
                VStack(spacing: 6) {
                    HStack {
                        HStack(spacing: 6) {
                            ProgressView().scaleEffect(0.8)
                            Text("正在清理 \(prog.processedCount) / \(prog.totalCount) 项 (\(Int(prog.fraction * 100))%)")
                                .font(.caption.weight(.semibold).monospacedDigit())
                                .foregroundColor(.primary)
                        }
                        Spacer()
                        Text("已释放 \(ByteFormatHelper.string(from: prog.freedBytes))")
                            .font(.caption.weight(.bold).monospacedDigit())
                            .foregroundColor(.green)
                    }
                    ProgressView(value: prog.fraction)
                        .tint(.red)
                }
            } else {
                HStack(spacing: 10) {
                    VStack(alignment: .leading, spacing: 2) {
                        if let expText = exportStatusText {
                            HStack(spacing: 6) {
                                ProgressView().scaleEffect(0.75)
                                Text(expText)
                                    .font(.caption)
                                    .foregroundColor(.blue)
                            }
                        } else if selection.isBatchUpdating {
                            HStack(spacing: 6) {
                                ProgressView().scaleEffect(0.75)
                                Text("正在批量更新勾选...")
                                    .font(.caption)
                                    .foregroundColor(.accentColor)
                            }
                        } else {
                            Text(selection.selectedCount == 0 ? "请选择需要清理的缓存" : "已选 \(selection.selectedCount) 项")
                                .font(.caption)
                                .foregroundColor(.secondary)
                        }
                        Text(ByteFormatHelper.string(from: selection.selectedBytes))
                            .font(.headline.weight(.bold))
                            .foregroundColor(selection.selectedCount == 0 ? .secondary : .orange)
                    }

                    Spacer()

                    if selection.selectedCount > 0 && !selection.isBatchUpdating && !isCleaning {
                        if onBatchSaveToAlbum != nil || onBatchExportZip != nil {
                            Menu {
                                if let saveAction = onBatchSaveToAlbum {
                                    Button(action: saveAction) {
                                        Label("批量存到系统相册（图/视频）", systemImage: "square.and.arrow.down.on.square")
                                    }
                                }
                                if let zipAction = onBatchExportZip {
                                    Button(action: zipAction) {
                                        Label("打包成 ZIP 导出备份", systemImage: "archivebox.fill")
                                    }
                                }
                                Divider()
                                Button("清空勾选", role: .destructive) {
                                    selection.clearAll()
                                }
                            } label: {
                                HStack(spacing: 3) {
                                    Image(systemName: "square.and.arrow.up")
                                    Text("备份")
                                }
                                .font(.caption.weight(.semibold))
                                .padding(.horizontal, 10)
                                .padding(.vertical, 9)
                                .background(Color.blue.opacity(0.15))
                                .foregroundColor(.blue)
                                .cornerRadius(10)
                            }
                        } else {
                            Button("清空") {
                                selection.clearAll()
                            }
                            .font(.caption.weight(.medium))
                            .foregroundColor(.secondary)
                        }
                    }

                    Button(action: {
                        guard selection.selectedCount > 0 && !isCleaning && !selection.isBatchUpdating else { return }
                        showCleanConfirm = true
                    }) {
                        HStack(spacing: 6) {
                            if isCleaning {
                                ProgressView().tint(.white).scaleEffect(0.8)
                            } else {
                                Image(systemName: "trash.fill")
                            }
                            Text(isCleaning ? "处理中..." : "立即清理")
                                .fontWeight(.semibold)
                        }
                        .padding(.horizontal, 16)
                        .padding(.vertical, 11)
                        .background(selection.selectedCount == 0 || isCleaning || selection.isBatchUpdating ? Color.gray : Color.red)
                        .foregroundColor(.white)
                        .cornerRadius(12)
                    }
                    .disabled(selection.selectedCount == 0 || isCleaning || selection.isBatchUpdating)
                }
            }
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 12)
        .background(.ultraThinMaterial)
        .overlay(Divider(), alignment: .top)
        .alert("确认清理选中的 \(selection.selectedCount) 个文件？", isPresented: $showCleanConfirm) {
            Button("确认删除 (\(ByteFormatHelper.string(from: selection.selectedBytes)))", role: .destructive) {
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
    let app: AppContainerInfo
    let result: AppDeepScanResult
    @ObservedObject var controller: AppDetailController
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

            // QQ / TIM / 微信专属：多账号空间分布与历史死号专清区
            let accounts = MultiAccountAnalyzer.analyzeAccounts(for: result)
            if !accounts.isEmpty {
                Section(header: Text("多账号空间分布（\(accounts.count) 个账号 · 勾选可一键清理旧号缓存与媒体）")) {
                    ForEach(accounts) { account in
                        HStack(spacing: 12) {
                            Button(action: { toggleAccountSelection(account) }) {
                                Image(systemName: accountCheckIcon(account))
                                    .font(.title3)
                                    .foregroundColor(account.cleanableItems.isEmpty ? .gray : .accentColor)
                            }
                            .buttonStyle(.plain)
                            .disabled(account.cleanableItems.isEmpty)

                            Image(systemName: account.isLikelyInactive ? "person.crop.circle.badge.clock" : "person.crop.circle.fill")
                                .font(.title3)
                                .foregroundColor(account.isLikelyInactive ? .orange : .blue)
                                .frame(width: 28)

                            VStack(alignment: .leading, spacing: 3) {
                                HStack(spacing: 6) {
                                    Text(account.displayTitle)
                                        .font(.subheadline.weight(.semibold))
                                        .lineLimit(1)
                                    if account.isLikelyInactive {
                                        Text("闲置旧号")
                                            .font(.system(size: 9.5, weight: .bold))
                                            .padding(.horizontal, 5)
                                            .padding(.vertical, 1.5)
                                            .background(Color.orange.opacity(0.16))
                                            .foregroundColor(.orange)
                                            .cornerRadius(4)
                                    }
                                }
                                Text(account.subtitle)
                                    .font(.caption2)
                                    .foregroundColor(.secondary)
                                    .lineLimit(2)
                            }

                            Spacer(minLength: 4)

                            VStack(alignment: .trailing, spacing: 2) {
                                Text(ByteFormatHelper.string(from: account.cleanableSize))
                                    .font(.subheadline.weight(.bold))
                                    .foregroundColor(.orange)
                                Text("总 \(ByteFormatHelper.string(from: account.totalSize))")
                                    .font(.caption2)
                                    .foregroundColor(.secondary)
                            }
                        }
                        .padding(.vertical, 4)
                    }
                }
            }

            Section(header: Text("按内容分类（点击分类可查看每个文件、直接勾选并清理）")) {
                ForEach(result.categorizedGroups) { group in
                    NavigationLink(destination: CategoryDetailFileListView(
                        app: app,
                        category: group.category,
                        controller: controller,
                        selection: selection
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

    /// O(1) 分类选中状态图标（直接读取 countByCategory，绝不在渲染时遍历数万文件）
    private func categoryCheckIcon(_ group: CategoryGroup) -> String {
        if group.category == .protectedData { return "lock.shield.fill" }
        guard !group.items.isEmpty else { return "lock.fill" }
        let selectedCount = selection.selectedCount(in: group.category)
        if selectedCount == 0 { return "circle" }
        if selectedCount >= group.items.count { return "checkmark.circle.fill" }
        return "minus.circle.fill"
    }

    private func toggleCategorySelection(_ group: CategoryGroup) {
        UIImpactFeedbackGenerator(style: .light).impactOccurred()
        let selectedCount = selection.selectedCount(in: group.category)
        if selectedCount > 0 && selectedCount >= group.items.count {
            selection.deselectMany(group.items)
        } else {
            selection.selectMany(group.items)
        }
    }

    private func accountCheckIcon(_ account: AppAccountBucket) -> String {
        guard !account.cleanableItems.isEmpty else { return "lock.fill" }
        if selection.selectedCount == 0 { return "circle" }
        // 轻量抽检首尾与中点，避免在主线程遍历数万项
        let first = selection.contains(account.cleanableItems.first!.path)
        let last = selection.contains(account.cleanableItems.last!.path)
        let mid = selection.contains(account.cleanableItems[account.cleanableItems.count / 2].path)
        if first && last && mid && selection.selectedCount >= account.cleanableItems.count {
            return "checkmark.circle.fill"
        }
        if first || last || mid { return "minus.circle.fill" }
        return "circle"
    }

    private func toggleAccountSelection(_ account: AppAccountBucket) {
        UIImpactFeedbackGenerator(style: .light).impactOccurred()
        let isLikelyAll = selection.selectedCount >= account.cleanableItems.count &&
            account.cleanableItems.first.map { selection.contains($0.path) } == true &&
            account.cleanableItems.last.map { selection.contains($0.path) } == true
        if isLikelyAll {
            selection.deselectMany(account.cleanableItems)
        } else {
            selection.selectMany(account.cleanableItems)
        }
    }
}

/// 单个业务分类的展开文件清单页（响应式读取最新数据 + 自带底部清理栏 + 预览删除瞬间刷新）
private struct CategoryDetailFileListView: View {
    let app: AppContainerInfo
    let category: CacheCategory
    @ObservedObject var controller: AppDetailController
    @ObservedObject var selection: CacheSelectionStore

    @EnvironmentObject private var viewModel: CleanerViewModel

    @State private var searchText: String = ""
    @State private var displayLimit: Int = 200
    @State private var useGridLayout: Bool
    @State private var cachedItems: [CacheFileItem] = []
    @State private var cachedTotalBytes: Int64 = 0
    @State private var localPreviewContext: MediaPreviewContext?
    @State private var localCleanAlertMessage: String?

    private let gridColumns = [
        GridItem(.flexible(), spacing: 3),
        GridItem(.flexible(), spacing: 3),
        GridItem(.flexible(), spacing: 3)
    ]

    init(app: AppContainerInfo, category: CacheCategory, controller: AppDetailController, selection: CacheSelectionStore) {
        self.app = app
        self.category = category
        self.controller = controller
        self.selection = selection
        let isVisualCat = (category == .chatVideos || category == .chatImages || category == .stickersAndAvatars || category == .socialFeeds)
        self._useGridLayout = State(initialValue: isVisualCat)
    }

    private var hasVisualMedia: Bool {
        cachedItems.contains { $0.mediaKind.isVisualMedia }
    }

    var body: some View {
        ZStack(alignment: .bottom) {
            Group {
                if cachedItems.isEmpty {
                    VStack(spacing: 12) {
                        Spacer()
                        Image(systemName: "checkmark.circle.fill")
                            .font(.system(size: 44))
                            .foregroundColor(.green)
                        Text("该分类已清空或无匹配文件")
                            .font(.subheadline)
                            .foregroundColor(.secondary)
                        Spacer()
                    }
                    .frame(maxWidth: .infinity)
                    .background(Color(.systemGroupedBackground).ignoresSafeArea())
                } else if useGridLayout && hasVisualMedia {
                    ScrollView {
                        HStack {
                            Text("共 \(cachedItems.count) 项 · \(ByteFormatHelper.string(from: cachedTotalBytes)) · 点图预览 / 点圆点勾选")
                                .font(.caption)
                                .foregroundColor(.secondary)
                            Spacer()
                        }
                        .padding(.horizontal, 12)
                        .padding(.vertical, 8)

                        LazyVGrid(columns: gridColumns, spacing: 3) {
                            let visibleSlice = Array(cachedItems.prefix(displayLimit))
                            ForEach(Array(visibleSlice.enumerated()), id: \.element.id) { idx, item in
                                MediaThumbnailCell(
                                    item: item,
                                    isSelected: selection.contains(item.path),
                                    isSelectionMode: false,
                                    onTapCell: { localPreviewContext = MediaPreviewContext(items: visibleSlice, initialIndex: idx) },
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
                        if category == .protectedData {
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

                        Section(header: Text("共 \(cachedItems.count) 个文件 · \(ByteFormatHelper.string(from: cachedTotalBytes))")) {
                            let visibleSlice = Array(cachedItems.prefix(displayLimit))
                            ForEach(Array(visibleSlice.enumerated()), id: \.element.id) { idx, item in
                                FileItemRowView(
                                    item: item,
                                    isSelected: selection.contains(item.path),
                                    onToggleSelect: {
                                        UIImpactFeedbackGenerator(style: .light).impactOccurred()
                                        selection.toggle(item)
                                    },
                                    onTapPreview: { localPreviewContext = MediaPreviewContext(items: visibleSlice, initialIndex: idx) }
                                )
                            }

                            if cachedItems.count > displayLimit {
                                Button("加载更多（剩余 \(cachedItems.count - displayLimit) 项）") {
                                    displayLimit += 200
                                }
                                .font(.subheadline.weight(.medium))
                            }
                        }

                        Section {
                            Color.clear.frame(height: 68)
                                .listRowBackground(Color.clear)
                        }
                    }
                    .listStyle(.insetGrouped)
                }
            }

            // 在视频/图片选择子页底部直接内置「立即清理」栏（含实时进度条）
            if category != .protectedData {
                FloatingCleanBar(
                    selection: selection,
                    isCleaning: controller.isCleaning,
                    cleanProgress: controller.cleanProgress,
                    onConfirmClean: {
                        controller.cleanCurrentSelection(app: app, viewModel: viewModel) { msg in
                            localCleanAlertMessage = msg
                        }
                    }
                )
            }
        }
        .navigationTitle(category.rawValue)
        .searchable(text: $searchText, prompt: "按文件名、目录或类型搜索")
        .onAppear {
            rebuildFilteredItems(query: searchText)
        }
        .onChange(of: searchText) { newQuery in
            rebuildFilteredItems(query: newQuery)
        }
        .onChange(of: controller.dataRevision) { _ in
            // 预览页单删或批量清理后，立即同步移除已删条目！
            rebuildFilteredItems(query: searchText)
        }
        .sheet(item: $localPreviewContext) { ctx in
            MediaPreviewSheet(
                items: ctx.items,
                initialIndex: ctx.initialIndex,
                selection: selection
            ) { deletedItem in
                controller.executeClean(items: [deletedItem], app: app, viewModel: viewModel) { msg in
                    localCleanAlertMessage = msg
                }
            }
        }
        .alert("清理完成", isPresented: Binding(
            get: { localCleanAlertMessage != nil },
            set: { if !$0 { localCleanAlertMessage = nil } }
        )) {
            Button("好的", role: .cancel) {}
        } message: {
            Text(localCleanAlertMessage ?? "")
        }
        .toolbar {
            ToolbarItem(placement: .navigationBarTrailing) {
                HStack(spacing: 12) {
                    if hasVisualMedia {
                        Button(action: { useGridLayout.toggle() }) {
                            Image(systemName: useGridLayout ? "list.bullet" : "square.grid.2x2")
                        }
                    }
                    if category != .protectedData && !cachedItems.isEmpty {
                        Button(isAllSelected ? "取消全选" : "全选本类") {
                            toggleAll()
                        }
                    }
                }
            }
        }
    }

    private func rebuildFilteredItems(query: String) {
        let source = controller.currentGroup(for: category)?.items ?? []
        let q = query.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        if q.isEmpty {
            cachedItems = source
        } else {
            cachedItems = source.filter {
                $0.fileName.lowercased().contains(q) ||
                $0.relativePath.lowercased().contains(q) ||
                $0.hintLabel.lowercased().contains(q)
            }
        }
        cachedTotalBytes = cachedItems.reduce(0) { $0 + $1.size }
    }

    /// O(1) 极速全选状态判定（彻底根治十万文件下全选卡死！）
    private var isAllSelected: Bool {
        guard !cachedItems.isEmpty, selection.selectedCount > 0 else { return false }
        if searchText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            return selection.selectedCount(in: category) >= cachedItems.count
        }
        guard selection.selectedCount >= cachedItems.count else { return false }
        return cachedItems.first.map { selection.contains($0.path) } == true &&
            cachedItems.last.map { selection.contains($0.path) } == true
    }

    private func toggleAll() {
        UIImpactFeedbackGenerator(style: .medium).impactOccurred()
        if isAllSelected {
            selection.deselectMany(cachedItems)
        } else {
            selection.selectMany(cachedItems)
        }
    }
}
