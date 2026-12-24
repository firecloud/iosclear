//
//  CacheFileItem.swift
//  TrollCleaner
//
//  定义单个缓存文件的媒体类型、安全分级、业务分类与元数据结构
//

import Foundation
import SwiftUI

/// 通过文件头魔数与后缀综合探测出的真实媒体类型
enum DetectedMediaKind: String, CaseIterable, Hashable {
    case image = "图片"
    case gif = "动图"
    case video = "视频"
    case audio = "音频"
    case document = "文档"
    case archive = "压缩包"
    case database = "数据库"
    case log = "日志"
    case webCache = "网页/缓存"
    case other = "其他文件"

    /// 是否支持在媒体画廊中生成缩略图并可视预览
    var isVisualMedia: Bool {
        switch self {
        case .image, .gif, .video:
            return true
        default:
            return false
        }
    }

    var systemIcon: String {
        switch self {
        case .image: return "photo"
        case .gif: return "sparkles.rectangle.stack"
        case .video: return "film"
        case .audio: return "waveform"
        case .document: return "doc.text"
        case .archive: return "archivebox"
        case .database: return "cylinder.split.1x2"
        case .log: return "doc.plaintext"
        case .webCache: return "globe"
        case .other: return "doc"
        }
    }

    var badgeColor: Color {
        switch self {
        case .image: return .blue
        case .gif: return .purple
        case .video: return .pink
        case .audio: return .orange
        case .document: return .teal
        case .archive: return .brown
        case .database: return .red
        case .log: return .gray
        case .webCache: return .cyan
        case .other: return .secondary
        }
    }
}

/// 清理安全分级：保护用户核心聊天记录与登录状态
enum SafetyLevel: Int, Comparable, Hashable {
    /// 常规缓存、临时文件、日志、网页缓存：可安全一键清理
    case safe = 0
    /// 聊天图片、视频、表情、朋友圈媒体：建议先在画廊预览再勾选清理
    case reviewMedia = 1
    /// 接收的文档、压缩包、语音：建议确认内容后手动清理
    case caution = 2
    /// 数据库（SQLite）、核心配置（plist）、账号凭证：默认锁定禁止删除
    case protected = 3

    static func < (lhs: SafetyLevel, rhs: SafetyLevel) -> Bool {
        lhs.rawValue < rhs.rawValue
    }

    var title: String {
        switch self {
        case .safe: return "安全可清"
        case .reviewMedia: return "媒体建议预览"
        case .caution: return "文件谨慎清理"
        case .protected: return "核心保护"
        }
    }

    var color: Color {
        switch self {
        case .safe: return .green
        case .reviewMedia: return .blue
        case .caution: return .orange
        case .protected: return .red
        }
    }
}

/// 面向用户的可读业务分类（尤其针对 QQ / TIM / 微信等社交 App 做了语义细化）
enum CacheCategory: String, CaseIterable, Hashable, Identifiable {
    case chatImages = "聊天图片"
    case chatVideos = "聊天视频与短视频"
    case receivedFiles = "接收的文件"
    case voiceMessages = "语音消息"
    case stickersAndAvatars = "表情与头像缓存"
    case miniAppsAndAds = "小程序与开屏广告"
    case socialFeeds = "动态/空间/朋友圈缓存"
    case systemCache = "系统与常规缓存"
    case webAndLogs = "网页与日志缓存"
    case tempFiles = "临时文件"
    case appGroupCache = "扩展与共享缓存"
    case protectedData = "核心数据（已保护）"
    case otherData = "其他数据"

    var id: String { rawValue }

    var systemIcon: String {
        switch self {
        case .chatImages: return "photo.on.rectangle.angled"
        case .chatVideos: return "video.fill"
        case .receivedFiles: return "folder.fill.badge.person.crop"
        case .voiceMessages: return "mic.fill"
        case .stickersAndAvatars: return "face.smiling"
        case .miniAppsAndAds: return "app.badge"
        case .socialFeeds: return "sparkles"
        case .systemCache: return "internaldrive"
        case .webAndLogs: return "globe"
        case .tempFiles: return "clock.arrow.circlepath"
        case .appGroupCache: return "square.stack.3d.up"
        case .protectedData: return "lock.shield.fill"
        case .otherData: return "doc.on.doc"
        }
    }

    var tintColor: Color {
        switch self {
        case .chatImages: return .blue
        case .chatVideos: return .pink
        case .receivedFiles: return .teal
        case .voiceMessages: return .orange
        case .stickersAndAvatars: return .purple
        case .miniAppsAndAds: return .orange
        case .socialFeeds: return .indigo
        case .systemCache: return .green
        case .webAndLogs: return .cyan
        case .tempFiles: return .mint
        case .appGroupCache: return .yellow
        case .protectedData: return .red
        case .otherData: return .gray
        }
    }

    var subtitle: String {
        switch self {
        case .chatImages: return "可先在媒体画廊查看原图，保存重要照片再删"
        case .chatVideos: return "支持直接播放预览，大体积视频最省空间"
        case .receivedFiles: return "聊天中接收的文档、PDF、压缩包等"
        case .voiceMessages: return "历史语音消息缓存（AMR / SILK 等）"
        case .stickersAndAvatars: return "好友头像、群头像、表情包，删后可自动重新加载"
        case .miniAppsAndAds: return "微信小程序离线包、开屏广告视频与热更新缓存，清理安全"
        case .socialFeeds: return "刷朋友圈/QQ空间/看点时留下的图影缓存"
        case .systemCache: return "Library/Caches 目录下的常规可再生缓存"
        case .webAndLogs: return "内置浏览器缓存与运行诊断日志，可放心清理"
        case .tempFiles: return "tmp 临时目录残留，清理安全无副作用"
        case .appGroupCache: return "App Group 共享容器中的组件与推送缓存"
        case .protectedData: return "聊天数据库与账号配置，默认锁定防误删"
        case .otherData: return "未归类的容器文件，请按路径确认后操作"
        }
    }

    /// 展示排序权重
    var sortOrder: Int {
        switch self {
        case .chatImages: return 0
        case .chatVideos: return 1
        case .socialFeeds: return 2
        case .receivedFiles: return 3
        case .stickersAndAvatars: return 4
        case .miniAppsAndAds: return 5
        case .systemCache: return 6
        case .webAndLogs: return 7
        case .tempFiles: return 8
        case .voiceMessages: return 9
        case .appGroupCache: return 10
        case .otherData: return 11
        case .protectedData: return 99
        }
    }
}

/// 扫描出的单个缓存文件条目
struct CacheFileItem: Identifiable, Hashable {
    let id: String
    /// 磁盘绝对路径
    let path: String
    /// 相对于所属容器根目录的路径（用于展示来源目录）
    let relativePath: String
    /// 所属容器标签（如 "主容器" 或 "AppGroup"）
    let containerLabel: String
    /// 文件名
    let fileName: String
    /// 文件字节大小
    let size: Int64
    /// 最后修改时间
    let modificationDate: Date
    /// 探测出的真实媒体类型
    let mediaKind: DetectedMediaKind
    /// 探测出的真实扩展名（例如无后缀 JPG 会推断为 "jpg"，无后缀 MP4 推断为 "mp4"）
    let detectedExtension: String?
    /// 业务语义分类
    let category: CacheCategory
    /// 清理安全分级
    let safetyLevel: SafetyLevel
    /// 可读提示标签（例如 "无后缀图片(JPEG)"、"QQ短视频" 等）
    let hintLabel: String

    var url: URL {
        URL(fileURLWithPath: path)
    }

    /// 是否允许被用户勾选清理
    var isDeletable: Bool {
        safetyLevel != .protected
    }

    /// 友好格式化的文件大小
    var formattedSize: String {
        ByteFormatHelper.string(from: size)
    }

    /// 父目录相对路径
    var parentRelativeDirectory: String {
        let dir = (relativePath as NSString).deletingLastPathComponent
        return dir.isEmpty ? "/" : dir
    }

    func hash(into hasher: inout Hasher) {
        hasher.combine(id)
    }

    static func == (lhs: CacheFileItem, rhs: CacheFileItem) -> Bool {
        lhs.id == rhs.id
    }
}

/// 统一的字节数格式化工具
enum ByteFormatHelper {
    private static let formatter: ByteCountFormatter = {
        let f = ByteCountFormatter()
        f.allowedUnits = [.useBytes, .useKB, .useMB, .useGB]
        f.countStyle = .file
        f.includesUnit = true
        f.isAdaptive = true
        return f
    }()

    static func string(from bytes: Int64) -> String {
        if bytes <= 0 { return "0 B" }
        return formatter.string(fromByteCount: bytes)
    }
}
