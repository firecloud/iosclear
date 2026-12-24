//
//  LivePhotoConverterService.swift
//  TrollCleaner
//
//  实况照片（Live Photo）一键批量转高清静态照片服务：
//  - 提取原版静态图片数据（保留 100% 原始分辨率、拍摄时间、GPS 定位与收藏星标）
//  - 写入新静态照片并将原 Live Photo 安全移入系统「最近删除」，直接省出 50%~65% 占用空间
//

import Foundation
import Photos

struct LivePhotoConvertReport {
    let convertedCount: Int
    let skippedProtectedCount: Int
    let failedCount: Int
    let estimatedSavedBytes: Int64
}

final class LivePhotoConverterService {
    static let shared = LivePhotoConverterService()
    private init() {}

    /// 批量将选中的实况照片转换为静态高清照片
    func convertToStillPhotos(
        _ items: [PhotoAssetItem],
        onProgress: @escaping @Sendable (Int, Int) -> Void
    ) async -> LivePhotoConvertReport {
        let liveTargets = items.filter { $0.isLivePhoto && !$0.isVideo }
        let total = liveTargets.count
        var converted = 0
        var skipped = 0
        var failed = 0
        var savedBytes: Int64 = 0

        for (index, item) in liveTargets.enumerated() {
            onProgress(index + 1, total)

            // 白名单保护硬跳过
            if WhitelistStore.shared.isProtected(item.id) {
                skipped += 1
                continue
            }

            // 1. 提取原版静态照片字节数据（不含动态伴生视频）
            guard let (stillData, uti) = await fetchStillImageData(for: item.asset), !stillData.isEmpty else {
                failed += 1
                continue
            }

            let origDate = item.asset.creationDate
            let origLocation = item.asset.location
            let origFavorite = item.asset.isFavorite

            do {
                try await PHPhotoLibrary.shared().performChanges {
                    let creation = PHAssetCreationRequest.forAsset()
                    let options = PHAssetResourceCreationOptions()
                    if let uti = uti {
                        options.uniformTypeIdentifier = uti
                    }
                    creation.addResource(with: .photo, data: stillData, options: options)
                    creation.creationDate = origDate
                    creation.location = origLocation
                    creation.isFavorite = origFavorite

                    // 静图写入成功后再将原 Live Photo 移入「最近删除」
                    PHAssetChangeRequest.deleteAssets([item.asset] as NSFastEnumeration)
                }

                let stillSize = Int64(stillData.count)
                let saved = max(0, item.fileSize - stillSize)
                savedBytes += saved
                converted += 1
            } catch {
                failed += 1
            }
        }

        return LivePhotoConvertReport(
            convertedCount: converted,
            skippedProtectedCount: skipped,
            failedCount: failed,
            estimatedSavedBytes: savedBytes
        )
    }

    private func fetchStillImageData(for asset: PHAsset) async -> (Data, String?)? {
        await withCheckedContinuation { continuation in
            let options = PHImageRequestOptions()
            options.version = .current
            options.deliveryMode = .highQualityFormat
            options.isNetworkAccessAllowed = true

            var didResume = false
            PHImageManager.default().requestImageDataAndOrientation(for: asset, options: options) { data, dataUTI, _, _ in
                if !didResume {
                    didResume = true
                    if let d = data {
                        continuation.resume(returning: (d, dataUTI))
                    } else {
                        continuation.resume(returning: nil)
                    }
                }
            }
        }
    }
}
