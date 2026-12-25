//
//  DirectoryBrowserView.swift
//  TrollCleaner
//
//  容器目录树浏览器（v1.2.0 高性能优化版）：
//  - 缓存当前目录层级的文件夹与直接文件（仅切换目录或数据源变更时重算，打勾勾选 0 卡顿）
//  - 使用 O(1) 增量 CacheSelectionStore 与零阻塞缩略图解码
//

import SwiftUI
import UIKit

private struct DirectoryFolderEntry: Identifiable {
    let id: String
    let name: String
    let fullPrefix: String
    let fileCount: Int
    let totalSize: Int64
    let deletableItems: [CacheFileItem]
}

struct DirectoryBrowserView: View {
    let appName: String
    let allFiles: [CacheFileItem]
    @ObservedObject var selection: CacheSelectionStore
    let onPreview: (CacheFileItem) -> Void

    @ObservedObject private var favStore = FavoriteFolderStore.shared
    @State private var currentPrefix: String = ""
    @State private var cachedFolders: [DirectoryFolderEntry] = []
    @State private var cachedDirectFiles: [CacheFileItem] = []

    /// 推算当前所在目录的真实磁盘绝对路径（用于一键收藏为清理捷径）
    private var currentAbsoluteFolderPath: String? {
        guard !currentPrefix.isEmpty else { return nil }
        if let sample = cachedDirectFiles.first {
            return (sample.path as NSString).deletingLastPathComponent
        }
        if let firstFile = cachedFolders.first?.deletableItems.first {
            // 向上回退到 currentPrefix 对应的那一层
            let fullRel = "\(firstFile.containerLabel)/\(firstFile.relativePath)"
            if fullRel.hasPrefix(currentPrefix + "/") {
                let trailing = String(fullRel.dropFirst(currentPrefix.count + 1))
                let extraDepth = trailing.split(separator: "/").count
                var p = firstFile.path
                for _ in 0..<extraDepth {
                    p = (p as NSString).deletingLastPathComponent
                }
                return p
            }
        }
        return nil
    }

    var body: some View {
        VStack(spacing: 0) {
            breadcrumbBar

            List {
                if !cachedFolders.isEmpty {
                    Section(header: Text("文件夹 (\(cachedFolders.count))")) {
                        ForEach(cachedFolders) { folder in
                            HStack(spacing: 12) {
                                Button(action: {
                                    toggleFolderSelection(folder)
                                }) {
                                    Image(systemName: folderCheckIcon(folder))
                                        .font(.title3)
                                        .foregroundColor(folder.deletableItems.isEmpty ? .gray : .accentColor)
                                }
                                .buttonStyle(.plain)
                                .disabled(folder.deletableItems.isEmpty)

                                Button(action: {
                                    withAnimation(.easeInOut(duration: 0.18)) {
                                        currentPrefix = folder.fullPrefix
                                    }
                                }) {
                                    HStack {
                                        Image(systemName: "folder.fill")
                                            .foregroundColor(.blue)
                                        VStack(alignment: .leading, spacing: 2) {
                                            Text(folder.name)
                                                .font(.subheadline.weight(.medium))
                                                .foregroundColor(.primary)
                                                .lineLimit(1)
                                            Text("\(folder.fileCount) 个文件")
                                                .font(.caption2)
                                                .foregroundColor(.secondary)
                                        }
                                        Spacer()
                                        Text(ByteFormatHelper.string(from: folder.totalSize))
                                            .font(.subheadline.weight(.semibold))
                                            .foregroundColor(.primary)
                                        Image(systemName: "chevron.right")
                                            .font(.caption)
                                            .foregroundColor(.secondary)
                                    }
                                }
                                .buttonStyle(.plain)
                            }
                        }
                    }
                }

                if !cachedDirectFiles.isEmpty {
                    Section(header: Text("当前目录文件 (\(cachedDirectFiles.count))")) {
                        ForEach(cachedDirectFiles) { item in
                            FileItemRowView(
                                item: item,
                                isSelected: selection.contains(item.path),
                                onToggleSelect: {
                                    UIImpactFeedbackGenerator(style: .light).impactOccurred()
                                    selection.toggle(item)
                                },
                                onTapPreview: { onPreview(item) }
                            )
                        }
                    }
                }

                if cachedFolders.isEmpty && cachedDirectFiles.isEmpty {
                    Text("此目录暂无文件")
                        .font(.subheadline)
                        .foregroundColor(.secondary)
                }

                Section {
                    Color.clear.frame(height: 64)
                        .listRowBackground(Color.clear)
                }
            }
            .listStyle(.insetGrouped)
        }
        .onAppear { rebuildCurrentLevel() }
        .onChange(of: currentPrefix) { _ in rebuildCurrentLevel() }
        .onChange(of: allFiles.count) { _ in rebuildCurrentLevel() }
    }

    private func rebuildCurrentLevel() {
        var folderFilesMap: [String: [CacheFileItem]] = [:]
        var directFiles: [CacheFileItem] = []

        for file in allFiles {
            let fullRel = "\(file.containerLabel)/\(file.relativePath)"
            let remaining: String
            if currentPrefix.isEmpty {
                remaining = fullRel
            } else if fullRel.hasPrefix(currentPrefix + "/") {
                remaining = String(fullRel.dropFirst(currentPrefix.count + 1))
            } else {
                continue
            }

            if let slashIdx = remaining.firstIndex(of: "/") {
                let folderName = String(remaining[..<slashIdx])
                folderFilesMap[folderName, default: []].append(file)
            } else {
                directFiles.append(file)
            }
        }

        cachedFolders = folderFilesMap.map { (name, items) in
            let nextPrefix = currentPrefix.isEmpty ? name : "\(currentPrefix)/\(name)"
            let size = items.reduce(Int64(0)) { $0 + $1.size }
            let deletables = items.filter { $0.isDeletable }
            return DirectoryFolderEntry(
                id: nextPrefix,
                name: name,
                fullPrefix: nextPrefix,
                fileCount: items.count,
                totalSize: size,
                deletableItems: deletables
            )
        }.sorted { $0.totalSize > $1.totalSize }

        cachedDirectFiles = directFiles.sorted { $0.size > $1.size }
    }

    private var breadcrumbBar: some View {
        HStack(spacing: 8) {
            if !currentPrefix.isEmpty {
                Button(action: navigateUp) {
                    HStack(spacing: 4) {
                        Image(systemName: "chevron.left")
                        Text("上一级")
                    }
                    .font(.caption.weight(.semibold))
                }
            }

            ScrollView(.horizontal, showsIndicators: false) {
                Text(currentPrefix.isEmpty ? "/ 容器根目录" : "/ \(currentPrefix)")
                    .font(.system(.caption, design: .monospaced))
                    .foregroundColor(.secondary)
                    .lineLimit(1)
            }

            Spacer()

            if let absPath = currentAbsoluteFolderPath {
                let isFav = favStore.isFavorited(path: absPath)
                Button(action: {
                    UIImpactFeedbackGenerator(style: .medium).impactOccurred()
                    let folderName = (absPath as NSString).lastPathComponent
                    favStore.toggleFavorite(
                        path: absPath,
                        title: "\(appName) · \(folderName)",
                        appName: appName,
                        relativeDisplay: currentPrefix
                    )
                }) {
                    HStack(spacing: 3) {
                        Image(systemName: isFav ? "star.fill" : "star")
                        Text(isFav ? "已收藏" : "存捷径")
                    }
                    .font(.caption.weight(.semibold))
                    .foregroundColor(isFav ? .orange : .accentColor)
                }
            }

            if !currentPrefix.isEmpty {
                Button("根目录") {
                    currentPrefix = ""
                }
                .font(.caption)
            }
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 8)
        .background(Color(.secondarySystemGroupedBackground))
    }

    private func navigateUp() {
        let components = currentPrefix.split(separator: "/").map(String.init)
        if components.count <= 1 {
            currentPrefix = ""
        } else {
            currentPrefix = components.dropLast().joined(separator: "/")
        }
    }

    private func folderCheckIcon(_ folder: DirectoryFolderEntry) -> String {
        guard !folder.deletableItems.isEmpty else { return "lock.fill" }
        if selection.selectedCount == 0 { return "circle" }
        if folder.deletableItems.count <= 300 {
            var selectedCount = 0
            for item in folder.deletableItems {
                if selection.contains(item.path) { selectedCount += 1 }
            }
            if selectedCount == 0 { return "circle" }
            if selectedCount == folder.deletableItems.count { return "checkmark.circle.fill" }
            return "minus.circle.fill"
        }
        // 大文件夹 O(1) 抽样判定，杜绝主线程遍历数万文件卡顿
        let first = selection.contains(folder.deletableItems.first!.path)
        let mid = selection.contains(folder.deletableItems[folder.deletableItems.count / 2].path)
        let last = selection.contains(folder.deletableItems.last!.path)
        if first && mid && last && selection.selectedCount >= folder.deletableItems.count {
            return "checkmark.circle.fill"
        }
        if first || mid || last { return "minus.circle.fill" }
        return "circle"
    }

    private func toggleFolderSelection(_ folder: DirectoryFolderEntry) {
        UIImpactFeedbackGenerator(style: .light).impactOccurred()
        let isLikelyAll = selection.selectedCount >= folder.deletableItems.count &&
            folder.deletableItems.first.map { selection.contains($0.path) } == true &&
            folder.deletableItems.last.map { selection.contains($0.path) } == true
        if isLikelyAll {
            selection.deselectMany(folder.deletableItems)
        } else {
            selection.selectMany(folder.deletableItems)
        }
    }
}

/// 通用的单文件列表行（大缩略图预览 + 时长角标 + 保护锁标识 + 零阻塞加载）
struct FileItemRowView: View {
    let item: CacheFileItem
    let isSelected: Bool
    let onToggleSelect: () -> Void
    let onTapPreview: () -> Void

    @State private var miniThumb: UIImage?
    @State private var videoDuration: String?

    var body: some View {
        HStack(spacing: 10) {
            Button(action: onToggleSelect) {
                if item.isDeletable {
                    Image(systemName: isSelected ? "checkmark.circle.fill" : "circle")
                        .font(.title3)
                        .foregroundColor(isSelected ? .accentColor : .secondary)
                        .padding(4)
                        .contentShape(Rectangle())
                } else {
                    Image(systemName: "lock.shield.fill")
                        .font(.title3)
                        .foregroundColor(.red)
                        .padding(4)
                }
            }
            .buttonStyle(.plain)
            .disabled(!item.isDeletable)

            Button(action: onTapPreview) {
                HStack(spacing: 10) {
                    ZStack(alignment: .bottomTrailing) {
                        RoundedRectangle(cornerRadius: 8, style: .continuous)
                            .fill(item.mediaKind.badgeColor.opacity(0.14))
                            .frame(width: 58, height: 58)

                        if let thumb = miniThumb {
                            Image(uiImage: thumb)
                                .resizable()
                                .aspectRatio(contentMode: .fill)
                                .frame(width: 58, height: 58)
                                .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
                                .overlay(
                                    Group {
                                        if item.mediaKind == .video {
                                            Image(systemName: "play.circle.fill")
                                                .font(.title3)
                                                .foregroundColor(.white.opacity(0.92))
                                                .shadow(radius: 2)
                                        }
                                    }
                                )
                        } else {
                            Image(systemName: item.mediaKind.systemIcon)
                                .font(.title3)
                                .foregroundColor(item.mediaKind.badgeColor)
                                .frame(width: 58, height: 58)
                        }

                        if let dur = videoDuration, !dur.isEmpty {
                            Text(dur)
                                .font(.system(size: 8.5, weight: .bold, design: .rounded))
                                .padding(.horizontal, 4)
                                .padding(.vertical, 1)
                                .background(Color.black.opacity(0.72))
                                .foregroundColor(.white)
                                .cornerRadius(3)
                                .padding(3)
                        }
                    }

                    VStack(alignment: .leading, spacing: 3) {
                        Text(item.fileName)
                            .font(.subheadline.weight(.medium))
                            .foregroundColor(.primary)
                            .lineLimit(1)

                        Text(item.hintLabel)
                            .font(.caption2)
                            .foregroundColor(item.mediaKind.badgeColor)
                            .lineLimit(1)

                        Text(item.parentRelativeDirectory)
                            .font(.caption2)
                            .foregroundColor(.secondary)
                            .lineLimit(1)
                    }

                    Spacer(minLength: 4)

                    VStack(alignment: .trailing, spacing: 3) {
                        Text(item.formattedSize)
                            .font(.caption.weight(.bold))
                            .foregroundColor(.primary)
                        Text(item.safetyLevel.title)
                            .font(.system(size: 9, weight: .semibold))
                            .padding(.horizontal, 5)
                            .padding(.vertical, 1.5)
                            .background(item.safetyLevel.color.opacity(0.14))
                            .foregroundColor(item.safetyLevel.color)
                            .cornerRadius(4)
                    }
                }
            }
            .buttonStyle(.plain)
        }
        .padding(.vertical, 2)
        .task(id: item.path) {
            if item.mediaKind.isVisualMedia && miniThumb == nil {
                let payload = await MediaPreviewService.shared.loadThumbnailPayload(for: item, maxPixelSize: 160)
                if !Task.isCancelled {
                    miniThumb = payload.image
                    if let dur = payload.durationText {
                        videoDuration = dur
                    }
                }
            }
        }
    }
}
