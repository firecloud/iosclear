//
//  LedgerAndWhitelistViews.swift
//  TrollCleaner
//
//  包含两个实用管理页面：
//  1. StorageLedgerView：清理历史账本（累计释放空间）+ 应用空间暴涨监控榜
//  2. WhitelistManagementView：保护白名单保险箱管理（查看与移出受保护文件/照片）
//

import SwiftUI

struct StorageLedgerView: View {
    @ObservedObject private var ledger = StorageLedgerStore.shared
    @EnvironmentObject private var viewModel: CleanerViewModel
    @State private var showClearAlert: Bool = false

    private static let dateFmt: DateFormatter = {
        let f = DateFormatter()
        f.dateFormat = "MM-dd HH:mm"
        return f
    }()

    var body: some View {
        List {
            // 累计成果卡片
            Section {
                HStack(spacing: 16) {
                    VStack(alignment: .leading, spacing: 4) {
                        Text("历史累计释放空间")
                            .font(.caption)
                            .foregroundColor(.secondary)
                        Text(ByteFormatHelper.string(from: ledger.totalHistoricalFreedBytes))
                            .font(.system(size: 28, weight: .bold, design: .rounded))
                            .foregroundColor(.green)
                    }
                    Spacer()
                    VStack(alignment: .trailing, spacing: 4) {
                        Text("累计清理项目")
                            .font(.caption)
                            .foregroundColor(.secondary)
                        Text("\(ledger.totalHistoricalDeletedCount) 项")
                            .font(.headline.weight(.bold))
                    }
                }
                .padding(.vertical, 6)
            }

            // 空间暴涨监控榜
            Section(header: Text("应用空间暴涨监控（较上次快照增长 ≥30MB）")) {
                if ledger.growthAlerts.isEmpty {
                    Text("近期未检测到明显空间暴涨的应用（持续使用扫描后将自动对比体积变化）")
                        .font(.caption)
                        .foregroundColor(.secondary)
                } else {
                    ForEach(ledger.growthAlerts) { alert in
                        if let matchedApp = viewModel.apps.first(where: { $0.bundleIdentifier == alert.bundleId }) {
                            NavigationLink(destination: AppDetailView(app: matchedApp)) {
                                growthRow(alert)
                            }
                        } else {
                            growthRow(alert)
                        }
                    }

                    Button("将当前体积设为新对比基准") {
                        ledger.resetBaseline()
                    }
                    .font(.caption)
                }
            }

            // 历史清理记录
            Section(header: Text("清理历史记录 (\(ledger.entries.count))")) {
                if ledger.entries.isEmpty {
                    Text("暂无清理记录，完成任意一次清理后将自动记账")
                        .font(.caption)
                        .foregroundColor(.secondary)
                } else {
                    ForEach(ledger.entries) { entry in
                        HStack {
                            VStack(alignment: .leading, spacing: 3) {
                                Text(entry.moduleTitle)
                                    .font(.subheadline.weight(.semibold))
                                Text("\(Self.dateFmt.string(from: entry.date)) · 清理 \(entry.deletedCount) 项")
                                    .font(.caption2)
                                    .foregroundColor(.secondary)
                            }
                            Spacer()
                            Text("+\(ByteFormatHelper.string(from: entry.freedBytes))")
                                .font(.subheadline.weight(.bold))
                                .foregroundColor(.green)
                        }
                        .padding(.vertical, 2)
                    }
                }
            }
        }
        .listStyle(.insetGrouped)
        .navigationTitle("清理账本与暴涨监控")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .navigationBarTrailing) {
                if !ledger.entries.isEmpty {
                    Button("清空记录") { showClearAlert = true }
                        .foregroundColor(.red)
                }
            }
        }
        .alert("确认清空清理账本？", isPresented: $showClearAlert) {
            Button("清空", role: .destructive) { ledger.clearHistory() }
            Button("取消", role: .cancel) {}
        }
    }

    private func growthRow(_ alert: AppGrowthAlert) -> some View {
        HStack {
            VStack(alignment: .leading, spacing: 2) {
                Text(alert.appName)
                    .font(.subheadline.weight(.semibold))
                Text("\(ByteFormatHelper.string(from: alert.previousSize)) → \(ByteFormatHelper.string(from: alert.currentSize))")
                    .font(.caption2)
                    .foregroundColor(.secondary)
            }
            Spacer()
            Text("+\(ByteFormatHelper.string(from: alert.growthBytes))")
                .font(.subheadline.weight(.bold))
                .foregroundColor(.red)
        }
        .padding(.vertical, 2)
    }
}

struct WhitelistManagementView: View {
    @ObservedObject private var whitelist = WhitelistStore.shared
    @State private var showClearAllAlert: Bool = false

    private static let dateFmt: DateFormatter = {
        let f = DateFormatter()
        f.dateFormat = "yyyy-MM-dd HH:mm"
        return f
    }()

    var body: some View {
        List {
            Section {
                HStack(spacing: 10) {
                    Image(systemName: "lock.shield.fill")
                        .font(.title2)
                        .foregroundColor(.yellow)
                    Text("加入白名单的图片、视频与文件将在「全选」「一键安全瘦身」「时间清理」和底层删除器中自动跳过保护，绝不误删。")
                        .font(.caption)
                        .foregroundColor(.secondary)
                }
                .padding(.vertical, 4)
            }

            if whitelist.records.isEmpty {
                Section {
                    VStack(spacing: 8) {
                        Image(systemName: "shield.slash")
                            .font(.largeTitle)
                            .foregroundColor(.secondary)
                        Text("保护白名单为空")
                            .font(.subheadline)
                            .foregroundColor(.secondary)
                        Text("在微信/QQ 媒体预览页或相册预览页点击「加入白名单」即可锁定珍贵内容")
                            .font(.caption2)
                            .foregroundColor(.secondary)
                            .multilineTextAlignment(.center)
                    }
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 24)
                }
            } else {
                Section(header: Text("已受保护项 (\(whitelist.records.count)) · 左滑可移出白名单")) {
                    ForEach(whitelist.records) { rec in
                        HStack(spacing: 10) {
                            Image(systemName: rec.isPhotoAsset ? "photo.fill" : "doc.fill")
                                .foregroundColor(rec.isPhotoAsset ? .pink : .blue)
                            VStack(alignment: .leading, spacing: 2) {
                                Text(rec.displayName)
                                    .font(.subheadline.weight(.medium))
                                    .lineLimit(1)
                                Text("\(rec.subtitle) · \(Self.dateFmt.string(from: rec.addedDate))")
                                    .font(.caption2)
                                    .foregroundColor(.secondary)
                                    .lineLimit(1)
                            }
                            Spacer()
                            Text(ByteFormatHelper.string(from: rec.size))
                                .font(.caption.weight(.bold))
                                .foregroundColor(.secondary)
                        }
                    }
                    .onDelete { offsets in
                        for idx in offsets {
                            whitelist.remove(id: whitelist.records[idx].id)
                        }
                    }
                }
            }
        }
        .listStyle(.insetGrouped)
        .navigationTitle("保护白名单保险箱")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .navigationBarTrailing) {
                if !whitelist.records.isEmpty {
                    Button("全部移出") { showClearAllAlert = true }
                        .foregroundColor(.red)
                }
            }
        }
        .alert("确认清空所有保护白名单？", isPresented: $showClearAllAlert) {
            Button("全部移出", role: .destructive) { whitelist.clearAll() }
            Button("取消", role: .cancel) {}
        }
    }
}
