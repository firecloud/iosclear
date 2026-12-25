//
//  AppListView.swift
//  TrollCleaner
//
//  全部应用缓存列表页：支持搜索、排序方式切换、仅看社交专清筛选，
//  点击任意应用直接进入深度分析、媒体画廊与目录浏览器。
//

import SwiftUI

struct AppListView: View {
    @EnvironmentObject private var viewModel: CleanerViewModel
    @State private var searchText: String = ""
    @State private var onlySocial: Bool = false

    private var filteredApps: [AppContainerInfo] {
        viewModel.sortedApps(searchText: searchText, onlySocial: onlySocial)
    }

    var body: some View {
        NavigationView {
            List {
                // 快捷筛选条
                Section {
                    Toggle("仅显示 QQ / 微信 / 热门内容专清应用", isOn: $onlySocial)
                        .font(.subheadline)
                }

                if filteredApps.isEmpty {
                    Section {
                        VStack(spacing: 10) {
                            Image(systemName: viewModel.isScanningApps ? "hourglass" : "tray")
                                .font(.largeTitle)
                                .foregroundColor(.secondary)
                            Text(viewModel.isScanningApps ? "正在扫描应用容器..." : "暂无匹配的应用")
                                .font(.subheadline)
                                .foregroundColor(.secondary)
                        }
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 32)
                    }
                } else {
                    Section(header: Text("共 \(filteredApps.count) 个应用 · 点击进入查看图片视频与详细缓存")) {
                        ForEach(filteredApps) { app in
                            NavigationLink(destination: AppDetailView(app: app)) {
                                AppRowItemView(app: app, showChevron: false)
                                    .padding(.vertical, 2)
                            }
                        }
                    }
                }
            }
            .listStyle(.insetGrouped)
            .navigationTitle("全部应用")
            .searchable(text: $searchText, prompt: "搜索应用名称或 Bundle ID（如 QQ）")
            .toolbar {
                ToolbarItem(placement: .navigationBarTrailing) {
                    Menu {
                        Picker("排序方式", selection: $viewModel.sortOrder) {
                            ForEach(AppSortOrder.allCases) { order in
                                Text(order.rawValue).tag(order)
                            }
                        }

                        Divider()

                        Button(action: { viewModel.startFullAppScan() }) {
                            Label("重新扫描所有应用", systemImage: "arrow.clockwise")
                        }
                    } label: {
                        Image(systemName: "arrow.up.arrow.down.circle")
                    }
                }
            }
        }
        .navigationViewStyle(.stack)
    }
}
