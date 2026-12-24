//
//  OrphanResidueView.swift
//  TrollCleaner
//
//  「幽灵孤儿残留」扫荡页（TrollStore 无沙盒独享）：
//  揪出已卸载 App 遗留在 Shared/AppGroup、PluginKitPlugin 与 Data/Application 中的无主容器残骸。
//

import SwiftUI
import UIKit

struct OrphanResidueView: View {
    @EnvironmentObject private var viewModel: CleanerViewModel

    @State private var orphans: [OrphanContainerEntry] = []
    @State private var isScanning: Bool = false
    @State private var selectedIds: Set<String> = []
    @State private var showConfirm: Bool = false
    @State private var isCleaning: Bool = false
    @State private var alertMessage: String?

    private static let dateFmt: DateFormatter = {
        let f = DateFormatter()
        f.dateFormat = "yyyy-MM-dd"
        return f
    }()

    private var selectedEntries: [OrphanContainerEntry] {
        orphans.filter { selectedIds.contains($0.id) }
    }

    private var selectedBytes: Int64 {
        selectedEntries.reduce(0) { $0 + $1.totalSize }
    }

    var body: some View {
        ZStack(alignment: .bottom) {
            if isScanning {
                VStack(spacing: 14) {
                    Spacer()
                    ProgressView().scaleEffect(1.2)
                    Text("正在对照系统应用注册表筛查无主孤儿容器...")
                        .font(.subheadline)
                        .foregroundColor(.secondary)
                    Spacer()
                }
                .frame(maxWidth: .infinity)
                .background(Color(.systemGroupedBackground).ignoresSafeArea())
            } else if orphans.isEmpty {
                VStack(spacing: 14) {
                    Spacer()
                    Image(systemName: "checkmark.shield.fill")
                        .font(.system(size: 48))
                        .foregroundColor(.green)
                    Text("未发现已卸载软件的幽灵残骸容器")
                        .font(.headline)
                    Text("已自动跳过所有苹果系统组件与当前已安装应用的容器")
                        .font(.caption)
                        .foregroundColor(.secondary)
                    Spacer()
                }
                .frame(maxWidth: .infinity)
                .background(Color(.systemGroupedBackground).ignoresSafeArea())
            } else {
                List {
                    Section {
                        HStack(spacing: 10) {
                            Image(systemName: "exclamationmark.shield.fill")
                                .foregroundColor(.purple)
                            Text("以下容器对应的应用当前已不在设备安装列表中（已硬编码排除所有 com.apple.* 与系统组），可按需确认清理。")
                                .font(.caption)
                                .foregroundColor(.secondary)
                        }
                    }

                    let totalAll = orphans.reduce(Int64(0)) { $0 + $1.totalSize }
                    Section(header: Text("共 \(orphans.count) 个无主残骸容器 · 总计 \(ByteFormatHelper.string(from: totalAll))")) {
                        ForEach(orphans) { entry in
                            let isSel = selectedIds.contains(entry.id)
                            Button(action: {
                                UIImpactFeedbackGenerator(style: .light).impactOccurred()
                                if isSel { selectedIds.remove(entry.id) } else { selectedIds.insert(entry.id) }
                            }) {
                                HStack(spacing: 12) {
                                    Image(systemName: isSel ? "checkmark.circle.fill" : "circle")
                                        .font(.title3)
                                        .foregroundColor(isSel ? .purple : .secondary)

                                    VStack(alignment: .leading, spacing: 3) {
                                        Text(entry.metadataIdentifier)
                                            .font(.subheadline.weight(.semibold))
                                            .foregroundColor(.primary)
                                            .lineLimit(1)
                                        HStack(spacing: 6) {
                                            Text(entry.kind.rawValue)
                                                .font(.system(size: 10, weight: .semibold))
                                                .padding(.horizontal, 5)
                                                .padding(.vertical, 1.5)
                                                .background(Color.purple.opacity(0.14))
                                                .foregroundColor(.purple)
                                                .cornerRadius(4)
                                            Text("\(entry.fileCount) 文件 · 更新于 \(Self.dateFmt.string(from: entry.lastModified))")
                                                .font(.caption2)
                                                .foregroundColor(.secondary)
                                        }
                                    }

                                    Spacer(minLength: 4)

                                    Text(ByteFormatHelper.string(from: entry.totalSize))
                                        .font(.subheadline.weight(.bold))
                                        .foregroundColor(.orange)
                                }
                                .padding(.vertical, 3)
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
        }
        .navigationTitle("幽灵孤儿残留扫荡")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .navigationBarTrailing) {
                Button(action: runScan) {
                    Image(systemName: "arrow.clockwise")
                }
                .disabled(isScanning || isCleaning)
            }
        }
        .onAppear {
            if orphans.isEmpty && !isScanning {
                runScan()
            }
        }
        .alert("确认清理选中的 \(selectedEntries.count) 个残骸容器？", isPresented: $showConfirm) {
            Button("永久清理 (\(ByteFormatHelper.string(from: selectedBytes)))", role: .destructive) {
                performClean()
            }
            Button("取消", role: .cancel) {}
        } message: {
            Text("这些容器属于已卸载应用的遗留数据，删除后将无法恢复。")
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

    private var bottomBar: some View {
        HStack(spacing: 12) {
            VStack(alignment: .leading, spacing: 2) {
                Text(selectedEntries.isEmpty ? "请核对后勾选残骸容器" : "已选 \(selectedEntries.count) 个容器")
                    .font(.caption)
                    .foregroundColor(.secondary)
                Text(ByteFormatHelper.string(from: selectedBytes))
                    .font(.headline.weight(.bold))
                    .foregroundColor(selectedEntries.isEmpty ? .secondary : .orange)
            }
            Spacer()
            Button(action: { showConfirm = true }) {
                HStack(spacing: 6) {
                    if isCleaning { ProgressView().tint(.white).scaleEffect(0.8) }
                    else { Image(systemName: "trash.fill") }
                    Text(isCleaning ? "清理中..." : "清理残骸")
                        .fontWeight(.semibold)
                }
                .padding(.horizontal, 18)
                .padding(.vertical, 11)
                .background(selectedEntries.isEmpty || isCleaning ? Color.gray : Color.red)
                .foregroundColor(.white)
                .cornerRadius(12)
            }
            .disabled(selectedEntries.isEmpty || isCleaning)
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 12)
        .background(.ultraThinMaterial)
        .overlay(Divider(), alignment: .top)
    }

    private func runScan() {
        isScanning = true
        selectedIds.removeAll()
        Task {
            let found = await OrphanResidueService.shared.scanOrphanContainers()
            await MainActor.run {
                self.orphans = found
                self.isScanning = false
            }
        }
    }

    private func performClean() {
        let targets = selectedEntries
        guard !targets.isEmpty else { return }
        isCleaning = true
        Task {
            let res = await OrphanResidueService.shared.cleanOrphanContainers(targets)
            await MainActor.run {
                self.isCleaning = false
                let targetSet = Set(targets.map { $0.id })
                self.orphans.removeAll { targetSet.contains($0.id) }
                self.selectedIds.removeAll()

                viewModel.totalFreedInSession += res.freedBytes
                viewModel.refreshEnvironment()
                StorageLedgerStore.shared.recordClean(
                    moduleTitle: "幽灵孤儿残留扫荡",
                    deletedCount: res.deletedCount,
                    freedBytes: res.freedBytes
                )

                var msg = "成功清理 \(res.deletedCount) 个已卸载应用孤儿残骸，释放 \(ByteFormatHelper.string(from: res.freedBytes))。"
                if res.failedCount > 0 {
                    msg += "\n另有 \(res.failedCount) 个受系统权限限制未能删除。"
                }
                alertMessage = msg
            }
        }
    }
}
