//
//  BigFileAndSystemRadarView.swift
//  TrollCleaner
//
//  全机大文件雷达 + 巨魔系统级垃圾专清页（v1.2.0）：
//  - 一键透视全机所有 App 中 >= 20MB 的空间黑洞（视频带缩略图与时长，支持直接点击播放）
//  - 巨魔系统专清：OTA 固件升级缓存、系统崩溃日志、全机残留 .ipa/.tipa 安装包
//

import SwiftUI
import UIKit

enum BigFileFilterMode: String, CaseIterable, Identifiable {
    case all = "全部(≥20MB)"
    case over50MB = "≥50MB"
    case over100MB = "≥100MB"
    case videosOnly = "仅视频"
    case archivesOnly = "安装包/压缩包"

    var id: String { rawValue }
}

struct BigFileAndSystemRadarView: View {
    @EnvironmentObject private var viewModel: CleanerViewModel

    @State private var result: RadarScanResult?
    @State private var isScanning: Bool = false
    @State private var statusText: String = "准备启动全机大文件雷达..."
    @State private var progress: Double = 0
    @State private var scanTask: Task<Void, Never>?

    @State private var filterMode: BigFileFilterMode = .all
    @State private var cachedFilteredBigFiles: [BigFileRadarItem] = []
    @State private var selection = CacheSelectionStore()

    @State private var previewItem: CacheFileItem?
    @State private var isCleaning: Bool = false
    @State private var cleanProgress: CleanProgress?
    @State private var alertMessage: String?

    var body: some View {
        ZStack(alignment: .bottom) {
            if isScanning {
                VStack(spacing: 16) {
                    Spacer()
                    ProgressView(value: progress)
                        .tint(.orange)
                        .padding(.horizontal, 40)
                    Text("全机大文件雷达扫描中...")
                        .font(.headline)
                    Text(statusText)
                        .font(.caption)
                        .foregroundColor(.secondary)
                        .lineLimit(1)
                        .padding(.horizontal, 20)
                    Spacer()
                }
                .frame(maxWidth: .infinity)
                .background(Color(.systemGroupedBackground).ignoresSafeArea())
            } else if let res = result {
                List {
                    // 1. 巨魔专属系统垃圾清理区
                    Section(header: Text("巨魔专属系统级清理（安全释放隐藏空间）")) {
                        ForEach(res.systemJunkGroups) { group in
                            SystemJunkGroupRow(
                                group: group,
                                selection: selection,
                                onPreview: { item in previewItem = item }
                            )
                        }
                    }

                    // 2. 全机大文件雷达区
                    Section(header: bigFilesHeader) {
                        if cachedFilteredBigFiles.isEmpty {
                            Text("当前筛选条件下未发现大文件")
                                .font(.subheadline)
                                .foregroundColor(.secondary)
                                .padding(.vertical, 12)
                        } else {
                            ForEach(cachedFilteredBigFiles) { entry in
                                RadarFileRowWrapper(
                                    entry: entry,
                                    selection: selection,
                                    onPreview: { previewItem = entry.file }
                                )
                            }
                        }
                    }

                    Section {
                        Color.clear.frame(height: 70)
                            .listRowBackground(Color.clear)
                    }
                }
                .listStyle(.insetGrouped)

                RadarFloatingCleanBar(
                    selection: selection,
                    isCleaning: isCleaning,
                    cleanProgress: cleanProgress,
                    onConfirmClean: { performClean(res: res) }
                )
            } else {
                Spacer()
            }
        }
        .navigationTitle("大文件雷达与系统专清")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .navigationBarTrailing) {
                Button(action: startRadarScan) {
                    Image(systemName: "arrow.clockwise")
                }
                .disabled(isScanning || isCleaning)
            }
        }
        .onAppear {
            if result == nil && !isScanning {
                startRadarScan()
            }
        }
        .onDisappear {
            scanTask?.cancel()
        }
        .onChange(of: filterMode) { _ in
            rebuildFilteredBigFiles()
        }
        .sheet(item: $previewItem) { item in
            MediaPreviewSheet(item: item) { deletedItem in
                deleteItems([deletedItem])
            }
        }
        .alert("清理结果", isPresented: Binding(
            get: { alertMessage != nil },
            set: { if !$0 { alertMessage = nil } }
        )) {
            Button("好的", role: .cancel) {}
        } message: {
            Text(alertMessage ?? "")
        }
    }

    private var bigFilesHeader: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                let total = cachedFilteredBigFiles.reduce(Int64(0)) { $0 + $1.size }
                Text("全机大文件 (\(cachedFilteredBigFiles.count) 个 · \(ByteFormatHelper.string(from: total)))")
                Spacer()
            }

            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 6) {
                    ForEach(BigFileFilterMode.allCases) { mode in
                        Button(action: { filterMode = mode }) {
                            Text(mode.rawValue)
                                .font(.caption2.weight(.semibold))
                                .padding(.horizontal, 10)
                                .padding(.vertical, 5)
                                .background(filterMode == mode ? Color.orange : Color(.secondarySystemGroupedBackground))
                                .foregroundColor(filterMode == mode ? .white : .primary)
                                .cornerRadius(12)
                        }
                        .buttonStyle(.plain)
                    }
                }
            }
        }
        .textCase(nil)
        .padding(.vertical, 4)
    }

    private func startRadarScan() {
        scanTask?.cancel()
        isScanning = true
        selection.clearAll()
        progress = 0.05
        statusText = "准备遍历所有应用容器..."

        let currentApps = viewModel.apps
        scanTask = Task {
            let appsToScan: [AppContainerInfo]
            if currentApps.isEmpty {
                appsToScan = await Task.detached(priority: .userInitiated) {
                    AppDiscoveryService.shared.discoverApps(includeSystemApps: false)
                }.value
            } else {
                appsToScan = currentApps
            }

            let scanRes = await SystemDeepCleanerService.shared.scanBigFilesAndSystemJunk(
                apps: appsToScan,
                minFileSizeBytes: CleanerSettingsStore.shared.bigFileRadarThresholdBytes
            ) { text, p in
                Task { @MainActor in
                    self.statusText = text
                    self.progress = p
                }
            }

            if !Task.isCancelled {
                self.result = scanRes
                self.isScanning = false
                self.rebuildFilteredBigFiles()
            }
        }
    }

    private func rebuildFilteredBigFiles() {
        guard let all = result?.bigFiles else {
            cachedFilteredBigFiles = []
            return
        }
        switch filterMode {
        case .all:
            cachedFilteredBigFiles = all
        case .over50MB:
            cachedFilteredBigFiles = all.filter { $0.size >= 50 * 1024 * 1024 }
        case .over100MB:
            cachedFilteredBigFiles = all.filter { $0.size >= 100 * 1024 * 1024 }
        case .videosOnly:
            cachedFilteredBigFiles = all.filter { $0.file.mediaKind == .video }
        case .archivesOnly:
            cachedFilteredBigFiles = all.filter {
                $0.file.mediaKind == .archive ||
                ["ipa", "tipa", "deb", "zip", "rar", "7z"].contains(($0.file.fileName as NSString).pathExtension.lowercased())
            }
        }
    }

    private func performClean(res: RadarScanResult) {
        var lookup: [String: CacheFileItem] = [:]
        for item in res.bigFiles { lookup[item.file.path] = item.file }
        for g in res.systemJunkGroups {
            for f in g.items { lookup[f.path] = f }
        }
        let targets = selection.resolvedItems(from: lookup)
        deleteItems(targets)
    }

    private func deleteItems(_ items: [CacheFileItem]) {
        guard !items.isEmpty else { return }
        isCleaning = true
        cleanProgress = CleanProgress(processedCount: 0, totalCount: items.count, deletedCount: 0, freedBytes: 0)
        IdleTimerGuard.shared.beginKeepAwake()
        Task {
            let report = await CleanerService.shared.deleteFiles(items) { prog in
                Task { @MainActor in
                    self.cleanProgress = prog
                }
            }
            await MainActor.run {
                IdleTimerGuard.shared.endKeepAwake()
                isCleaning = false
                cleanProgress = nil
                if let old = result {
                    let remBig = old.bigFiles.filter { !report.deletedPaths.contains($0.file.path) }
                    let remSys = old.systemJunkGroups.map { g in
                        SystemJunkGroup(
                            id: g.id,
                            title: g.title,
                            subtitle: g.subtitle,
                            systemIcon: g.systemIcon,
                            items: g.items.filter { !report.deletedPaths.contains($0.path) }
                        )
                    }
                    var remLookup: [String: CacheFileItem] = [:]
                    for b in remBig { remLookup[b.file.path] = b.file }
                    for g in remSys {
                        for f in g.items { remLookup[f.path] = f }
                    }
                    selection.removeDeletedPaths(report.deletedPaths, remainingLookup: remLookup)
                    self.result = RadarScanResult(bigFiles: remBig, systemJunkGroups: remSys, scannedAppCount: old.scannedAppCount)
                    self.rebuildFilteredBigFiles()
                } else {
                    selection.clearAll()
                }
                viewModel.totalFreedInSession += report.freedBytes
                viewModel.removePathsAcrossAllDeepCaches(report.deletedPaths)
                viewModel.refreshEnvironment()

                var msg = "成功清理 \(report.deletedCount) 个大文件/系统垃圾，释放 \(ByteFormatHelper.string(from: report.freedBytes))。"
                if report.failedCount > 0 {
                    msg += "\n另有 \(report.failedCount) 项因系统只读保护或占用未能删除。"
                }
                alertMessage = msg
            }
        }
    }
}

private struct SystemJunkGroupRow: View {
    let group: SystemJunkGroup
    @ObservedObject var selection: CacheSelectionStore
    let onPreview: (CacheFileItem) -> Void

    var body: some View {
        NavigationLink(destination: SystemJunkDetailList(group: group, selection: selection, onPreview: onPreview)) {
            HStack(spacing: 12) {
                Button(action: toggleGroup) {
                    Image(systemName: checkIcon)
                        .font(.title3)
                        .foregroundColor(group.items.isEmpty ? .gray : .accentColor)
                }
                .buttonStyle(.plain)
                .disabled(group.items.isEmpty)

                Image(systemName: group.systemIcon)
                    .font(.title3)
                    .foregroundColor(.orange)
                    .frame(width: 26)

                VStack(alignment: .leading, spacing: 2) {
                    Text(group.title)
                        .font(.subheadline.weight(.semibold))
                    Text(group.items.isEmpty ? "非常干净，未发现残留" : "\(group.items.count) 项 · \(group.subtitle)")
                        .font(.caption2)
                        .foregroundColor(.secondary)
                        .lineLimit(1)
                }

                Spacer(minLength: 4)

                Text(ByteFormatHelper.string(from: group.totalSize))
                    .font(.subheadline.weight(.bold))
                    .foregroundColor(group.totalSize > 0 ? .orange : .secondary)
            }
            .padding(.vertical, 3)
        }
    }

    private var checkIcon: String {
        guard !group.items.isEmpty else { return "checkmark.circle" }
        let count = group.items.filter { selection.contains($0.path) }.count
        if count == 0 { return "circle" }
        if count == group.items.count { return "checkmark.circle.fill" }
        return "minus.circle.fill"
    }

    private func toggleGroup() {
        UIImpactFeedbackGenerator(style: .light).impactOccurred()
        let allSel = !group.items.isEmpty && group.items.allSatisfy { selection.contains($0.path) }
        if allSel {
            selection.deselectMany(group.items)
        } else {
            selection.selectMany(group.items)
        }
    }
}

private struct SystemJunkDetailList: View {
    let group: SystemJunkGroup
    @ObservedObject var selection: CacheSelectionStore
    let onPreview: (CacheFileItem) -> Void

    var body: some View {
        List {
            if group.items.isEmpty {
                Text("暂无残留文件")
                    .foregroundColor(.secondary)
            } else {
                ForEach(group.items) { item in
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
            }
        }
        .listStyle(.insetGrouped)
        .navigationTitle(group.title)
    }
}

private struct RadarFileRowWrapper: View {
    let entry: BigFileRadarItem
    @ObservedObject var selection: CacheSelectionStore
    let onPreview: () -> Void

    var body: some View {
        FileItemRowView(
            item: entry.file,
            isSelected: selection.contains(entry.file.path),
            onToggleSelect: {
                UIImpactFeedbackGenerator(style: .light).impactOccurred()
                selection.toggle(entry.file)
            },
            onTapPreview: onPreview
        )
    }
}

private struct RadarFloatingCleanBar: View {
    @ObservedObject var selection: CacheSelectionStore
    let isCleaning: Bool
    var cleanProgress: CleanProgress? = nil
    let onConfirmClean: () -> Void

    @State private var showConfirm: Bool = false

    var body: some View {
        VStack(spacing: 8) {
            if let prog = cleanProgress, isCleaning {
                VStack(spacing: 6) {
                    HStack {
                        HStack(spacing: 6) {
                            ProgressView().scaleEffect(0.8)
                            Text("正在清理 \(prog.processedCount) / \(prog.totalCount) 项 (\(Int(prog.fraction * 100))%)")
                                .font(.caption.weight(.semibold).monospacedDigit())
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
                HStack(spacing: 12) {
                    VStack(alignment: .leading, spacing: 2) {
                        Text(selection.selectedCount == 0 ? "勾选大文件或系统垃圾清理" : "已选 \(selection.selectedCount) 项")
                            .font(.caption)
                            .foregroundColor(.secondary)
                        Text(ByteFormatHelper.string(from: selection.selectedBytes))
                            .font(.headline.weight(.bold))
                            .foregroundColor(selection.selectedCount == 0 ? .secondary : .orange)
                    }

                    Spacer()

                    if selection.selectedCount > 0 {
                        Button("清空") { selection.clearAll() }
                            .font(.caption)
                            .foregroundColor(.secondary)
                    }

                    Button(action: { showConfirm = true }) {
                        HStack(spacing: 6) {
                            Image(systemName: "trash.fill")
                            Text("立即释放")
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
            }
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 12)
        .background(.ultraThinMaterial)
        .overlay(Divider(), alignment: .top)
        .alert("确认删除选中的 \(selection.selectedCount) 项？", isPresented: $showConfirm) {
            Button("确认删除并释放 \(ByteFormatHelper.string(from: selection.selectedBytes))", role: .destructive) {
                onConfirmClean()
            }
            Button("取消", role: .cancel) {}
        } message: {
            Text("删除后将直接释放手机存储空间，无法恢复，请确认已核对勾选内容。")
        }
    }
}
