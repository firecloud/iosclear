//
//  PhotoCleanerModels.swift
//  TrollCleaner
//
//  系统相册分类清理与重复图片/视频去重的数据模型定义
//

import Foundation
import SwiftUI
import Photos

/// 相册清理分类类型
enum PhotoCategoryType: String, CaseIterable, Identifiable, Hashable {
    case memes = "疑似表情包/斗图"
    case badQuality = "模糊与全黑废片"
    case largeVideos = "超大视频 (≥50MB)"
    case allVideos = "全部视频"
    case screenshots = "屏幕截图"
    case screenRecordings = "屏幕录制"
    case livePhotos = "实况照片 (Live)"
    case bursts = "连拍照片"
    case selfies = "自拍照片"
    case portraits = "人像照片"
    case allPhotos = "全部图片"

    var id: String { rawValue }

    var systemIcon: String {
        switch self {
        case .memes: return "face.smiling.fill"
        case .badQuality: return "eye.slash.fill"
        case .largeVideos: return "flame.fill"
        case .allVideos: return "film.fill"
        case .screenshots: return "camera.viewfinder"
        case .screenRecordings: return "record.circle.fill"
        case .livePhotos: return "livephoto"
        case .bursts: return "square.stack.3d.down.right.fill"
        case .selfies: return "person.crop.square.fill"
        case .portraits: return "camera.aperture"
        case .allPhotos: return "photo.on.rectangle"
        }
    }

    var tintColor: Color {
        switch self {
        case .memes: return .yellow
        case .badQuality: return .gray
        case .largeVideos: return .red
        case .allVideos: return .pink
        case .screenshots: return .blue
        case .screenRecordings: return .purple
        case .livePhotos: return .orange
        case .bursts: return .teal
        case .selfies: return .indigo
        case .portraits: return .mint
        case .allPhotos: return .cyan
        }
    }

    var subtitle: String {
        switch self {
        case .memes: return "智能识别 GIF 动图、熊猫头、白底梗图、小尺寸斗图与贴纸"
        case .badQuality: return "自动识别手抖模糊、口袋误拍全黑与测光翻车过曝废片"
        case .largeVideos: return "按体积降序排列，支持 HEVC 压缩瘦身或一键清理"
        case .allVideos: return "系统相册中的全部视频，支持预览播放清理"
        case .screenshots: return "日常随手截屏积累最快，可批量勾选清理"
        case .screenRecordings: return "历史录屏文件，通常体积较大且用完即废"
        case .livePhotos: return "包含动态小视频，占用空间约普通照片 2~3 倍"
        case .bursts: return "连拍产生的多张相似底片"
        case .selfies: return "前置摄像头拍摄的自拍照片"
        case .portraits: return "带景深数据的人像模式照片"
        case .allPhotos: return "按体积或时间浏览全部静态照片"
        }
    }
}

/// 单个相册资产条目（封装 PHAsset 及精确字节大小、分辨率与时长）
struct PhotoAssetItem: Identifiable, Hashable {
    let id: String // PHAsset.localIdentifier
    let asset: PHAsset
    let isVideo: Bool
    let fileSize: Int64
    let pixelWidth: Int
    let pixelHeight: Int
    let duration: Double
    let creationDate: Date
    let isScreenshot: Bool
    let isLivePhoto: Bool
    let isBurst: Bool
    /// 若被智能识别为表情包，则附带识别依据标签（如 "GIF 动图"、"白底/黑白熊猫头"）
    var memeReason: String? = nil
    /// 若被智能识别为模糊/全黑/过曝废片，则附带原因标签
    var qualityIssueReason: String? = nil

    var resolutionText: String {
        "\(pixelWidth)×\(pixelHeight)"
    }

    var formattedSize: String {
        ByteFormatHelper.string(from: fileSize)
    }

    var formattedDuration: String {
        MediaPreviewService.formatDuration(duration)
    }

    /// 质量评分：用于重复组内自动挑选「最佳保留」（优先分辨率高、其次体积大）
    var qualityScore: Double {
        let pixels = Double(pixelWidth) * Double(pixelHeight)
        return pixels * 1000.0 + Double(fileSize)
    }

    func hash(into hasher: inout Hasher) {
        hasher.combine(id)
    }

    static func == (lhs: PhotoAssetItem, rhs: PhotoAssetItem) -> Bool {
        lhs.id == rhs.id
    }
}

/// 重复匹配精准度类型
enum DuplicateMatchKind: String, Hashable {
    case exact = "完全重复"
    case similar = "高度相似"

    var badgeColor: Color {
        switch self {
        case .exact: return .red
        case .similar: return .orange
        }
    }
}

/// 重复敏感度配置
enum DuplicateSensitivity: String, CaseIterable, Identifiable {
    case strict = "严格重复"
    case balanced = "推荐（含连拍/压缩）"
    case loose = "宽松相似"

    var id: String { rawValue }

    /// dHash 最大汉明距离阈值（总计 64 bit）
    var imageHammingThreshold: Int {
        switch self {
        case .strict: return 2
        case .balanced: return 5
        case .loose: return 8
        }
    }

    var videoHammingThreshold: Int {
        switch self {
        case .strict: return 3
        case .balanced: return 6
        case .loose: return 9
        }
    }
}

/// 一组重复图片或重复视频
struct DuplicateMediaGroup: Identifiable {
    let id: String
    let isVideo: Bool
    let matchKind: DuplicateMatchKind
    /// 组内全部成员（已按推荐质量从高到低排序，首项即为推荐保留项）
    let items: [PhotoAssetItem]
    /// 默认推荐保留的资产 ID
    let recommendedKeepId: String

    /// 若仅保留 1 张最佳副本，其余全部清理可释放的空间
    var reclaimableBytes: Int64 {
        items.filter { $0.id != recommendedKeepId }.reduce(0) { $0 + $1.fileSize }
    }

    /// 组内全部总占用
    var totalBytes: Int64 {
        items.reduce(0) { $0 + $1.fileSize }
    }

    /// 多余副本列表（除推荐保留外）
    var redundantItems: [PhotoAssetItem] {
        items.filter { $0.id != recommendedKeepId }
    }
}

/// 相册全量扫描进度
struct PhotoScanProgress {
    let stageText: String
    let progress: Double
    let detailText: String
}

/// 相册分类汇总卡片数据
struct PhotoCategorySummary: Identifiable {
    let type: PhotoCategoryType
    let items: [PhotoAssetItem]
    let totalSize: Int64

    var id: String { type.id }
}
