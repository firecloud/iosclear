//
//  MultiAccountAnalyzer.swift
//  TrollCleaner
//
//  微信 / QQ / TIM 多账号分开统计与“历史死号”识别引擎：
//  - QQ / TIM：识别 Documents/<纯数字QQ号> 与 nt_qq 账号子目录
//  - 微信：识别 Documents/<32位MD5账号哈希>（区分 000000... 登录前公共目录）
//  - 计算每个账号总占用、可清理媒体占用、最后活跃时间与未活跃天数，快速发现历史废弃小号
//

import Foundation

struct AppAccountBucket: Identifiable {
    let id: String              // 账号目录名
    let displayTitle: String    // 如 "QQ号 123456789" / "微信账号 #1 (a3f9...8c21)"
    let subtitle: String        // 活跃状态与闲置天数说明
    let isLikelyInactive: Bool  // 超过 90 天无更新标记为疑似历史死号/小号
    let totalSize: Int64
    let cleanableSize: Int64
    let visualMediaCount: Int
    let lastActiveDate: Date
    let allItems: [CacheFileItem]
    let cleanableItems: [CacheFileItem]
}

enum MultiAccountAnalyzer {
    /// 从深度扫描结果中提取 QQ / TIM / 微信的各个独立账号数据桶
    static func analyzeAccounts(for result: AppDeepScanResult) -> [AppAccountBucket] {
        let profile = result.app.profile
        guard profile == .qq || profile == .tim || profile == .wechat else { return [] }

        var groupedByAccount: [String: [CacheFileItem]] = [:]

        for item in result.allFiles {
            guard item.containerLabel == "主容器" else { continue }
            let components = item.relativePath.split(separator: "/").map(String.init)
            guard components.count >= 2 else { continue }

            // 检查 Documents/<AccountID>/...
            if components[0].caseInsensitiveCompare("Documents") == .orderedSame {
                let candidate = components[1]
                if profile == .qq || profile == .tim {
                    if isNumericQQAccount(candidate) {
                        groupedByAccount[candidate, default: []].append(item)
                    } else if candidate.lowercased() == "nt_qq" && components.count >= 3 && isNumericQQAccount(components[2]) {
                        groupedByAccount[components[2], default: []].append(item)
                    }
                } else if profile == .wechat {
                    if isWeChatHashAccount(candidate) {
                        groupedByAccount[candidate, default: []].append(item)
                    }
                }
            }
        }

        let now = Date()
        let dateFmt = DateFormatter()
        dateFmt.dateFormat = "yyyy-MM-dd"

        // 按总占用降序，给微信哈希账号分配直观编号
        let sortedKeys = groupedByAccount.keys.sorted { k1, k2 in
            let s1 = groupedByAccount[k1]?.reduce(Int64(0)) { $0 + $1.size } ?? 0
            let s2 = groupedByAccount[k2]?.reduce(Int64(0)) { $0 + $1.size } ?? 0
            return s1 > s2
        }

        var buckets: [AppAccountBucket] = []
        var wxIndex = 1

        for key in sortedKeys {
            guard let items = groupedByAccount[key], !items.isEmpty else { continue }
            let total = items.reduce(Int64(0)) { $0 + $1.size }
            let cleanables = items.filter { $0.isDeletable && !WhitelistStore.shared.isProtected($0.path) }
            let cleanSize = cleanables.reduce(Int64(0)) { $0 + $1.size }
            let mediaCount = cleanables.filter { $0.mediaKind.isVisualMedia }.count
            let latestDate = items.map { $0.modificationDate }.max() ?? Date.distantPast
            let inactiveDays = max(0, Int(now.timeIntervalSince(latestDate) / 86400))
            let isZeroWeChat = (key == "00000000000000000000000000000000")
            let inactiveThreshold = CleanerSettingsStore.shared.inactiveAccountDaysSnapshot
            let isInactive = !isZeroWeChat && inactiveDays >= inactiveThreshold

            let title: String
            if profile == .qq || profile == .tim {
                title = "QQ 账号 \(key)"
            } else if isZeroWeChat {
                title = "微信公共/未登录目录"
            } else {
                let prefix = String(key.prefix(6))
                let suffix = String(key.suffix(4))
                title = "微信账号 #\(wxIndex) (\(prefix)…\(suffix))"
                wxIndex += 1
            }

            let dateStr = latestDate == Date.distantPast ? "未知" : dateFmt.string(from: latestDate)
            let sub: String
            if isZeroWeChat {
                sub = "登录前缓存与公共配置 · 含 \(mediaCount) 个媒体"
            } else if isInactive {
                sub = "最后活跃 \(dateStr)（已闲置 \(inactiveDays) 天，疑似旧号）· 含 \(mediaCount) 个图/视频"
            } else {
                sub = "最后活跃 \(dateStr) · 含 \(mediaCount) 个图/视频"
            }

            buckets.append(AppAccountBucket(
                id: key,
                displayTitle: title,
                subtitle: sub,
                isLikelyInactive: isInactive,
                totalSize: total,
                cleanableSize: cleanSize,
                visualMediaCount: mediaCount,
                lastActiveDate: latestDate,
                allItems: items,
                cleanableItems: cleanables
            ))
        }

        return buckets
    }

    private static func isNumericQQAccount(_ s: String) -> Bool {
        guard s.count >= 5 && s.count <= 13 else { return false }
        return s.allSatisfy { $0.isNumber }
    }

    private static func isWeChatHashAccount(_ s: String) -> Bool {
        guard s.count == 32 else { return false }
        return s.allSatisfy { $0.isHexDigit }
    }
}
