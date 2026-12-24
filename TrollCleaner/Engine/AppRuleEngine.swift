//
//  AppRuleEngine.swift
//  TrollCleaner
//
//  专属规则引擎：结合 App 类型（QQ / TIM / 微信 / 通用 App）、相对目录路径与魔数探测结果，
//  输出可读的业务分类、安全分级与提示文案，同时严格保护核心数据库与登录配置不被误删。
//

import Foundation

struct ClassificationOutput {
    let category: CacheCategory
    let safetyLevel: SafetyLevel
    let hintLabel: String
}

enum AppRuleEngine {
    /// 判定单个文件的业务分类与安全等级
    static func classify(
        profile: KnownAppProfile,
        containerLabel: String,
        relativePath: String,
        fileName: String,
        magic: MagicDetectionResult
    ) -> ClassificationOutput {
        let lowerPath = relativePath.lowercased()
        let lowerName = fileName.lowercased()
        let isAppGroup = containerLabel.hasPrefix("共享组")

        // ========== 第一优先级：核心数据硬保护（防止聊天记录损坏或退出登录） ==========
        if isCoreProtectedFile(profile: profile, lowerPath: lowerPath, lowerName: lowerName, magic: magic) {
            return ClassificationOutput(
                category: .protectedData,
                safetyLevel: .protected,
                hintLabel: "核心保护 · \(magic.formatDescription)"
            )
        }

        // ========== 第二优先级：QQ / TIM 专属精细识别 ==========
        if profile == .qq || profile == .tim {
            if let qqResult = classifyQQ(lowerPath: lowerPath, lowerName: lowerName, isAppGroup: isAppGroup, magic: magic) {
                return qqResult
            }
        }

        // ========== 第三优先级：微信专属精细识别 ==========
        if profile == .wechat {
            if let wxResult = classifyWeChat(lowerPath: lowerPath, lowerName: lowerName, isAppGroup: isAppGroup, magic: magic) {
                return wxResult
            }
        }

        // ========== 第四优先级：通用规则（适用所有 App 及抖音/B站/小红书/Telegram 等） ==========
        return classifyGeneric(lowerPath: lowerPath, lowerName: lowerName, isAppGroup: isAppGroup, magic: magic)
    }

    // MARK: - 核心保护判断

    private static func isCoreProtectedFile(
        profile: KnownAppProfile,
        lowerPath: String,
        lowerName: String,
        magic: MagicDetectionResult
    ) -> Bool {
        // 1. 位于 Library/Preferences 下的 plist 配置一律保护（登录态、开关设置）
        if lowerPath.hasPrefix("library/preferences/") {
            return true
        }
        // 2. 非 Caches/tmp 目录中的 SQLite 数据库一律保护（QQ.db / nt_msg.db / MM.sqlite 等聊天库）
        let inDispensableCacheDir = lowerPath.hasPrefix("library/caches/") || lowerPath.hasPrefix("tmp/")
        if magic.kind == .database && !inDispensableCacheDir {
            return true
        }
        // 3. QQ / 微信关键索引与账号目录核心文件
        if profile == .qq || profile == .tim {
            let protectedKeywords = ["qq.db", "nt_msg", "fts", "account", "login", "wtlogin", "keychain", "mmkv", "guid"]
            if !inDispensableCacheDir && protectedKeywords.contains(where: { lowerName.contains($0) }) {
                return true
            }
        }
        if profile == .wechat {
            let protectedKeywords = ["mm.sqlite", "wcdb", "mmkv", "logininfo", "session", "contact.db", "fts"]
            if !inDispensableCacheDir && protectedKeywords.contains(where: { lowerName.contains($0) }) {
                return true
            }
        }
        return false
    }

    // MARK: - QQ / TIM 专属目录规则

    private static func classifyQQ(
        lowerPath: String,
        lowerName: String,
        isAppGroup: Bool,
        magic: MagicDetectionResult
    ) -> ClassificationOutput? {
        let prefixTag = magic.detectedByMagic ? "识别为 \(magic.formatDescription)" : magic.formatDescription

        // 聊天图片（覆盖旧版 QQ 与新版 NTQQ 的 nt_data/Pic、Image、ChatImg、Thumb 等目录）
        if lowerPath.contains("/nt_data/pic/") || lowerPath.contains("/image/") ||
            lowerPath.contains("/chatimg/") || lowerPath.contains("/richmedia/image") ||
            lowerPath.contains("/image_original/") || lowerPath.contains("/image_big/") ||
            lowerPath.contains("/image_thumbnail/") || lowerPath.contains("/pic/") {
            if magic.kind == .video {
                return ClassificationOutput(category: .chatVideos, safetyLevel: .reviewMedia, hintLabel: "QQ 聊天视频 · \(prefixTag)")
            }
            if magic.kind == .image || magic.kind == .gif {
                let sub = lowerPath.contains("ori") ? "QQ 原图" : (lowerPath.contains("thumb") ? "QQ 缩略图" : "QQ 聊天图片")
                return ClassificationOutput(category: .chatImages, safetyLevel: .reviewMedia, hintLabel: "\(sub) · \(prefixTag)")
            }
        }

        // 聊天视频 & 短视频（shortvideo / nt_data/Video / video）
        if lowerPath.contains("/nt_data/video/") || lowerPath.contains("/shortvideo/") ||
            lowerPath.contains("/video/") || lowerPath.contains("/svideo/") {
            if magic.kind == .video {
                return ClassificationOutput(category: .chatVideos, safetyLevel: .reviewMedia, hintLabel: "QQ 聊天视频 · \(prefixTag)")
            }
            if magic.kind == .image || magic.kind == .gif {
                return ClassificationOutput(category: .chatImages, safetyLevel: .reviewMedia, hintLabel: "QQ 视频封面 · \(prefixTag)")
            }
        }

        // QQ 接收文件（FileRecv / nt_data/File / Documents/Inbox）
        if lowerPath.contains("/filerecv/") || lowerPath.contains("/nt_data/file/") ||
            lowerPath.contains("/file_recv/") || lowerPath.contains("/documents/inbox/") {
            if magic.kind.isVisualMedia {
                return ClassificationOutput(
                    category: magic.kind == .video ? .chatVideos : .chatImages,
                    safetyLevel: .reviewMedia,
                    hintLabel: "QQ 接收媒体 · \(prefixTag)"
                )
            }
            return ClassificationOutput(category: .receivedFiles, safetyLevel: .caution, hintLabel: "QQ 接收文件 · \(prefixTag)")
        }

        // 语音消息（ptt / nt_data/Ptt / audio）
        if lowerPath.contains("/ptt/") || lowerPath.contains("/nt_data/ptt/") || magic.kind == .audio {
            return ClassificationOutput(category: .voiceMessages, safetyLevel: .caution, hintLabel: "QQ 语音 · \(prefixTag)")
        }

        // 表情包与头像（emoji / gif / marketface / avatar / head）
        if lowerPath.contains("/emoji/") || lowerPath.contains("/marketface/") ||
            lowerPath.contains("/avatar/") || lowerPath.contains("/head/") ||
            lowerPath.contains("/nt_data/emoji/") || magic.kind == .gif {
            return ClassificationOutput(category: .stickersAndAvatars, safetyLevel: .safe, hintLabel: "QQ 表情/头像 · \(prefixTag)")
        }

        // QQ 小程序 / 厘米秀 / 开屏广告缓存
        if lowerPath.contains("miniapp") || lowerPath.contains("cmshow") ||
            lowerPath.contains("splash") || lowerPath.contains("launchad") || lowerPath.contains("adcache") {
            return ClassificationOutput(category: .miniAppsAndAds, safetyLevel: .safe, hintLabel: "QQ 小程序/广告缓存 · \(prefixTag)")
        }

        // QQ 空间 / 频道 / 小世界动态缓存
        if lowerPath.contains("qzone") || lowerPath.contains("qcircle") ||
            lowerPath.contains("guild") || lowerPath.contains("kandian") {
            let level: SafetyLevel = magic.kind.isVisualMedia ? .reviewMedia : .safe
            return ClassificationOutput(category: .socialFeeds, safetyLevel: level, hintLabel: "QQ 动态/频道缓存 · \(prefixTag)")
        }

        // 如果未命中特定目录名，但魔数直接穿透发现了图片或视频，依然归入对应聊天媒体方便预览！
        if magic.kind == .video {
            return ClassificationOutput(category: .chatVideos, safetyLevel: .reviewMedia, hintLabel: "QQ 缓存视频 · \(prefixTag)")
        }
        if magic.kind == .image {
            let level: SafetyLevel = lowerPath.hasPrefix("library/caches/") ? .reviewMedia : .reviewMedia
            return ClassificationOutput(category: .chatImages, safetyLevel: level, hintLabel: "QQ 缓存图片 · \(prefixTag)")
        }

        return isAppGroup ? ClassificationOutput(category: .appGroupCache, safetyLevel: .safe, hintLabel: "QQ 共享组缓存 · \(prefixTag)") : nil
    }

    // MARK: - 微信专属目录规则

    private static func classifyWeChat(
        lowerPath: String,
        lowerName: String,
        isAppGroup: Bool,
        magic: MagicDetectionResult
    ) -> ClassificationOutput? {
        let prefixTag = magic.detectedByMagic ? "识别为 \(magic.formatDescription)" : magic.formatDescription

        // 微信聊天图片（/Img/）
        if lowerPath.contains("/img/") && (magic.kind == .image || magic.kind == .gif) {
            return ClassificationOutput(category: .chatImages, safetyLevel: .reviewMedia, hintLabel: "微信聊天图片 · \(prefixTag)")
        }

        // 微信聊天视频（/Video/）
        if lowerPath.contains("/video/") {
            if magic.kind == .video {
                return ClassificationOutput(category: .chatVideos, safetyLevel: .reviewMedia, hintLabel: "微信聊天视频 · \(prefixTag)")
            }
            if magic.kind == .image {
                return ClassificationOutput(category: .chatImages, safetyLevel: .reviewMedia, hintLabel: "微信视频封面 · \(prefixTag)")
            }
        }

        // 微信小程序离线包与缓存（AppBrand / WAApp / wxa / 开屏广告）
        if lowerPath.contains("appbrand") || lowerPath.contains("/waapp") ||
            lowerPath.contains("wxapkg") || lowerPath.contains("splashad") || lowerPath.contains("/ad/") {
            return ClassificationOutput(category: .miniAppsAndAds, safetyLevel: .safe, hintLabel: "微信小程序/广告包 · \(prefixTag)")
        }

        // 微信朋友圈 / 视频号缓存（/Sns/ /Finder/ /wc/）
        if lowerPath.contains("/sns/") || lowerPath.contains("/finder/") || lowerPath.contains("/wc/") {
            let level: SafetyLevel = magic.kind.isVisualMedia ? .reviewMedia : .safe
            return ClassificationOutput(category: .socialFeeds, safetyLevel: level, hintLabel: "朋友圈/视频号缓存 · \(prefixTag)")
        }

        // 微信接收文件（/OpenData/）
        if lowerPath.contains("/opendata/") {
            return ClassificationOutput(category: .receivedFiles, safetyLevel: .caution, hintLabel: "微信接收文件 · \(prefixTag)")
        }

        // 微信语音（/Audio/）
        if lowerPath.contains("/audio/") || magic.kind == .audio {
            return ClassificationOutput(category: .voiceMessages, safetyLevel: .caution, hintLabel: "微信语音 · \(prefixTag)")
        }

        // 微信表情与头像（/Emoticon/ /HeadImg/ /Avatar/）
        if lowerPath.contains("/emoticon/") || lowerPath.contains("/headimg/") || lowerPath.contains("/avatar/") || magic.kind == .gif {
            return ClassificationOutput(category: .stickersAndAvatars, safetyLevel: .safe, hintLabel: "微信表情/头像 · \(prefixTag)")
        }

        if magic.kind == .video {
            return ClassificationOutput(category: .chatVideos, safetyLevel: .reviewMedia, hintLabel: "微信缓存视频 · \(prefixTag)")
        }
        if magic.kind == .image {
            return ClassificationOutput(category: .chatImages, safetyLevel: .reviewMedia, hintLabel: "微信缓存图片 · \(prefixTag)")
        }

        return isAppGroup ? ClassificationOutput(category: .appGroupCache, safetyLevel: .safe, hintLabel: "微信共享组缓存 · \(prefixTag)") : nil
    }

    // MARK: - 通用规则

    private static func classifyGeneric(
        lowerPath: String,
        lowerName: String,
        isAppGroup: Bool,
        magic: MagicDetectionResult
    ) -> ClassificationOutput {
        let desc = magic.formatDescription

        // 开屏广告、小程序、热更新包（抖音/B站/淘宝/小红书/微博等通用命中）
        if lowerPath.contains("splashad") || lowerPath.contains("launchad") ||
            lowerPath.contains("adcache") || lowerPath.contains("ttad") ||
            lowerPath.contains("miniapp") || lowerPath.contains("appbrand") ||
            lowerPath.contains("bundle_cache") || lowerPath.contains("/ads/") {
            return ClassificationOutput(category: .miniAppsAndAds, safetyLevel: .safe, hintLabel: "开屏广告/小程序缓存 · \(desc)")
        }

        // tmp 临时目录
        if lowerPath.hasPrefix("tmp/") {
            return ClassificationOutput(
                category: magic.kind.isVisualMedia ? (magic.kind == .video ? .chatVideos : .chatImages) : .tempFiles,
                safetyLevel: .safe,
                hintLabel: "临时文件 · \(desc)"
            )
        }

        // 网页缓存与日志
        if lowerPath.contains("webkit") || lowerPath.contains("cookies") ||
            lowerPath.contains("/logs/") || lowerPath.contains("/log/") ||
            magic.kind == .log || magic.kind == .webCache {
            return ClassificationOutput(category: .webAndLogs, safetyLevel: .safe, hintLabel: "网页/日志 · \(desc)")
        }

        // 视觉媒体统一归入图片/视频分类，方便在画廊里一目了然查看！
        if magic.kind == .video {
            return ClassificationOutput(category: .chatVideos, safetyLevel: .reviewMedia, hintLabel: "缓存视频 · \(desc)")
        }
        if magic.kind == .gif {
            return ClassificationOutput(category: .stickersAndAvatars, safetyLevel: .reviewMedia, hintLabel: "动图 · \(desc)")
        }
        if magic.kind == .image {
            return ClassificationOutput(category: .chatImages, safetyLevel: .reviewMedia, hintLabel: "缓存图片 · \(desc)")
        }

        // 文档与压缩包
        if magic.kind == .document || magic.kind == .archive {
            return ClassificationOutput(category: .receivedFiles, safetyLevel: .caution, hintLabel: "文件 · \(desc)")
        }

        // 音频
        if magic.kind == .audio {
            return ClassificationOutput(category: .voiceMessages, safetyLevel: .caution, hintLabel: "音频 · \(desc)")
        }

        // Library/Caches 与 SplashBoard 常规缓存
        if lowerPath.hasPrefix("library/caches/") || lowerPath.hasPrefix("library/splashboard/") {
            return ClassificationOutput(category: .systemCache, safetyLevel: .safe, hintLabel: "系统缓存 · \(desc)")
        }

        // AppGroup 共享缓存
        if isAppGroup {
            return ClassificationOutput(category: .appGroupCache, safetyLevel: .safe, hintLabel: "扩展共享缓存 · \(desc)")
        }

        return ClassificationOutput(category: .otherData, safetyLevel: .caution, hintLabel: desc)
    }
}
