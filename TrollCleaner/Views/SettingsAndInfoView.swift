//
//  SettingsAndInfoView.swift
//  TrollCleaner
//
//  安全策略说明、系统应用开关、临时预览软链回收与版本信息
//

import SwiftUI

struct SettingsAndInfoView: View {
    @EnvironmentObject private var viewModel: CleanerViewModel
    @ObservedObject private var whitelist = WhitelistStore.shared
    @ObservedObject private var ledger = StorageLedgerStore.shared
    @State private var toastMessage: String?

    var body: some View {
        NavigationView {
            List {
                Section(header: Text("保险箱与账本管理")) {
                    NavigationLink(destination: WhitelistManagementView()) {
                        HStack {
                            Label("保护白名单保险箱", systemImage: "lock.shield.fill")
                                .foregroundColor(.primary)
                            Spacer()
                            Text("\(whitelist.records.count) 项")
                                .foregroundColor(.secondary)
                        }
                    }

                    NavigationLink(destination: StorageLedgerView()) {
                        HStack {
                            Label("清理历史账本与暴涨监控", systemImage: "chart.bar.doc.horizontal.fill")
                                .foregroundColor(.primary)
                            Spacer()
                            Text(ByteFormatHelper.string(from: ledger.totalHistoricalFreedBytes))
                                .foregroundColor(.green)
                        }
                    }
                }

                Section(header: Text("扫描范围设置")) {
                    Toggle("包含苹果系统自带应用（谨慎操作）", isOn: $viewModel.includeSystemApps)
                        .onChange(of: viewModel.includeSystemApps) { _ in
                            viewModel.startFullAppScan()
                        }
                }

                Section(header: Text("安全保护机制")) {
                    infoRow(
                        icon: "lock.shield.fill",
                        color: .red,
                        title: "聊天记录与数据库硬保护",
                        detail: "自动识别并锁定 QQ.db、nt_msg.db、MM.sqlite、SQLite 魔数文件及 Library/Preferences 配置，防止误删导致聊天记录丢失或退出登录。"
                    )
                    infoRow(
                        icon: "eye.fill",
                        color: .blue,
                        title: "无后缀媒体穿透预览",
                        detail: "通过读取文件前 32 字节魔数（Magic Bytes），无需文件后缀即可直接识别 QQ/微信缓存中的 JPEG、PNG、GIF、WebP、HEIC 与 MP4/MOV 视频。"
                    )
                    infoRow(
                        icon: "face.smiling.fill",
                        color: .orange,
                        title: "相册重复去重与表情包识别",
                        detail: "纯本地 64-bit dHash 感知哈希查重（支持重复图片、连拍相似图及压缩重复视频），并综合动图、白底熊猫头与像素特征识别无意义表情包；所有相册清理均安全移入系统「最近删除」。"
                    )
                    infoRow(
                        icon: "link",
                        color: .green,
                        title: "QQ/微信视频可靠缩略图与零残留播放",
                        detail: "优先读取伴生封面与零拷贝软链，若跨容器受限则按需解码关键帧后立即回收临时文件，保证视频直接先看清缩略图与时长。"
                    )
                }

                Section(header: Text("维护工具")) {
                    Button(action: {
                        MediaPreviewService.shared.clearTemporaryFiles()
                        toastMessage = "已清理全部预览缩略图缓存与临时软链"
                    }) {
                        Label("清理本工具临时预览缓存", systemImage: "trash.slash")
                    }

                    Button(action: {
                        PhotoIndexCache.shared.clearAll()
                        toastMessage = "已重置相册增量特征索引，下次扫描将全量重建"
                    }) {
                        Label("重置相册增量索引缓存", systemImage: "arrow.counterclockwise")
                    }
                }

                Section(header: Text("关于巨魔清道夫")) {
                    HStack {
                        Text("版本")
                        Spacer()
                        Text("2.1.0 (iOS 15+ TrollStore 极速版)")
                            .foregroundColor(.secondary)
                    }
                    HStack {
                        Text("运行权限")
                        Spacer()
                        Text(viewModel.hasTrollStoreAccess ? "无沙盒全容器模式" : "标准沙盒受限模式")
                            .foregroundColor(viewModel.hasTrollStoreAccess ? .green : .orange)
                    }
                }
            }
            .listStyle(.insetGrouped)
            .navigationTitle("安全与设置")
            .alert("提示", isPresented: Binding(
                get: { toastMessage != nil },
                set: { if !$0 { toastMessage = nil } }
            )) {
                Button("好的", role: .cancel) {}
            } message: {
                Text(toastMessage ?? "")
            }
        }
        .navigationViewStyle(.stack)
    }

    private func infoRow(icon: String, color: Color, title: String, detail: String) -> some View {
        HStack(alignment: .top, spacing: 12) {
            Image(systemName: icon)
                .font(.title3)
                .foregroundColor(color)
                .frame(width: 26)
                .padding(.top, 2)
            VStack(alignment: .leading, spacing: 4) {
                Text(title)
                    .font(.subheadline.weight(.semibold))
                Text(detail)
                    .font(.caption)
                    .foregroundColor(.secondary)
            }
        }
        .padding(.vertical, 4)
    }
}
