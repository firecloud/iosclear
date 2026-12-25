//
//  TrollCleanerApp.swift
//  TrollCleaner
//
//  应用入口：负责启动初始化与自动回收临时视频软链目录
//

import SwiftUI

@main
struct TrollCleanerApp: App {
    @StateObject private var viewModel = CleanerViewModel()
    @StateObject private var photoViewModel = PhotoCleanerViewModel()
    @Environment(\.scenePhase) private var scenePhase

    init() {
        // 启动时清理上次可能遗留的预览软链、临时视频副本与导出 ZIP
        MediaPreviewService.shared.clearTemporaryFiles()
        BatchExportService.shared.cleanupExports()
    }

    var body: some Scene {
        WindowGroup {
            ContentView()
                .environmentObject(viewModel)
                .environmentObject(photoViewModel)
                .onChange(of: scenePhase) { newPhase in
                    if newPhase == .background {
                        MediaPreviewService.shared.clearTemporaryFiles()
                    }
                }
        }
    }
}
