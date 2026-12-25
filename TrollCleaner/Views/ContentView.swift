//
//  ContentView.swift
//  TrollCleaner
//
//  主导航框架（v1.1.0）：包含「存储体检」「全部应用」「相册清理」「安全与设置」四个一级标签页
//

import SwiftUI

struct ContentView: View {
    @EnvironmentObject private var viewModel: CleanerViewModel
    @EnvironmentObject private var photoViewModel: PhotoCleanerViewModel
    @State private var selectedTab: Int = 0

    var body: some View {
        TabView(selection: $selectedTab) {
            DashboardView(
                onJumpToAllApps: { selectedTab = 1 },
                onJumpToPhotoCleaner: { selectedTab = 2 }
            )
            .tabItem {
                Label("存储体检", systemImage: "gauge.medium")
            }
            .tag(0)

            AppListView()
                .tabItem {
                    Label("全部应用", systemImage: "square.grid.2x2.fill")
                }
                .tag(1)

            PhotoCleanerView()
                .tabItem {
                    Label("相册清理", systemImage: "photo.on.rectangle.angled")
                }
                .tag(2)

            SettingsAndInfoView()
                .tabItem {
                    Label("安全与设置", systemImage: "shield.lefthalf.filled")
                }
                .tag(3)
        }
        .onAppear {
            // 若已有上次扫描快照且用户未开启「启动自动重扫」，则冷启动瞬间零等待呈现列表！
            if (viewModel.apps.isEmpty || CleanerSettingsStore.shared.autoRescanOnLaunch) && !viewModel.isScanningApps {
                viewModel.startFullAppScan()
            }
        }
    }
}
