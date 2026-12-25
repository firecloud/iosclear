//
//  FavoriteFoldersView.swift
//  TrollCleaner
//
//  自定义「常用清理目录捷径」管理与一键直达清理页（v2.2.0）：
//  用户在任意 App 的「目录浏览」中点击星标收藏目录后，可在此一键查看实时占用并一键清空。
//

import SwiftUI

struct FavoriteFoldersView: View {
    @ObservedObject private var store = FavoriteFolderStore.shared
    @EnvironmentObject private var viewModel: CleanerViewModel

    @State private var measuredList: [FavoriteFolderMeasured] = []
    @State private var isLoading: Bool = false
    @State private var confirmTarget: FavoriteFolderMeasured?
    @State private var isCleaning: Bool = false
    @State private var alertMessage: String?

    var body: some View {
        Group {
            if isLoading && measuredList.isEmpty {
                VStack(spacing: 14) {
                    ProgressView().scaleEffect(1.2)
                    Text("正在统计收藏清理目录的实时占用...")
                        .font(.subheadline)
                        .foregroundColor(.secondary)
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .background(Color(.systemGroupedBackground).ignoresSafeArea())
            } else if store.records.isEmpty {
                VStack(spacing: 14) {
                    Image(systemName: "star.circle")
                        .font(.system(size: 50))
                        .foregroundColor(.orange)
                    Text("尚未收藏任何清理捷径")
                        .font(.headline)
                    Text("在任意 App 详情页切换到「目录浏览」，点击文件夹右上角星标即可将高频目录加入此处，以后一键清空。")
                        .font(.caption)
                        .foregroundColor(.secondary)
                        .multilineTextAlignment(.center)
                        .padding(.horizontal, 32)
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .background(Color(.systemGroupedBackground).ignoresSafeArea())
            } else {
                List {
                    Section(header: Text("已收藏目录 (\(measuredList.count)) · 自动跳过白名单与核心数据库")) {
                        ForEach(measuredList) { entry in
                            VStack(alignment: .leading, spacing: 8) {
                                HStack(spacing: 10) {
                                    Image(systemName: "folder.fill")
                                        .font(.title2)
                                        .foregroundColor(.orange)

                                    VStack(alignment: .leading, spacing: 2) {
                                        Text(entry.record.title)
                                            .font(.subheadline.weight(.semibold))
                                        Text(entry.exists ? "\(entry.fileCount) 个可清理文件 · \(entry.record.relativeDisplay)" : "目录当前不存在或已被清空")
                                            .font(.caption2)
                                            .foregroundColor(.secondary)
                                            .lineLimit(1)
                                    }

                                    Spacer()

                                    Text(ByteFormatHelper.string(from: entry.totalSize))
                                        .font(.subheadline.weight(.bold))
                                        .foregroundColor(entry.totalSize > 0 ? .orange : .secondary)
                                }

                                if entry.exists && !entry.cleanableItems.isEmpty {
                                    Button(action: { confirmTarget = entry }) {
                                        HStack {
                                            Image(systemName: "trash.fill")
                                            Text("一键清空此捷径 (\(ByteFormatHelper.string(from: entry.totalSize)))")
                                                .font(.caption.weight(.semibold))
                                        }
                                        .frame(maxWidth: .infinity)
                                        .padding(.vertical, 8)
                                        .background(Color.red.opacity(0.14))
                                        .foregroundColor(.red)
                                        .cornerRadius(8)
                                    }
                                    .buttonStyle(.plain)
                                    .disabled(isCleaning)
                                }
                            }
                            .padding(.vertical, 4)
                        }
                        .onDelete { offsets in
                            for idx in offsets {
                                let rec = measuredList[idx].record
                                store.remove(path: rec.path)
                            }
                            measuredList.remove(atOffsets: offsets)
                        }
                    }
                }
                .listStyle(.insetGrouped)
            }
        }
        .navigationTitle("常用清理捷径")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .navigationBarTrailing) {
                Button(action: refreshShortcuts) {
                    Image(systemName: "arrow.clockwise")
                }
                .disabled(isLoading || isCleaning)
            }
        }
        .onAppear(perform: refreshShortcuts)
        .alert(
            "确认清空「\(confirmTarget?.record.title ?? "")」？",
            isPresented: Binding(
                get: { confirmTarget != nil },
                set: { if !$0 { confirmTarget = nil } }
            )
        ) {
            Button("确认清空 (\(ByteFormatHelper.string(from: confirmTarget?.totalSize ?? 0)))", role: .destructive) {
                if let target = confirmTarget {
                    cleanShortcut(target)
                }
            }
            Button("取消", role: .cancel) {}
        } message: {
            Text("将删除该目录下 \(confirmTarget?.fileCount ?? 0) 个文件（已自动排除白名单与数据库），删除后无法恢复。")
        }
        .alert("捷径清理完成", isPresented: Binding(
            get: { alertMessage != nil },
            set: { if !$0 { alertMessage = nil } }
        )) {
            Button("好的", role: .cancel) {}
        } message: {
            Text(alertMessage ?? "")
        }
    }

    private func refreshShortcuts() {
        isLoading = true
        Task {
            let measured = await store.measureAllShortcuts()
            await MainActor.run {
                self.measuredList = measured
                self.isLoading = false
            }
        }
    }

    private func cleanShortcut(_ target: FavoriteFolderMeasured) {
        isCleaning = true
        Task {
            let report = await CleanerService.shared.deleteFiles(target.cleanableItems)
            await MainActor.run {
                self.isCleaning = false
                viewModel.totalFreedInSession += report.freedBytes
                viewModel.removePathsAcrossAllDeepCaches(report.deletedPaths)
                viewModel.refreshEnvironment()
                StorageLedgerStore.shared.recordClean(
                    moduleTitle: "快捷清理：\(target.record.title)",
                    deletedCount: report.deletedCount,
                    freedBytes: report.freedBytes
                )
                alertMessage = "成功清空「\(target.record.title)」中 \(report.deletedCount) 个文件，释放 \(ByteFormatHelper.string(from: report.freedBytes))。"
                refreshShortcuts()
            }
        }
    }
}
