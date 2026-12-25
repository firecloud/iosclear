//
//  MediaGalleryView.swift
//  TrollCleaner
//
//  相册式媒体画廊（v1.2.0 极速流畅升级版）：
//  - 彻底缓存筛选与排序结果（cachedFilteredItems），打勾勾选 O(1) 零卡顿、带清脆触觉反馈
//  - 新增「按时间段筛选」（全部 / 30天前 / 90天前 / 180天前 / 1年前），一键清理过期旧聊天视频
//  - 新增「重复媒体」筛选（快速揪出微信/QQ 转发到多个群保存的多份相同视频或图片，自动留 1 份）
//  - 保留「疑似表情包」智能视觉识别与视频缩略图+时长角标
//

import SwiftUI
import UIKit

enum MediaFilterType: String, CaseIterable, Identifiable {
    case all = "全部"
    case videos = "视频"
    case images = "图片"
    case duplicates = "重复文件"
    case memes = "疑似表情包"
    case gifs = "动图"
    case large = "大文件(>5MB)"

    var id: String { rawValue }
}

enum MediaAgeFilter: String, CaseIterable, Identifiable {
    case allTime = "全部时间"
    case olderThan30Days = "30天前"
    case olderThan90Days = "3个月前"
    case olderThan180Days = "半年前"
    case olderThan365Days = "1年前"

    var id: String { rawValue }

    var cutoffDate: Date? {
        let now = Date()
        switch self {
        case .allTime: return nil
        case .olderThan30Days: return now.addingTimeInterval(-30 * 86400)
        case .olderThan90Days: return now.addingTimeInterval(-90 * 86400)
        case .olderThan180Days: return now.addingTimeInterval(-180 * 86400)
        case .olderThan365Days: return now.addingTimeInterval(-365 * 86400)
        }
    }
}

enum MediaSortType: String, CaseIterable, Identifiable {
    case sizeDesc = "从大到小"
    case newest = "最新优先"
    case oldest = "最旧优先"

    var id: String { rawValue }
}

private struct MonthCacheSection: Identifiable {
    let id: String       // "2026年12月"
    let title: String
    let items: [CacheFileItem]
    let totalBytes: Int64
}

struct MediaGalleryView: View {
    let mediaItems: [CacheFileItem]
    let dataRevision: Int
    @ObservedObject var selection: CacheSelectionStore
    let onPreviewContext: (MediaPreviewContext) -> Void

    @State private var filter: MediaFilterType = .all
    @State private var ageFilter: MediaAgeFilter = .allTime
    @State private var sortType: MediaSortType = .sizeDesc
    @State private var groupByMonth: Bool = false
    @State private var isSelectionMode: Bool = false
    @State private var displayLimit: Int = 240

    /// 预缓存当前筛选+排序结果与按月分组缓存，打勾绝不重算！
    @State private var cachedFilteredItems: [CacheFileItem] = []
    @State private var cachedMonthSections: [MonthCacheSection] = []
    @State private var cachedTotalBytes: Int64 = 0

    /// 表情包识别结果缓存
    @State private var memeReasonsMap: [String: String] = [:]
    @State private var isScanningMemes: Bool = false
    @State private var hasScannedMemes: Bool = false

    /// App 内重复文件识别结果缓存（同文件大小 + 头尾快速指纹一致的多余副本）
    @State private var duplicateRedundantPaths: Set<String> = []
    @State private var duplicateBadgeMap: [String: String] = [:]
    @State private var isScanningDuplicates: Bool = false
    @State private var hasScannedDuplicates: Bool = false

    private let columns = [
        GridItem(.flexible(), spacing: 3),
        GridItem(.flexible(), spacing: 3),
        GridItem(.flexible(), spacing: 3)
    ]

    var body: some View {
        VStack(spacing: 0) {
            controlHeader

            if (filter == .memes && isScanningMemes) || (filter == .duplicates && isScanningDuplicates) {
                VStack(spacing: 12) {
                    Spacer()
                    ProgressView().scaleEffect(1.2)
                    Text(filter == .memes ? "正在视觉识别无意义表情包与斗图..." : "正在比对多群转发的重复视频与图片...")
                        .font(.subheadline)
                        .foregroundColor(.secondary)
                    Spacer()
                }
                .frame(maxWidth: .infinity)
                .padding(.vertical, 60)
            } else if cachedFilteredItems.isEmpty {
                VStack(spacing: 12) {
                    Spacer()
                    Image(systemName: emptyIcon)
                        .font(.system(size: 42))
                        .foregroundColor(.secondary)
                    Text(emptyMessage)
                        .font(.subheadline)
                        .foregroundColor(.secondary)
                        .multilineTextAlignment(.center)
                        .padding(.horizontal, 24)
                    Spacer()
                }
                .frame(maxWidth: .infinity)
                .padding(.vertical, 60)
            } else {
                ScrollView {
                    if groupByMonth {
                        LazyVStack(alignment: .leading, spacing: 12) {
                            ForEach(cachedMonthSections) { section in
                                VStack(alignment: .leading, spacing: 6) {
                                    HStack {
                                        Text(section.title)
                                            .font(.subheadline.weight(.bold))
                                        Text("\(section.items.count) 项 · \(ByteFormatHelper.string(from: section.totalBytes))")
                                            .font(.caption)
                                            .foregroundColor(.secondary)
                                        Spacer()
                                        Button("全选本月") {
                                            UIImpactFeedbackGenerator(style: .medium).impactOccurred()
                                            selection.selectMany(section.items)
                                        }
                                        .font(.caption.weight(.semibold))
                                        .foregroundColor(.orange)
                                    }
                                    .padding(.horizontal, 12)
                                    .padding(.top, 6)

                                    LazyVGrid(columns: columns, spacing: 3) {
                                        ForEach(Array(section.items.prefix(120).enumerated()), id: \.element.id) { idx, item in
                                            MediaThumbnailCell(
                                                item: item,
                                                badgeTag: cellTag(for: item),
                                                isSelected: selection.contains(item.path),
                                                isSelectionMode: isSelectionMode,
                                                onTapCell: {
                                                    if isSelectionMode {
                                                        fastToggle(item)
                                                    } else {
                                                        onPreviewContext(MediaPreviewContext(items: Array(section.items.prefix(200)), initialIndex: idx))
                                                    }
                                                },
                                                onTapCheck: { fastToggle(item) }
                                            )
                                        }
                                    }
                                    .padding(.horizontal, 3)
                                }
                            }
                        }
                    } else {
                        let visibleSlice = Array(cachedFilteredItems.prefix(displayLimit))

                        LazyVGrid(columns: columns, spacing: 3) {
                            ForEach(Array(visibleSlice.enumerated()), id: \.element.id) { idx, item in
                                MediaThumbnailCell(
                                    item: item,
                                    badgeTag: cellTag(for: item),
                                    isSelected: selection.contains(item.path),
                                    isSelectionMode: isSelectionMode,
                                    onTapCell: {
                                        if isSelectionMode {
                                            fastToggle(item)
                                        } else {
                                            onPreviewContext(MediaPreviewContext(items: visibleSlice, initialIndex: idx))
                                        }
                                    },
                                    onTapCheck: { fastToggle(item) }
                                )
                            }
                        }
                        .padding(.horizontal, 3)

                        if cachedFilteredItems.count > displayLimit {
                            Button(action: {
                                displayLimit += 240
                            }) {
                                Text("继续加载更多（剩余 \(cachedFilteredItems.count - displayLimit) 项）")
                                    .font(.subheadline.weight(.medium))
                                    .frame(maxWidth: .infinity)
                                    .padding(.vertical, 12)
                                    .background(Color(.secondarySystemGroupedBackground))
                                    .cornerRadius(10)
                                    .padding(12)
                            }
                        }
                    }

                    Color.clear.frame(height: 82)
                }
            }
        }
        .onAppear {
            rebuildFilteredCache()
        }
        .onChange(of: dataRevision) { _ in
            rebuildFilteredCache()
        }
        .onChange(of: mediaItems.count) { _ in
            rebuildFilteredCache()
        }
        .onChange(of: filter) { newVal in
            displayLimit = 240
            if newVal == .memes && !hasScannedMemes && !isScanningMemes {
                runMemeDetection()
            } else if newVal == .duplicates && !hasScannedDuplicates && !isScanningDuplicates {
                runDuplicateDetection()
            } else {
                rebuildFilteredCache()
            }
        }
        .onChange(of: ageFilter) { _ in
            displayLimit = 240
            rebuildFilteredCache()
        }
        .onChange(of: sortType) { _ in
            rebuildFilteredCache()
        }
        .onChange(of: groupByMonth) { _ in
            rebuildMonthSectionsIfNeeded()
        }
    }

    private var emptyIcon: String {
        switch filter {
        case .memes: return "face.smiling"
        case .duplicates: return "square.on.square"
        default: return "photo.on.rectangle.angled"
        }
    }

    private var emptyMessage: String {
        switch filter {
        case .memes: return "未在当前缓存中检出明显表情包或斗图"
        case .duplicates: return "未发现重复保存的相同视频或图片副本"
        default: return "当前筛选条件下没有发现图片或视频缓存"
        }
    }

    private func cellTag(for item: CacheFileItem) -> String? {
        if filter == .memes { return memeReasonsMap[item.path] }
        if filter == .duplicates { return duplicateBadgeMap[item.path] }
        return nil
    }

    // MARK: - 顶部筛选条

    private var controlHeader: some View {
        VStack(spacing: 8) {
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 8) {
                    ForEach(MediaFilterType.allCases) { type in
                        Button(action: { filter = type }) {
                            HStack(spacing: 4) {
                                if type == .memes {
                                    Image(systemName: "face.smiling.fill").font(.caption2)
                                } else if type == .duplicates {
                                    Image(systemName: "square.on.square").font(.caption2)
                                }
                                Text(type.rawValue)
                            }
                            .font(.caption.weight(.semibold))
                            .padding(.horizontal, 12)
                            .padding(.vertical, 6)
                            .background(filter == type ? Color.accentColor : Color(.secondarySystemGroupedBackground))
                            .foregroundColor(filter == type ? .white : .primary)
                            .cornerRadius(16)
                        }
                    }
                }
                .padding(.horizontal, 12)
            }

            HStack(spacing: 8) {
                Text("\(cachedFilteredItems.count) 项 · \(ByteFormatHelper.string(from: cachedTotalBytes))")
                    .font(.caption)
                    .foregroundColor(.secondary)
                    .lineLimit(1)

                Spacer()

                // 时间段筛选（如一键揪出 90 天前/半年前的过期视频）
                Menu {
                    Picker("时间筛选", selection: $ageFilter) {
                        ForEach(MediaAgeFilter.allCases) { age in
                            Text(age.rawValue).tag(age)
                        }
                    }
                } label: {
                    HStack(spacing: 3) {
                        Image(systemName: "calendar")
                        Text(ageFilter == .allTime ? "时间" : ageFilter.rawValue)
                    }
                    .font(.caption.weight(.medium))
                    .foregroundColor(ageFilter == .allTime ? .accentColor : .orange)
                }

                Menu {
                    Picker("排序", selection: $sortType) {
                        ForEach(MediaSortType.allCases) { s in
                            Text(s.rawValue).tag(s)
                        }
                    }
                } label: {
                    HStack(spacing: 3) {
                        Image(systemName: "arrow.up.arrow.down")
                        Text(sortType.rawValue)
                    }
                    .font(.caption.weight(.medium))
                }

                Button(action: { groupByMonth.toggle() }) {
                    Text(groupByMonth ? "按月✓" : "按月")
                        .font(.caption.weight(.semibold))
                        .padding(.horizontal, 7)
                        .padding(.vertical, 4)
                        .background(groupByMonth ? Color.purple : Color.purple.opacity(0.12))
                        .foregroundColor(groupByMonth ? .white : .purple)
                        .cornerRadius(8)
                }

                Button(action: { isSelectionMode.toggle() }) {
                    Text(isSelectionMode ? "完成" : "多选")
                        .font(.caption.weight(.semibold))
                        .padding(.horizontal, 8)
                        .padding(.vertical, 4)
                        .background(isSelectionMode ? Color.accentColor : Color.accentColor.opacity(0.14))
                        .foregroundColor(isSelectionMode ? .white : .accentColor)
                        .cornerRadius(8)
                }

                if !cachedFilteredItems.isEmpty && (isSelectionMode || filter == .duplicates || ageFilter != .allTime) {
                    Button(action: toggleSelectAllFiltered) {
                        Text(isAllFilteredSelected ? "取消全选" : "全选本类")
                            .font(.caption.weight(.semibold))
                            .foregroundColor(.orange)
                    }
                }
            }
            .padding(.horizontal, 12)
        }
        .padding(.vertical, 8)
        .background(Color(.systemGroupedBackground))
    }

    // MARK: - 高速缓存重算（仅在筛选/排序/数据源变动时触发，打勾绝不重算）

    private func rebuildFilteredCache() {
        let cutoff = ageFilter.cutoffDate
        let currentFilter = filter
        let currentSort = sortType
        let memeMap = memeReasonsMap
        let dupPaths = duplicateRedundantPaths

        var base: [CacheFileItem] = []
        base.reserveCapacity(min(mediaItems.count, 1024))

        for item in mediaItems {
            if let cutoff = cutoff, item.modificationDate > cutoff {
                continue
            }
            switch currentFilter {
            case .all:
                base.append(item)
            case .images:
                if item.mediaKind == .image { base.append(item) }
            case .videos:
                if item.mediaKind == .video { base.append(item) }
            case .duplicates:
                if dupPaths.contains(item.path) { base.append(item) }
            case .memes:
                if memeMap[item.path] != nil { base.append(item) }
            case .gifs:
                if item.mediaKind == .gif { base.append(item) }
            case .large:
                if item.size >= 5 * 1024 * 1024 { base.append(item) }
            }
        }

        switch currentSort {
        case .sizeDesc:
            base.sort { $0.size > $1.size }
        case .newest:
            base.sort { $0.modificationDate > $1.modificationDate }
        case .oldest:
            base.sort { $0.modificationDate < $1.modificationDate }
        }

        cachedFilteredItems = base
        cachedTotalBytes = base.reduce(0) { $0 + $1.size }
        rebuildMonthSectionsIfNeeded()
    }

    private func rebuildMonthSectionsIfNeeded() {
        guard groupByMonth else {
            cachedMonthSections = []
            return
        }
        let cal = Calendar.current
        let grouped = Dictionary(grouping: cachedFilteredItems) { item -> String in
            let comps = cal.dateComponents([.year, .month], from: item.modificationDate)
            let y = comps.year ?? 2000
            let m = comps.month ?? 1
            return String(format: "%04d年%02d月", y, m)
        }
        cachedMonthSections = grouped.map { key, list in
            MonthCacheSection(
                id: key,
                title: key,
                items: list,
                totalBytes: list.reduce(0) { $0 + $1.size }
            )
        }.sorted { $0.id > $1.id }
    }

    /// 极速 O(1) 勾选 + 轻触觉震动
    private func fastToggle(_ item: CacheFileItem) {
        let generator = UIImpactFeedbackGenerator(style: .light)
        generator.impactOccurred()
        selection.toggle(item)
    }

    /// O(1) 极速全选判定（避免渲染时遍历数万媒体项导致全选卡死）
    private var isAllFilteredSelected: Bool {
        guard !cachedFilteredItems.isEmpty, selection.selectedCount >= cachedFilteredItems.count else {
            return false
        }
        let first = cachedFilteredItems.first!.path
        let mid = cachedFilteredItems[cachedFilteredItems.count / 2].path
        let last = cachedFilteredItems.last!.path
        return selection.contains(first) && selection.contains(mid) && selection.contains(last)
    }

    private func toggleSelectAllFiltered() {
        let generator = UIImpactFeedbackGenerator(style: .medium)
        generator.impactOccurred()
        if isAllFilteredSelected {
            selection.deselectMany(cachedFilteredItems)
        } else {
            selection.selectMany(cachedFilteredItems)
        }
    }

    // MARK: - 表情包视觉识别

    private func runMemeDetection() {
        isScanningMemes = true
        let candidates = mediaItems.filter { $0.mediaKind == .image || $0.mediaKind == .gif }

        Task {
            var found: [String: String] = [:]
            for item in candidates {
                let thumb = await MediaPreviewService.shared.loadThumbnail(for: item, maxPixelSize: 64)
                let eval = await Task.detached(priority: .userInitiated) {
                    MemeDetectorEngine.evaluateCacheFile(item: item, thumbnail: thumb)
                }.value
                if eval.isMeme {
                    found[item.path] = eval.reason
                }
            }
            await MainActor.run {
                self.memeReasonsMap = found
                self.hasScannedMemes = true
                self.isScanningMemes = false
                self.rebuildFilteredCache()
            }
        }
    }

    // MARK: - App 内多群转发重复视频/图片秒级查重（同大小 + 头尾 4KB 快速指纹）

    private func runDuplicateDetection() {
        isScanningDuplicates = true
        let items = mediaItems

        Task {
            let (redundantSet, badgeMap) = await Task.detached(priority: .userInitiated) { () -> (Set<String>, [String: String]) in
                // 1. 先按精确字节大小分组（不同大小绝不可能是完全相同的转发副本）
                let bySize = Dictionary(grouping: items.filter { $0.size >= 32 * 1024 }, by: { $0.size })
                var redundant = Set<String>()
                var badges: [String: String] = [:]

                for (_, sameSizeList) in bySize where sameSizeList.count >= 2 {
                    // 2. 仅对同大小的候选文件读取头 4KB + 尾 4KB 拼指纹，极速无全文件拷贝
                    var byFingerprint: [String: [CacheFileItem]] = [:]
                    for item in sameSizeList {
                        if let fp = Self.quickHeadTailFingerprint(path: item.path, fileSize: item.size) {
                            byFingerprint[fp, default: []].append(item)
                        }
                    }

                    for (_, dupGroup) in byFingerprint where dupGroup.count >= 2 {
                        // 保留最早的一份，其余标为多余转发副本（直接出现在「重复文件」筛选里供一键清理）
                        let sorted = dupGroup.sorted { $0.modificationDate < $1.modificationDate }
                        for idx in 1..<sorted.count {
                            let extra = sorted[idx]
                            redundant.insert(extra.path)
                            badges[extra.path] = "重复副本(\(dupGroup.count)份)"
                        }
                    }
                }
                return (redundant, badges)
            }.value

            await MainActor.run {
                self.duplicateRedundantPaths = redundantSet
                self.duplicateBadgeMap = badgeMap
                self.hasScannedDuplicates = true
                self.isScanningDuplicates = false
                self.rebuildFilteredCache()
            }
        }
    }

    private static func quickHeadTailFingerprint(path: String, fileSize: Int64) -> String? {
        let fd = open(path, O_RDONLY)
        guard fd >= 0 else { return nil }
        defer { close(fd) }

        let chunkSize = 4096
        var head = [UInt8](repeating: 0, count: chunkSize)
        let n1 = read(fd, &head, chunkSize)
        guard n1 > 0 else { return nil }

        var tail = [UInt8](repeating: 0, count: chunkSize)
        var n2 = 0
        if fileSize > Int64(chunkSize) {
            let offset = max(0, fileSize - Int64(chunkSize))
            if lseek(fd, offset, SEEK_SET) >= 0 {
                n2 = read(fd, &tail, chunkSize)
            }
        }

        // FNV-1a 64-bit 快速哈希，零外部内存分配
        var hash: UInt64 = 14695981039346656037
        for i in 0..<n1 {
            hash ^= UInt64(head[i])
            hash = hash &* 1099511628211
        }
        if n2 > 0 {
            for i in 0..<n2 {
                hash ^= UInt64(tail[i])
                hash = hash &* 1099511628211
            }
        }
        return "\(fileSize)_\(hash)"
    }
}

/// 单个媒体缩略图网格单元（极速无卡顿勾选 + 视频缩略图与时长角标）
struct MediaThumbnailCell: View {
    let item: CacheFileItem
    var badgeTag: String? = nil
    let isSelected: Bool
    let isSelectionMode: Bool
    let onTapCell: () -> Void
    let onTapCheck: () -> Void

    @State private var thumbnail: UIImage?
    @State private var durationText: String?

    var body: some View {
        GeometryReader { geo in
            ZStack(alignment: .bottomLeading) {
                // 使用柔和浅灰底色，防止微信/QQ 透明底黑字表情包显示成纯黑方块
                Color(white: 0.90)

                if let thumbnail = thumbnail {
                    Image(uiImage: thumbnail)
                        .resizable()
                        .aspectRatio(contentMode: .fill)
                        .frame(width: geo.size.width, height: geo.size.width)
                        .clipped()
                } else {
                    VStack(spacing: 4) {
                        Image(systemName: item.mediaKind.systemIcon)
                            .font(.title3)
                            .foregroundColor(.secondary)
                        Text(item.mediaKind.rawValue)
                            .font(.caption2)
                            .foregroundColor(.secondary)
                    }
                    .frame(width: geo.size.width, height: geo.size.width)
                }

                if item.mediaKind == .video {
                    VStack {
                        Spacer()
                        HStack {
                            Spacer()
                            Image(systemName: "play.circle.fill")
                                .font(.title2)
                                .foregroundColor(.white.opacity(0.92))
                                .shadow(color: .black.opacity(0.5), radius: 3)
                            Spacer()
                        }
                        Spacer()
                    }
                    .allowsHitTesting(false)
                }

                LinearGradient(
                    colors: [Color.clear, Color.black.opacity(0.75)],
                    startPoint: .top,
                    endPoint: .bottom
                )
                .frame(height: badgeTag != nil ? 38 : 30)
                .allowsHitTesting(false)

                VStack(alignment: .leading, spacing: 1) {
                    if let tag = badgeTag {
                        Text(tag)
                            .font(.system(size: 8.5, weight: .semibold))
                            .foregroundColor(.yellow)
                            .lineLimit(1)
                    }
                    HStack(spacing: 4) {
                        if item.mediaKind == .gif {
                            Text("GIF")
                                .font(.system(size: 8, weight: .bold))
                                .padding(.horizontal, 3)
                                .padding(.vertical, 1)
                                .background(Color.purple.opacity(0.85))
                                .cornerRadius(3)
                        }
                        Text(item.formattedSize)
                            .font(.system(size: 10, weight: .semibold, design: .rounded))
                        Spacer()
                        if let dur = durationText, !dur.isEmpty {
                            Text(dur)
                                .font(.system(size: 9.5, weight: .bold, design: .rounded))
                        }
                    }
                    .foregroundColor(.white)
                }
                .padding(.horizontal, 5)
                .padding(.bottom, 4)
                .allowsHitTesting(false)

                if isSelected {
                    Color.accentColor.opacity(0.28)
                        .overlay(
                            RoundedRectangle(cornerRadius: 2)
                                .stroke(Color.accentColor, lineWidth: 2.5)
                        )
                        .allowsHitTesting(false)
                }

                // 右上角扩大点击热区的勾选圆点（白名单项显示金色盾牌锁）
                VStack {
                    HStack {
                        Spacer()
                        if WhitelistStore.shared.isProtected(item.path) {
                            Image(systemName: "lock.shield.fill")
                                .font(.system(size: 18))
                                .foregroundColor(.yellow)
                                .padding(6)
                                .background(Color.black.opacity(0.45))
                                .clipShape(Circle())
                                .padding(4)
                        } else {
                            Button(action: onTapCheck) {
                                Image(systemName: isSelected ? "checkmark.circle.fill" : "circle")
                                    .font(.system(size: 21))
                                    .foregroundColor(isSelected ? .accentColor : .white.opacity(0.92))
                                    .background(
                                        Circle()
                                            .fill(isSelected ? Color.white : Color.black.opacity(0.38))
                                            .padding(2)
                                    )
                                    .padding(8)
                                    .contentShape(Rectangle())
                            }
                            .buttonStyle(.plain)
                        }
                    }
                    Spacer()
                }
            }
            .contentShape(Rectangle())
            .onTapGesture(perform: onTapCell)
        }
        .aspectRatio(1, contentMode: .fit)
        .clipped()
        .task(id: item.path) {
            if thumbnail == nil {
                let payload = await MediaPreviewService.shared.loadThumbnailPayload(for: item, maxPixelSize: 260)
                if !Task.isCancelled {
                    thumbnail = payload.image
                    if let dur = payload.durationText {
                        durationText = dur
                    }
                }
            }
        }
    }
}
