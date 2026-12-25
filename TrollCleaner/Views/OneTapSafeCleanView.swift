//
//  OneTapSafeCleanView.swift
//  TrollCleaner
//
//  首页「一键全机安全瘦身」专属页：
//  自动扫描全机所有 App 的纯安全可再生缓存（Library/Caches、tmp、WebKit、开屏广告、
//  小程序离线包、运行日志与系统崩溃日志），绝不触碰任何聊天记录、聊天图片/视频与白名单文件。
//

import SwiftUI
import UIKit

struct OneTapSafeCleanView: View {
    @EnvironmentObject private var viewModel: CleanerViewModel

    @State private var scanResult: OneTapScanResult?
    @State private var isScanning: Bool = false
    @State private var statusText: String = "正在扫描全机安全可再生缓存..."
    @State private var progress: Double = 0
    @State private var scanTask: Task<Void, Never>?

    @State private var selectedBundleIds: Set<String> = []
    @State private var showConfirmAlert: Bool = false
    @State private var isCleaning: Bool = false
    @State private var cleanProgress: CleanProgress?
    @State private var cleanReportMessage: String?

    private var selectedBundles: [AppSafeJunkBundle] {
        guard let res = scanResult else { return [] }
        return res.bundles.filter { selectedBundleIds.contains($0.id) }
    }

    private var selectedTotalBytes: Int64 {
        selectedBundles.reduce(0) { $0 + $1.totalSize }
    }

    private var selectedTotalFiles: Int {
        selectedBundles.reduce(0) { $0 + $1.items.count }
    }

    var body: some View {
        ZStack(alignment: .bottom) {
            if isScanning {
                VStack(spacing: 16) {
                    Spacer()
                    ProgressView(value: progress)
                        .tint(.green)
                        .padding(.horizontal, 40)
                    Text("全机安全缓存体检中...")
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
            } else if let res = scanResult {
                if res.bundles.isEmpty {
                    VStack(spacing: 14) {
                        Spacer()
                        Image(systemName: "checkmark.seal.fill")
                            .font(.system(size: 52))
                            .foregroundColor(.green)
                        Text("全机安全缓存已非常干净！")
                            .font(.headline)
                        Text("暂无可一键瘦身的残留缓存或广告垃圾")
                            .font(.caption)
                            .foregroundColor(.secondary)
                        Spacer()
                    }
                    .frame(maxWidth: .infinity)
                    .background(Color(.systemGroupedBackground).ignoresSafeArea())
                } else {
                    List {
                        Section {
                            HStack(spacing: 12) {
                                Image(systemName: "checkmark.shield.fill")
                                    .font(.title2)
                                    .foregroundColor(.green)
                                VStack(alignment: .leading, spacing: 3) {
                                    Text("100% 跳过聊天记录、照片视频与白名单")
                                        .font(.subheadline.weight(.semibold))
                                    Text("仅清理 Caches / tmp / WebKit / 小程序离线包 / 开屏广告 / 崩溃日志")
                                        .font(.caption2)
                                        .foregroundColor(.secondary)
                                }
                            }
                            .padding(.vertical, 4)
                        }

                        Section(header: Text("共发现 \(res.bundles.count) 项 · 总计 \(ByteFormatHelper.string(from: res.totalSafeBytes))")) {
                            ForEach(res.bundles) { bundle in
                                let isSel = selectedBundleIds.contains(bundle.id)
                                Button(action: {
                                    UIImpactFeedbackGenerator(style: .light).impactOccurred()
                                    if isSel {
                                        selectedBundleIds.remove(bundle.id)
                                    } else {
                                        selectedBundleIds.insert(bundle.id)
                                    }
                                }) {
                                    HStack(spacing: 12) {
                                        Image(systemName: isSel ? "checkmark.circle.fill" : "circle")
                                            .font(.title3)
                                            .foregroundColor(isSel ? .green : .secondary)

                                        if let appInfo = bundle.appInfo {
                                            AppIconView(app: appInfo, size: 38)
                                        } else {
                                            ZStack {
                                                RoundedRectangle(cornerRadius: 9, style: .continuous)
                                                    .fill(Color.orange.opacity(0.16))
                                                    .frame(width: 38, height: 38)
                                                Image(systemName: "doc.plaintext.fill")
                                                    .foregroundColor(.orange)
                                            }
                                        }

                                        VStack(alignment: .leading, spacing: 2) {
                                            Text(bundle.appName)
                                                .font(.subheadline.weight(.semibold))
                                                .foregroundColor(.primary)
                                                .lineLimit(1)
                                            Text("\(bundle.items.count) 个安全缓存文件")
                                                .font(.caption2)
                                                .foregroundColor(.secondary)
                                        }

                                        Spacer(minLength: 4)

                                        Text(ByteFormatHelper.string(from: bundle.totalSize))
                                            .font(.subheadline.weight(.bold))
                                            .foregroundColor(bundle.totalSize > 50 * 1024 * 1024 ? .orange : .primary)
                                    }
                                    .padding(.vertical, 2)
                                }
                                .buttonStyle(.plain)
                            }
                        }

                        Section {
                            Color.clear.frame(height: 70)
                                .listRowBackground(Color.clear)
                        }
                    }
                    .listStyle(.insetGrouped)

                    bottomBar
                }
            } else {
                Spacer()
            }
        }
        .navigationTitle("一键全机安全瘦身")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .navigationBarTrailing) {
                if let res = scanResult, !res.bundles.isEmpty {
                    Button(selectedBundleIds.count == res.bundles.count ? "取消全选" : "全选") {
                        if selectedBundleIds.count == res.bundles.count {
                            selectedBundleIds.removeAll()
                        } else {
                            selectedBundleIds = Set(res.bundles.map { $0.id })
                        }
                    }
                }
            }
        }
        .onAppear {
            if scanResult == nil && !isScanning {
                startScan()
            }
        }
        .onDisappear {
            scanTask?.cancel()
        }
        .alert("确认一键瘦身？", isPresented: $showConfirmAlert) {
            Button("立即清理并释放 \(ByteFormatHelper.string(from: selectedTotalBytes))", role: .destructive) {
                executeOneTapClean()
            }
            Button("取消", role: .cancel) {}
        } message: {
            Text("将安全清理选中的 \(selectedBundles.count) 个应用共 \(selectedTotalFiles) 个缓存/日志/广告文件，不会影响聊天记录与登录状态。")
        }
        .alert("一键瘦身完成", isPresented: Binding(
            get: { cleanReportMessage != nil },
            set: { if !$0 { cleanReportMessage = nil } }
        )) {
            Button("太棒了", role: .cancel) {}
        } message: {
            Text(cleanReportMessage ?? "")
        }
    }

    private var bottomBar: some View {
        VStack(spacing: 8) {
            if let prog = cleanProgress, isCleaning {
                VStack(spacing: 6) {
                    HStack {
                        HStack(spacing: 6) {
                            ProgressView().scaleEffect(0.8)
                            Text("正在瘦身 \(prog.processedCount) / \(prog.totalCount) 项 (\(Int(prog.fraction * 100))%)")
                                .font(.caption.weight(.semibold).monospacedDigit())
                        }
                        Spacer()
                        Text("已释放 \(ByteFormatHelper.string(from: prog.freedBytes))")
                            .font(.caption.weight(.bold).monospacedDigit())
                            .foregroundColor(.green)
                    }
                    ProgressView(value: prog.fraction)
                        .tint(.green)
                }
            } else {
                HStack(spacing: 12) {
                    VStack(alignment: .leading, spacing: 2) {
                        Text("已选 \(selectedBundles.count) 项 · \(selectedTotalFiles) 个文件")
                            .font(.caption)
                            .foregroundColor(.secondary)
                        Text(ByteFormatHelper.string(from: selectedTotalBytes))
                            .font(.headline.weight(.bold))
                            .foregroundColor(.green)
                    }
                    Spacer()
                    Button(action: { showConfirmAlert = true }) {
                        HStack(spacing: 6) {
                            Image(systemName: "sparkles")
                            Text("一键安全瘦身")
                                .fontWeight(.semibold)
                        }
                        .padding(.horizontal, 18)
                        .padding(.vertical, 11)
                        .background(selectedBundles.isEmpty || isCleaning ? Color.gray : Color.green)
                        .foregroundColor(.white)
                        .cornerRadius(12)
                    }
                    .disabled(selectedBundles.isEmpty || isCleaning)
                }
            }
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 12)
        .background(.ultraThinMaterial)
        .overlay(Divider(), alignment: .top)
    }

    private func startScan() {
        scanTask?.cancel()
        isScanning = true
        progress = 0.05
        let apps = viewModel.apps
        scanTask = Task {
            let res = await OneTapSafeCleanService.shared.scanAllSafeJunk(apps: apps) { text, p in
                Task { @MainActor in
                    self.statusText = text
                    self.progress = p
                }
            }
            if !Task.isCancelled {
                self.scanResult = res
                self.selectedBundleIds = Set(res.bundles.map { $0.id })
                self.isScanning = false
            }
        }
    }

    private func executeOneTapClean() {
        let targets = selectedBundles.flatMap { $0.items }
        guard !targets.isEmpty else { return }
        isCleaning = true
        cleanProgress = CleanProgress(processedCount: 0, totalCount: targets.count, deletedCount: 0, freedBytes: 0)
        IdleTimerGuard.shared.beginKeepAwake()

        Task {
            let report = await CleanerService.shared.deleteFiles(targets) { prog in
                Task { @MainActor in
                    self.cleanProgress = prog
                }
            }
            await MainActor.run {
                IdleTimerGuard.shared.endKeepAwake()
                self.isCleaning = false
                self.cleanProgress = nil
                viewModel.totalFreedInSession += report.freedBytes
                viewModel.removePathsAcrossAllDeepCaches(report.deletedPaths)
                viewModel.refreshEnvironment()
                StorageLedgerStore.shared.recordClean(
                    moduleTitle: "一键全机安全瘦身",
                    deletedCount: report.deletedCount,
                    freedBytes: report.freedBytes
                )

                if let old = scanResult {
                    let remBundles = old.bundles.compactMap { b -> AppSafeJunkBundle? in
                        let rem = b.items.filter { !report.deletedPaths.contains($0.path) }
                        guard !rem.isEmpty else { return nil }
                        return AppSafeJunkBundle(
                            id: b.id,
                            appName: b.appName,
                            bundleId: b.bundleId,
                            appInfo: b.appInfo,
                            items: rem,
                            totalSize: rem.reduce(0) { $0 + $1.size }
                        )
                    }
                    let grandBytes = remBundles.reduce(Int64(0)) { $0 + $1.totalSize }
                    let grandCount = remBundles.reduce(0) { $0 + $1.items.count }
                    self.scanResult = OneTapScanResult(bundles: remBundles, totalSafeBytes: grandBytes, totalFileCount: grandCount)
                    self.selectedBundleIds = Set(remBundles.map { $0.id })
                }

                cleanReportMessage = "本次一键安全瘦身共清理 \(report.deletedCount) 个缓存文件，释放 \(ByteFormatHelper.string(from: report.freedBytes)) 空间！"
            }
        }
    }
}
