//
//  MemeDetectorEngine.swift
//  TrollCleaner
//
//  纯原生表情包 / 斗图 / 梗图智能识别引擎（无需外部 ML 模型，单张 ~1ms）：
//  综合「动图特征 + 无相机拍摄元数据 + 尺寸/方形比例 + 白底/黑白熊猫头像素分析 + 色彩简洁度 + 透明贴纸通道」
//  多维度加权评分，精准将无意义的表情包与正常生活照/风景照/截图区分开来。
//

import Foundation
import UIKit
import CoreGraphics
import ImageIO
import Photos

/// 表情包识别评估结果
struct MemeDetectionResult {
    /// 是否判定为疑似表情包
    let isMeme: Bool
    /// 置信度评分（0 ~ 100，>= 55 判定为表情包）
    let score: Int
    /// 可读识别依据（如 "GIF 动图"、"白底/黑白熊猫头"、"小尺寸无拍摄信息方图"）
    let reason: String
}

enum MemeDetectorEngine {
    static let memeScoreThreshold: Int = 55

    /// 评估系统相册中的一张照片是否为无意义表情包
    static func evaluatePhotoAsset(
        asset: PHAsset,
        fileSize: Int64,
        thumbnail: UIImage?,
        uniformTypeIdentifier: String?
    ) -> MemeDetectionResult {
        // 截图、实况照片、视频、连拍不归为表情包（它们各有专属分类）
        if asset.mediaType != .image ||
            asset.mediaSubtypes.contains(.photoScreenshot) ||
            asset.mediaSubtypes.contains(.photoLive) ||
            asset.representsBurst {
            return MemeDetectionResult(isMeme: false, score: 0, reason: "")
        }

        let isGif = (uniformTypeIdentifier?.lowercased().contains("gif") == true)
        let isWebP = (uniformTypeIdentifier?.lowercased().contains("webp") == true)
        let hasGPS = (asset.location != nil)

        return evaluateCore(
            pixelWidth: asset.pixelWidth,
            pixelHeight: asset.pixelHeight,
            fileSize: fileSize,
            isGif: isGif,
            isWebP: isWebP,
            hasCameraMetadata: hasGPS, // 带 GPS 定位的照片极大概率是实拍照片
            thumbnail: thumbnail,
            pathHintIsEmoji: false
        )
    }

    /// 评估 QQ / 微信等 App 缓存图片文件是否为表情包
    static func evaluateCacheFile(item: CacheFileItem, thumbnail: UIImage?) -> MemeDetectionResult {
        guard item.mediaKind == .image || item.mediaKind == .gif else {
            return MemeDetectionResult(isMeme: false, score: 0, reason: "")
        }

        let lowerPath = item.relativePath.lowercased()
        let pathIsEmoji = lowerPath.contains("emoji") || lowerPath.contains("emoticon") ||
            lowerPath.contains("marketface") || lowerPath.contains("customface") ||
            lowerPath.contains("sticker") || item.category == .stickersAndAvatars

        if item.mediaKind == .gif {
            return MemeDetectionResult(isMeme: true, score: 90, reason: "GIF 动图表情包")
        }

        // 快速读取图片像素宽高与 EXIF（仅解析头部，极低开销）
        var width = 0
        var height = 0
        var hasCameraExif = false
        var isAnimated = false

        if let source = CGImageSourceCreateWithURL(item.url as CFURL, [kCGImageSourceShouldCache: false] as CFDictionary) {
            if CGImageSourceGetCount(source) > 1 {
                isAnimated = true
            }
            if let props = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any] {
                width = (props[kCGImagePropertyPixelWidth] as? Int) ?? 0
                height = (props[kCGImagePropertyPixelHeight] as? Int) ?? 0
                if let tiff = props[kCGImagePropertyTIFFDictionary] as? [CFString: Any],
                   (tiff[kCGImagePropertyTIFFMake] != nil || tiff[kCGImagePropertyTIFFModel] != nil) {
                    hasCameraExif = true
                }
                if props[kCGImagePropertyGPSDictionary] != nil {
                    hasCameraExif = true
                }
            }
        }

        if isAnimated {
            return MemeDetectionResult(isMeme: true, score: 92, reason: "动态表情包")
        }

        let isWebP = (item.detectedExtension?.lowercased() == "webp")
        return evaluateCore(
            pixelWidth: width,
            pixelHeight: height,
            fileSize: item.size,
            isGif: false,
            isWebP: isWebP,
            hasCameraMetadata: hasCameraExif,
            thumbnail: thumbnail,
            pathHintIsEmoji: pathIsEmoji
        )
    }

    // MARK: - 核心多维加权评分算法

    private static func evaluateCore(
        pixelWidth: Int,
        pixelHeight: Int,
        fileSize: Int64,
        isGif: Bool,
        isWebP: Bool,
        hasCameraMetadata: Bool,
        thumbnail: UIImage?,
        pathHintIsEmoji: Bool
    ) -> MemeDetectionResult {
        var score = 0
        var reasons: [String] = []

        // 1. GIF 动图直接高分命中
        if isGif {
            score += 65
            reasons.append("GIF 动图")
        }

        // 2. WebP 在手机相册和聊天里极常见于表情贴纸
        if isWebP {
            score += 30
            reasons.append("WebP 贴纸格式")
        }

        // 3. 路径命中表情目录
        if pathHintIsEmoji {
            score += 40
            reasons.append("表情缓存目录")
        }

        // 4. 明确含相机 EXIF / GPS 定位的生活实拍照强降权（避免误伤真实照片！）
        if hasCameraMetadata {
            score -= 45
        }

        // 5. 尺寸与宽高比特征分析
        let maxSide = max(pixelWidth, pixelHeight)
        let minSide = min(pixelWidth, pixelHeight)
        if maxSide > 0 && minSide > 0 {
            let ratio = Double(maxSide) / Double(minSide)

            // 超高分辨率大图（例如 > 1600px 且 > 1.5MB）极大概率是正常照片或海报，降权
            if maxSide >= 1600 && fileSize > 1_200_000 {
                score -= 35
            }

            // 典型表情包小尺寸（<= 640px）
            if maxSide <= 640 {
                score += 28
                if ratio <= 1.35 {
                    score += 12
                    reasons.append("小尺寸方形图(\(pixelWidth)×\(pixelHeight))")
                } else {
                    reasons.append("小尺寸图片")
                }
            } else if maxSide <= 1080 && ratio <= 1.25 && fileSize < 400_000 {
                // 中等方形小体积压缩图（微信常见 500~900px 表情图）
                score += 20
                reasons.append("轻量方形梗图")
            }
        }

        // 6. 极小文件体积辅助（5KB ~ 180KB 且非大图）
        if fileSize > 0 && fileSize <= 180_000 && maxSide <= 1080 {
            score += 10
        }

        // 7. 视觉像素分析（32x32 RGBA 极速扫描：专抓熊猫头、白底文字图、纯色卡通表情、透明贴纸）
        if let thumb = thumbnail, let visual = analyzeVisualFeatures(thumb) {
            if visual.hasTransparentBorder {
                score += 38
                reasons.append("透明贴纸")
            }
            if visual.isWhiteBgGrayscaleMeme {
                score += 35
                reasons.append("白底/黑白熊猫头")
            } else if visual.borderUniformRatio >= 0.72 && maxSide <= 1200 {
                score += 24
                reasons.append("纯色底梗图/文字图")
            }
            if visual.uniqueQuantizedColors <= 18 && maxSide <= 1200 {
                score += 16
                if !reasons.contains(where: { $0.contains("卡通") || $0.contains("熊猫头") }) {
                    reasons.append("卡通/简笔画风格")
                }
            }
        }

        let clamped = max(0, min(100, score))
        let threshold = CleanerSettingsStore.shared.memeScoreThresholdSnapshot
        let isMeme = clamped >= threshold
        let reasonText = reasons.isEmpty ? "疑似表情包" : reasons.prefix(2).joined(separator: " · ")
        return MemeDetectionResult(isMeme: isMeme, score: clamped, reason: reasonText)
    }

    // MARK: - 32x32 视觉特征提取

    private struct VisualFeatures {
        let hasTransparentBorder: Bool
        let isWhiteBgGrayscaleMeme: Bool
        let borderUniformRatio: Double
        let uniqueQuantizedColors: Int
    }

    private static func analyzeVisualFeatures(_ image: UIImage) -> VisualFeatures? {
        guard let cgImage = image.cgImage else { return nil }
        let w = 32
        let h = 32
        var rgba = [UInt8](repeating: 0, count: w * h * 4)

        let colorSpace = CGColorSpaceCreateDeviceRGB()
        let bitmapInfo = CGImageAlphaInfo.premultipliedLast.rawValue | CGBitmapInfo.byteOrder32Big.rawValue
        guard let ctx = CGContext(
            data: &rgba,
            width: w,
            height: h,
            bitsPerComponent: 8,
            bytesPerRow: w * 4,
            space: colorSpace,
            bitmapInfo: bitmapInfo
        ) else {
            return nil
        }

        ctx.interpolationQuality = .low
        ctx.draw(cgImage, in: CGRect(x: 0, y: 0, width: w, height: h))

        let totalPixels = w * h
        var transparentBorderCount = 0
        var borderPixelCount = 0
        var whitePixelCount = 0
        var grayPixelCount = 0
        var borderColorBins: [Int: Int] = [:]
        var allColorBins = Set<Int>()

        for y in 0..<h {
            for x in 0..<w {
                let offset = (y * w + x) * 4
                let r = Int(rgba[offset])
                let g = Int(rgba[offset + 1])
                let b = Int(rgba[offset + 2])
                let a = Int(rgba[offset + 3])

                let isBorder = (x <= 2 || x >= w - 3 || y <= 2 || y >= h - 3)
                if isBorder {
                    borderPixelCount += 1
                    if a < 200 {
                        transparentBorderCount += 1
                    }
                    // 3-bit 每通道粗量化统计边缘主色占比
                    let bin = ((r >> 5) << 6) | ((g >> 5) << 3) | (b >> 5)
                    borderColorBins[bin, default: 0] += 1
                }

                if a >= 200 {
                    let maxC = max(r, max(g, b))
                    let minC = min(r, min(g, b))
                    if r >= 232 && g >= 232 && b >= 232 {
                        whitePixelCount += 1
                    }
                    if maxC - minC <= 22 {
                        grayPixelCount += 1
                    }
                    // 2-bit 每通道量化（最多 64 色），衡量照片色彩丰富度 vs 卡通/文字简洁度
                    let qColor = ((r >> 6) << 4) | ((g >> 6) << 2) | (b >> 6)
                    allColorBins.insert(qColor)
                }
            }
        }

        let hasTransparentBorder = borderPixelCount > 0 && (Double(transparentBorderCount) / Double(borderPixelCount)) >= 0.25
        let whiteRatio = Double(whitePixelCount) / Double(totalPixels)
        let grayRatio = Double(grayPixelCount) / Double(totalPixels)
        let isWhiteBgGrayscaleMeme = (whiteRatio >= 0.35 && grayRatio >= 0.72)

        let maxBorderBinCount = borderColorBins.values.max() ?? 0
        let borderUniformRatio = borderPixelCount > 0 ? Double(maxBorderBinCount) / Double(borderPixelCount) : 0

        return VisualFeatures(
            hasTransparentBorder: hasTransparentBorder,
            isWhiteBgGrayscaleMeme: isWhiteBgGrayscaleMeme,
            borderUniformRatio: borderUniformRatio,
            uniqueQuantizedColors: allColorBins.count
        )
    }
}
