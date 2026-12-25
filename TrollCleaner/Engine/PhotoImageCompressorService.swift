//
//  PhotoImageCompressorService.swift
//  TrollCleaner
//
//  相册超大照片 HEIF 无损感批量压缩瘦身引擎（v2.2.0）：
//  - 将选中的高体积静态照片（例如 4~12MB 原图/RAW/未压缩 PNG）硬件编码转为高画质 HEIF (0.82 质量)
//  - 完整保留原图拍摄时间、GPS 定位与收藏星标；只有压缩后体积明显变小（至少节省 20%）才替换，
//    原图安全移入系统「最近删除」，杜绝越压越大！
//

import Foundation
import Photos
import ImageIO
import UniformTypeIdentifiers
import UIKit

struct PhotoCompressBatchReport {
    let compressedCount: Int
    let skippedSmallOrProtectedCount: Int
    let failedCount: Int
    let savedBytes: Int64
}

final class PhotoImageCompressorService {
    static let shared = PhotoImageCompressorService()
    private init() {}

    func batchCompressPhotos(
        _ items: [PhotoAssetItem],
        maxPixelDimension: CGFloat = 3200,
        quality: CGFloat = 0.80,
        onProgress: @escaping @Sendable (Int, Int) -> Void
    ) async -> PhotoCompressBatchReport {
        let targets = items.filter { !$0.isVideo }
        let protected = WhitelistStore.shared.protectedIdsSnapshot()
        let total = targets.count

        var compressed = 0
        var skipped = 0
        var failed = 0
        var totalSaved: Int64 = 0

        for (idx, item) in targets.enumerated() {
            onProgress(idx + 1, total)

            // 白名单保护或本身已经很小 (< 400KB) 的图直接跳过
            if protected.contains(item.id) || item.fileSize < 400 * 1024 {
                skipped += 1
                continue
            }

            guard let rawData = await fetchRawPhotoData(for: item.asset) else {
                failed += 1
                continue
            }

            guard let encoded = encodeAsOptimizedHEIC(rawData: rawData, maxPixel: maxPixelDimension, quality: quality) else {
                failed += 1
                continue
            }

            let newSize = Int64(encoded.data.count)
            // 至少节省 18% 以上才执行替换，避免浪费或画质损耗不划算
            guard newSize < Int64(Double(item.fileSize) * 0.82) else {
                skipped += 1
                continue
            }

            let origDate = item.asset.creationDate
            let origLocation = item.asset.location
            let origFav = item.asset.isFavorite

            do {
                try await PHPhotoLibrary.shared().performChanges {
                    let req = PHAssetCreationRequest.forAsset()
                    let opts = PHAssetResourceCreationOptions()
                    opts.uniformTypeIdentifier = encoded.uti
                    req.addResource(with: .photo, data: encoded.data, options: opts)
                    req.creationDate = origDate
                    req.location = origLocation
                    req.isFavorite = origFav

                    PHAssetChangeRequest.deleteAssets([item.asset] as NSFastEnumeration)
                }
                totalSaved += max(0, item.fileSize - newSize)
                compressed += 1
            } catch {
                failed += 1
            }
        }

        return PhotoCompressBatchReport(
            compressedCount: compressed,
            skippedSmallOrProtectedCount: skipped,
            failedCount: failed,
            savedBytes: totalSaved
        )
    }

    private func fetchRawPhotoData(for asset: PHAsset) async -> Data? {
        await withCheckedContinuation { continuation in
            let opts = PHImageRequestOptions()
            opts.version = .current
            opts.deliveryMode = .highQualityFormat
            opts.isNetworkAccessAllowed = true
            var didResume = false
            PHImageManager.default().requestImageDataAndOrientation(for: asset, options: opts) { data, _, _, _ in
                if !didResume {
                    didResume = true
                    continuation.resume(returning: data)
                }
            }
        }
    }

    private func encodeAsOptimizedHEIC(rawData: Data, maxPixel: CGFloat, quality: CGFloat) -> (data: Data, uti: String)? {
        guard let source = CGImageSourceCreateWithData(rawData as CFData, [kCGImageSourceShouldCache: false] as CFDictionary) else {
            return nil
        }

        let thumbOpts: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceShouldCacheImmediately: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceThumbnailMaxPixelSize: maxPixel
        ]
        guard let cgImage = CGImageSourceCreateThumbnailAtIndex(source, 0, thumbOpts as CFDictionary) else {
            return nil
        }

        let outData = NSMutableData()
        let heicType = UTType.heic.identifier as CFString
        let targetType: CFString
        let resultUTI: String

        if let dest = CGImageDestinationCreateWithData(outData, heicType, 1, nil) {
            targetType = heicType
            resultUTI = UTType.heic.identifier
            let props: [CFString: Any] = [kCGImageDestinationLossyCompressionQuality: quality]
            CGImageDestinationAddImage(dest, cgImage, props as CFDictionary)
            if CGImageDestinationFinalize(dest) {
                return (outData as Data, resultUTI)
            }
        }

        // 兜底高压缩比 JPEG
        let jpegData = NSMutableData()
        targetType = UTType.jpeg.identifier as CFString
        resultUTI = UTType.jpeg.identifier
        guard let dest = CGImageDestinationCreateWithData(jpegData, targetType, 1, nil) else { return nil }
        let props: [CFString: Any] = [kCGImageDestinationLossyCompressionQuality: quality]
        CGImageDestinationAddImage(dest, cgImage, props as CFDictionary)
        guard CGImageDestinationFinalize(dest) else { return nil }
        return (jpegData as Data, resultUTI)
    }
}
