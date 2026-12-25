//
//  PhotoCleanerViewModel.swift
//  TrollCleaner
//
//  相册清理全局状态管理器：负责权限请求、相册分类与重复查重扫描、
//  敏感度切换、以及删除照片/视频后的本地列表即时同步。
//

import Foundation
import SwiftUI
import Photos

@MainActor
final class PhotoCleanerViewModel: ObservableObject {
    @Published var authStatus: PHAuthorizationStatus = PHPhotoLibrary.authorizationStatus(for: .readWrite)
    @Published var snapshot: PhotoLibraryScanSnapshot?
    @Published var isScanning: Bool = false
    @Published var progress = PhotoScanProgress(stageText: "点击扫描分析相册重复与表情包", progress: 0, detailText: "")
    @Published var sensitivity: DuplicateSensitivity = .balanced
    @Published var totalFreedBytesInSession: Int64 = 0

    private var scanTask: Task<Void, Never>?

    var isAuthorized: Bool {
        authStatus == .authorized || authStatus == .limited
    }

    func refreshAuthStatus() {
        authStatus = PHPhotoLibrary.authorizationStatus(for: .readWrite)
    }

    func requestAccessAndScan() {
        Task {
            let status = await PhotoCleanerService.shared.requestAuthorization()
            self.authStatus = status
            if status == .authorized || status == .limited {
                self.startScan()
            }
        }
    }

    func startScan() {
        scanTask?.cancel()
        isScanning = true
        IdleTimerGuard.shared.beginKeepAwake()
        progress = PhotoScanProgress(stageText: "准备扫描系统相册...", progress: 0.02, detailText: "")
        let currentSensitivity = sensitivity

        scanTask = Task {
            let result = await PhotoCleanerService.shared.scanPhotoLibrary(sensitivity: currentSensitivity) { prog in
                Task { @MainActor in
                    self.progress = prog
                }
            }
            IdleTimerGuard.shared.endKeepAwake()
            if !Task.isCancelled {
                self.snapshot = result
                self.isScanning = false
            }
        }
    }

    func cancelScan() {
        if isScanning {
            IdleTimerGuard.shared.endKeepAwake()
        }
        scanTask?.cancel()
        isScanning = false
        progress = PhotoScanProgress(stageText: "已停止相册扫描", progress: 0, detailText: "")
    }

    /// 执行安全删除（移入系统「最近删除」）并即时同步本地分类与重复分组
    func deletePhotoItems(_ items: [PhotoAssetItem]) async throws -> (count: Int, freedBytes: Int64) {
        let (deletedIds, freed) = try await PhotoCleanerService.shared.deleteAssets(items)
        guard !deletedIds.isEmpty else { return (0, 0) }
        totalFreedBytesInSession += freed
        StorageLedgerStore.shared.recordClean(moduleTitle: "相册智能清理", deletedCount: deletedIds.count, freedBytes: freed)

        if let old = snapshot {
            let remainingAll = old.allAssets.filter { !deletedIds.contains($0.id) }
            let remainingCategories: [PhotoCategorySummary] = old.categories.map { cat in
                let filtered = cat.items.filter { !deletedIds.contains($0.id) }
                let sum = filtered.reduce(Int64(0)) { $0 + $1.fileSize }
                return PhotoCategorySummary(type: cat.type, items: filtered, totalSize: sum)
            }

            func pruneGroups(_ groups: [DuplicateMediaGroup]) -> [DuplicateMediaGroup] {
                groups.compactMap { g in
                    let rem = g.items.filter { !deletedIds.contains($0.id) }
                    guard rem.count >= 2 else { return nil }
                    let keep = rem.contains(where: { $0.id == g.recommendedKeepId }) ? g.recommendedKeepId : rem[0].id
                    return DuplicateMediaGroup(
                        id: g.id,
                        isVideo: g.isVideo,
                        matchKind: g.matchKind,
                        items: rem,
                        recommendedKeepId: keep
                    )
                }.sorted { $0.reclaimableBytes > $1.reclaimableBytes }
            }

            let newPhotosCount = remainingAll.filter { !$0.isVideo }.count
            let newVideosCount = remainingAll.filter { $0.isVideo }.count
            let newTotalBytes = remainingAll.reduce(Int64(0)) { $0 + $1.fileSize }

            self.snapshot = PhotoLibraryScanSnapshot(
                allAssets: remainingAll,
                totalPhotosCount: newPhotosCount,
                totalVideosCount: newVideosCount,
                totalLibraryBytes: newTotalBytes,
                categories: remainingCategories,
                duplicateImageGroups: pruneGroups(old.duplicateImageGroups),
                duplicateVideoGroups: pruneGroups(old.duplicateVideoGroups),
                scannedDate: old.scannedDate
            )
        }

        return (deletedIds.count, freed)
    }

    /// 快捷获取某个分类的汇总
    func categorySummary(for type: PhotoCategoryType) -> PhotoCategorySummary? {
        snapshot?.categories.first(where: { $0.type == type })
    }
}
