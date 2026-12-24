//
//  PhotoQualityAnalyzer.swift
//  TrollCleaner
//
//  相册废片纯本地离线检测引擎（CoreGraphics 灰度矩阵 + 3x3 拉普拉斯方差）：
//  1. 口袋误拍全黑/极暗废片（平均亮度极低且 95% 像素近黑）
//  2. 测光翻车过曝/全白废片（平均亮度极高且细节标准差极低）
//  3. 严重模糊/手抖失焦废片（3x3 拉普拉斯边缘响应方差极低，且排除截图与表情包）
//

import Foundation
import UIKit
import CoreGraphics
import Photos

struct PhotoQualityAssessment {
    let isBadQuality: Bool
    let reason: String
}

enum PhotoQualityAnalyzer {
    /// 评估系统相册照片是否为全黑/过曝/严重模糊废片
    static func evaluate(asset: PHAsset, thumbnail: UIImage?, isMeme: Bool) -> PhotoQualityAssessment {
        // 仅分析普通实拍照片，排除视频、截图、连拍、表情包
        guard asset.mediaType == .image,
              !asset.mediaSubtypes.contains(.photoScreenshot),
              !isMeme,
              let thumb = thumbnail,
              let cgImage = thumb.cgImage else {
            return PhotoQualityAssessment(isBadQuality: false, reason: "")
        }

        // 小分辨率非相机图不做模糊误判（避免误把网图当手抖）
        let maxDim = max(asset.pixelWidth, asset.pixelHeight)
        let isLikelyCameraPhoto = (maxDim >= 1200)

        let w = 48
        let h = 48
        var gray = [UInt8](repeating: 0, count: w * h)
        let colorSpace = CGColorSpaceCreateDeviceGray()
        guard let ctx = CGContext(
            data: &gray,
            width: w,
            height: h,
            bitsPerComponent: 8,
            bytesPerRow: w,
            space: colorSpace,
            bitmapInfo: CGImageAlphaInfo.none.rawValue
        ) else {
            return PhotoQualityAssessment(isBadQuality: false, reason: "")
        }

        ctx.interpolationQuality = .low
        ctx.draw(cgImage, in: CGRect(x: 0, y: 0, width: w, height: h))

        let count = w * h
        var sum: Double = 0
        var darkCount = 0
        var brightCount = 0

        for i in 0..<count {
            let v = Double(gray[i])
            sum += v
            if gray[i] <= 26 { darkCount += 1 }
            if gray[i] >= 242 { brightCount += 1 }
        }

        let mean = sum / Double(count)
        var varSum: Double = 0
        for i in 0..<count {
            let d = Double(gray[i]) - mean
            varSum += d * d
        }
        let stdDev = sqrt(varSum / Double(count))

        // 1. 口袋误拍全黑 / 极暗废片
        let darkRatio = Double(darkCount) / Double(count)
        if mean < 18.0 && darkRatio >= 0.90 && stdDev < 18.0 {
            return PhotoQualityAssessment(isBadQuality: true, reason: "全黑/过暗废片")
        }

        // 2. 过曝全白废片（仅针对高像素相机照片）
        let brightRatio = Double(brightCount) / Double(count)
        if isLikelyCameraPhoto && mean > 244.0 && brightRatio >= 0.92 && stdDev < 14.0 {
            return PhotoQualityAssessment(isBadQuality: true, reason: "过曝全白废片")
        }

        // 3. 3x3 拉普拉斯方差检测严重模糊 / 手抖失焦废片（仅针对实拍高像素照片）
        if isLikelyCameraPhoto && stdDev > 8.0 {
            var lapValues: [Double] = []
            lapValues.reserveCapacity((w - 2) * (h - 2))
            var lapSum: Double = 0

            for y in 1..<(h - 1) {
                let row = y * w
                for x in 1..<(w - 1) {
                    let center = Double(gray[row + x])
                    let up = Double(gray[row - w + x])
                    let down = Double(gray[row + w + x])
                    let left = Double(gray[row + x - 1])
                    let right = Double(gray[row + x + 1])
                    let lap = up + down + left + right - 4.0 * center
                    lapValues.append(lap)
                    lapSum += lap
                }
            }

            let lapCount = Double(lapValues.count)
            let lapMean = lapSum / lapCount
            var lapVarSum: Double = 0
            for v in lapValues {
                let d = v - lapMean
                lapVarSum += d * d
            }
            let lapVariance = lapVarSum / lapCount

            // 在 48x48 缩略图尺度下，清晰照片拉普拉斯方差通常 > 180；严重虚焦/纯糊片 < 28
            if lapVariance < 28.0 {
                return PhotoQualityAssessment(isBadQuality: true, reason: "疑似模糊/手抖废片")
            }
        }

        return PhotoQualityAssessment(isBadQuality: false, reason: "")
    }
}
