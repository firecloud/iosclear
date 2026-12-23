//
//  SettingsAndInfoView.swift
//  TrollCleaner
//
//  安全策略说明、系统应用开关、临时预览软链回收与版本信息
//

import SwiftUI

struct SettingsAndInfoView: View {
    @EnvironmentObject private var viewModel: CleanerViewModel
    @State private var toastMessage: String?

    var body: some View {
        NavigationView {
            List {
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
                        icon: "link",
                        color: .green,
                        title: "零拷贝视频预览技术",
                        detail: "播放无后缀缓存视频时仅创建轻量符号链接，不复制原文件、不额外占用手机存储空间，退回后台自动清理。"
                    )
                }

                Section(header: Text("维护工具")) {
                    Button(action: {
                        MediaPreviewService.shared.clearTemporaryFiles()
                        toastMessage = "已清理全部预览缩略图缓存与临时软链"
                    }) {
                        Label("清理本工具临时预览缓存", systemImage: "trash.slash")
                    }
                }

                Section(header: Text("关于巨魔清道夫")) {
                    HStack {
                        Text("版本")
                        Spacer()
                        Text("1.0.0 (iOS 15+ TrollStore)")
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
