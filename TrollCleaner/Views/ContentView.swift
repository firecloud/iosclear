//
//  ContentView.swift
//  TrollCleaner
//
//  主导航框架：包含「存储体检」「全部应用」「关于与安全」三个核心标签页
//

import SwiftUI

struct ContentView: View {
    @EnvironmentObject private var viewModel: CleanerViewModel
    @State private var selectedTab: Int = 0

    var body: some View {
        TabView(selection: $selectedTab) {
            DashboardView(onJumpToAllApps: {
                selectedTab = 1
            })
            .tabItem {
                Label("存储体检", systemImage: "gauge.medium")
            }
            .tag(0)

            AppListView()
                .tabItem {
                    Label("全部应用", systemImage: "square.grid.2x2.fill")
                }
                .tag(1)

            SettingsAndInfoView()
                .tabItem {
                    Label("安全与设置", systemImage: "shield.lefthalf.filled")
                }
                .tag(2)
        }
        .onAppear {
            if viewModel.apps.isEmpty && !viewModel.isScanningApps {
                viewModel.startFullAppScan()
            }
        }
    }
}
