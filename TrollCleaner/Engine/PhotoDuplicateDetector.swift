//
//  PhotoDuplicateDetector.swift
//  TrollCleaner
//
//  高性能原生重复图片与重复视频检测算法引擎：
//  1. 图片去重：计算 9x8 灰度图 64-bit dHash（差分感知哈希）+ 4x16-bit Multi-Index 分桶索引，
//     在数万张图片下仍接近 O(N) 级快速聚类，精准发现完全相同图片、重复保存图及相似连拍图。
//  2. 视频去重：按时长 0.5 秒分桶预筛 + 精确文件大小/分辨率匹配（完全重复）+ 封面关键帧 dHash 视觉比对（微信转发压缩重复视频）。
//

import Foundation
import UIKit
import CoreGraphics

enum PhotoDuplicateDetector {

    /// 计算 UIImage 的 64-bit 差分感知哈希（dHash）
    /// 将图像缩放到 9x8 灰度矩阵，每行比较相邻两列亮度产生 8 bit，共 8x8 = 64 bit
    static func computeDHash(for image: UIImage) -> UInt64? {
        guard let cgImage = image.cgImage else { return nil }
        let width = 9
        let height = 8
        var pixels = [UInt8](repeating: 0, count: width * height)

        let colorSpace = CGColorSpaceCreateDeviceGray()
        guard let ctx = CGContext(
            data: &pixels,
            width: width,
            height: height,
            bitsPerComponent: 8,
            bytesPerRow: width,
            space: colorSpace,
            bitmapInfo: CGImageAlphaInfo.none.rawValue
        ) else {
            return nil
        }

        ctx.interpolationQuality = .low
        ctx.draw(cgImage, in: CGRect(x: 0, y: 0, width: width, height: height))

        var hash: UInt64 = 0
        var bitIndex: UInt64 = 0
        for row in 0..<height {
            let rowOffset = row * width
            for col in 0..<(width - 1) {
                if pixels[rowOffset + col] > pixels[rowOffset + col + 1] {
                    hash |= (1 << bitIndex)
                }
                bitIndex += 1
            }
        }
        return hash
    }

    /// 计算两个 64-bit dHash 的汉明距离（不同位数）
    @inline(__always)
    static func hammingDistance(_ a: UInt64, _ b: UInt64) -> Int {
        (a ^ b).nonzeroBitCount
    }

    // MARK: - 重复图片高速聚类（Multi-Index 4段16-bit鸽巢索引）

    struct HashedPhoto {
        let item: PhotoAssetItem
        let hash: UInt64
        let aspectRatio: Double
    }

    /// 对全部已计算哈希的图片执行高速重复/相似分组
    /// 原理：将 64-bit 切分为 4 个 16-bit 桶；若两张图汉明距离 <= 3，必至少有一个 16-bit 桶完全一致；
    /// 若阈值放宽到 5~8，同时补充「同尺寸+同文件大小」及「相邻时间窗口（15秒内连拍）」候选比对，做到既快又不漏！
    static func clusterDuplicateImages(
        _ entries: [HashedPhoto],
        maxHammingDistance: Int
    ) -> [DuplicateMediaGroup] {
        let n = entries.count
        guard n >= 2 else { return [] }

        // 并查集（Union-Find）
        var parent = Array(0..<n)
        func find(_ x: Int) -> Int {
            var r = x
            while parent[r] != r {
                parent[r] = parent[parent[r]]
                r = parent[r]
            }
            return r
        }
        func union(_ a: Int, _ b: Int) {
            let ra = find(a)
            let rb = find(b)
            if ra != rb { parent[ra] = rb }
        }

        // 记录是否严格完全匹配（用于分组标记「完全重复」vs「高度相似」）
        var exactLinked = Set<Int>()

        // 1. 4 段 16-bit Multi-Index 桶索引
        var buckets: [[UInt16: [Int]]] = Array(repeating: [:], count: 4)
        for idx in 0..<n {
            let h = entries[idx].hash
            let p0 = UInt16(truncatingIfNeeded: h)
            let p1 = UInt16(truncatingIfNeeded: h >> 16)
            let p2 = UInt16(truncatingIfNeeded: h >> 32)
            let p3 = UInt16(truncatingIfNeeded: h >> 48)
            buckets[0][p0, default: []].append(idx)
            buckets[1][p1, default: []].append(idx)
            buckets[2][p2, default: []].append(idx)
            buckets[3][p3, default: []].append(idx)
        }

        for b in 0..<4 {
            for (_, indices) in buckets[b] where indices.count >= 2 {
                // 防止全白/全黑纯色图导致超大桶拖慢，单桶超过 120 项时仅按严格完全匹配 + 相邻比对
                if indices.count > 120 {
                    var exactMap: [UInt64: [Int]] = [:]
                    for i in indices {
                        exactMap[entries[i].hash, default: []].append(i)
                    }
                    for (_, sameHashList) in exactMap where sameHashList.count >= 2 {
                        let first = sameHashList[0]
                        for k in 1..<sameHashList.count {
                            let cur = sameHashList[k]
                            if abs(entries[first].aspectRatio - entries[cur].aspectRatio) < 0.08 {
                                union(first, cur)
                                exactLinked.insert(first)
                                exactLinked.insert(cur)
                            }
                        }
                    }
                    continue
                }

                for i in 0..<indices.count {
                    let idxA = indices[i]
                    let a = entries[idxA]
                    for j in (i + 1)..<indices.count {
                        let idxB = indices[j]
                        if find(idxA) == find(idxB) { continue }
                        let bEntry = entries[idxB]

                        // 宽高比差异过大直接跳过（避免横图误判为竖图）
                        if abs(a.aspectRatio - bEntry.aspectRatio) > 0.12 { continue }

                        let dist = hammingDistance(a.hash, bEntry.hash)
                        if dist <= maxHammingDistance {
                            union(idxA, idxB)
                            if dist == 0 || (a.item.fileSize > 0 && a.item.fileSize == bEntry.item.fileSize && a.item.pixelWidth == bEntry.item.pixelWidth) {
                                exactLinked.insert(idxA)
                                exactLinked.insert(idxB)
                            }
                        }
                    }
                }
            }
        }

        // 2. 补充按拍摄时间窗口（12 秒内连拍相似照片）扫描，捕获哈希略超分桶但肉眼高度相似的连拍
        if maxHammingDistance >= 4 {
            let sortedByTime = (0..<n).sorted { entries[$0].item.creationDate < entries[$1].item.creationDate }
            for i in 0..<n {
                let idxA = sortedByTime[i]
                let a = entries[idxA]
                var j = i + 1
                while j < n {
                    let idxB = sortedByTime[j]
                    let bEntry = entries[idxB]
                    let dt = abs(bEntry.item.creationDate.timeIntervalSince(a.item.creationDate))
                    if dt > 12.0 { break }
                    if find(idxA) != find(idxB) && abs(a.aspectRatio - bEntry.aspectRatio) <= 0.12 {
                        let dist = hammingDistance(a.hash, bEntry.hash)
                        if dist <= maxHammingDistance {
                            union(idxA, idxB)
                        }
                    }
                    j += 1
                }
            }
        }

        // 3. 聚合输出有效重复分组（成员 >= 2）
        var groupsMap: [Int: [Int]] = [:]
        for i in 0..<n {
            groupsMap[find(i), default: []].append(i)
        }

        var results: [DuplicateMediaGroup] = []
        for (root, memberIndices) in groupsMap where memberIndices.count >= 2 {
            // 按画质最佳排序（高分辨率 > 大体积 > 最早创建）
            let sortedMembers = memberIndices.map { entries[$0].item }.sorted { lhs, rhs in
                if lhs.qualityScore != rhs.qualityScore {
                    return lhs.qualityScore > rhs.qualityScore
                }
                return lhs.creationDate < rhs.creationDate
            }
            guard let best = sortedMembers.first else { continue }
            let isExact = memberIndices.allSatisfy { exactLinked.contains($0) }
            results.append(DuplicateMediaGroup(
                id: "img_dup_\(root)_\(best.id)",
                isVideo: false,
                matchKind: isExact ? .exact : .similar,
                items: sortedMembers,
                recommendedKeepId: best.id
            ))
        }

        // 按可释放空间从大到小排序，让用户最先看到最省空间的重复组
        return results.sorted { $0.reclaimableBytes > $1.reclaimableBytes }
    }

    // MARK: - 重复视频双特征聚类（时长分桶 + 精确大小/封面 dHash）

    struct HashedVideo {
        let item: PhotoAssetItem
        let posterHash: UInt64?
    }

    static func clusterDuplicateVideos(
        _ entries: [HashedVideo],
        maxHammingDistance: Int
    ) -> [DuplicateMediaGroup] {
        let n = entries.count
        guard n >= 2 else { return [] }

        var parent = Array(0..<n)
        func find(_ x: Int) -> Int {
            var r = x
            while parent[r] != r {
                parent[r] = parent[parent[r]]
                r = parent[r]
            }
            return r
        }
        func union(_ a: Int, _ b: Int) {
            let ra = find(a)
            let rb = find(b)
            if ra != rb { parent[ra] = rb }
        }

        var exactLinked = Set<Int>()

        // 按时长排序，双指针滑动窗口（仅比对时长差 <= 1.2 秒的视频）
        let sortedIndices = (0..<n).sorted { entries[$0].item.duration < entries[$1].item.duration }

        for i in 0..<n {
            let idxA = sortedIndices[i]
            let a = entries[idxA]
            var j = i + 1
            while j < n {
                let idxB = sortedIndices[j]
                let b = entries[idxB]
                if b.item.duration - a.item.duration > 1.2 {
                    break
                }

                if find(idxA) != find(idxB) {
                    let durationClose = abs(a.item.duration - b.item.duration) <= 0.35
                    let exactSizeAndRes = a.item.fileSize > 0 &&
                        a.item.fileSize == b.item.fileSize &&
                        a.item.pixelWidth == b.item.pixelWidth &&
                        a.item.pixelHeight == b.item.pixelHeight

                    if durationClose && exactSizeAndRes {
                        union(idxA, idxB)
                        exactLinked.insert(idxA)
                        exactLinked.insert(idxB)
                    } else if let ha = a.posterHash, let hb = b.posterHash {
                        let dist = hammingDistance(ha, hb)
                        if dist <= maxHammingDistance {
                            union(idxA, idxB)
                            if dist == 0 && durationClose {
                                exactLinked.insert(idxA)
                                exactLinked.insert(idxB)
                            }
                        }
                    }
                }
                j += 1
            }
        }

        var groupsMap: [Int: [Int]] = [:]
        for i in 0..<n {
            groupsMap[find(i), default: []].append(i)
        }

        var results: [DuplicateMediaGroup] = []
        for (root, memberIndices) in groupsMap where memberIndices.count >= 2 {
            // 优先保留画质/体积最高的原版视频
            let sortedMembers = memberIndices.map { entries[$0].item }.sorted { lhs, rhs in
                if lhs.qualityScore != rhs.qualityScore {
                    return lhs.qualityScore > rhs.qualityScore
                }
                return lhs.creationDate < rhs.creationDate
            }
            guard let best = sortedMembers.first else { continue }
            let isExact = memberIndices.allSatisfy { exactLinked.contains($0) }
            results.append(DuplicateMediaGroup(
                id: "vid_dup_\(root)_\(best.id)",
                isVideo: true,
                matchKind: isExact ? .exact : .similar,
                items: sortedMembers,
                recommendedKeepId: best.id
            ))
        }

        return results.sorted { $0.reclaimableBytes > $1.reclaimableBytes }
    }
}
