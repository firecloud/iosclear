//
//  DirectoryBrowserView.swift
//  TrollCleaner
//
//  容器目录树浏览器：支持逐层钻取查看 App 容器中的真实文件夹与文件分布，
//  直接显示魔数穿透后的真实文件格式、大小与安全保护锁。
//

import SwiftUI

private struct DirectoryFolderEntry: Identifiable {
    let id: String
    let name: String
    let fullPrefix: String
    let fileCount: Int
    let totalSize: Int64
    let deletablePaths: [String]
}

struct DirectoryBrowserView: View {
    let allFiles: [CacheFileItem]
    @Binding var selectedPaths: Set<String>
    let onPreview: (CacheFileItem) -> Void

    @State private var currentPrefix: String = ""

    /// 根据当前所在相对路径前缀，聚合出当前层的「子文件夹」和「直接文件」
    private var currentLevelData: (folders: [DirectoryFolderEntry], directFiles: [CacheFileItem]) {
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

        let folders: [DirectoryFolderEntry] = folderFilesMap.map { (name, items) in
            let nextPrefix = currentPrefix.isEmpty ? name : "\(currentPrefix)/\(name)"
            let size = items.reduce(Int64(0)) { $0 + $1.size }
            let deletables = items.filter { $0.isDeletable }.map { $0.path }
            return DirectoryFolderEntry(
                id: nextPrefix,
                name: name,
                fullPrefix: nextPrefix,
                fileCount: items.count,
                totalSize: size,
                deletablePaths: deletables
            )
        }.sorted { $0.totalSize > $1.totalSize }

        return (folders, directFiles.sorted { $0.size > $1.size })
    }

    var body: some View {
        let level = currentLevelData

        VStack(spacing: 0) {
            // 面包屑导航条
            breadcrumbBar

            List {
                if !level.folders.isEmpty {
                    Section(header: Text("文件夹 (\(level.folders.count))")) {
                        ForEach(level.folders) { folder in
                            HStack(spacing: 12) {
                                Button(action: {
                                    toggleFolderSelection(folder)
                                }) {
                                    Image(systemName: folderCheckIcon(folder))
                                        .font(.title3)
                                        .foregroundColor(folder.deletablePaths.isEmpty ? .gray : .accentColor)
                                }
                                .buttonStyle(.plain)
                                .disabled(folder.deletablePaths.isEmpty)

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

                if !level.directFiles.isEmpty {
                    Section(header: Text("当前目录文件 (\(level.directFiles.count))")) {
                        ForEach(level.directFiles) { item in
                            FileItemRowView(
                                item: item,
                                isSelected: selectedPaths.contains(item.path),
                                onToggleSelect: { toggleItem(item) },
                                onTapPreview: { onPreview(item) }
                            )
                        }
                    }
                }

                if level.folders.isEmpty && level.directFiles.isEmpty {
                    Text("此目录暂无文件")
                        .font(.subheadline)
                        .foregroundColor(.secondary)
                }
            }
            .listStyle(.insetGrouped)
        }
    }

    // MARK: - 顶部路径面包屑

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
        guard !folder.deletablePaths.isEmpty else { return "lock.fill" }
        let selectedCount = folder.deletablePaths.filter { selectedPaths.contains($0) }.count
        if selectedCount == 0 { return "circle" }
        if selectedCount == folder.deletablePaths.count { return "checkmark.circle.fill" }
        return "minus.circle.fill"
    }

    private func toggleFolderSelection(_ folder: DirectoryFolderEntry) {
        let allSelected = !folder.deletablePaths.isEmpty && folder.deletablePaths.allSatisfy { selectedPaths.contains($0) }
        if allSelected {
            for p in folder.deletablePaths { selectedPaths.remove(p) }
        } else {
            for p in folder.deletablePaths { selectedPaths.insert(p) }
        }
    }

    private func toggleItem(_ item: CacheFileItem) {
        guard item.isDeletable else { return }
        if selectedPaths.contains(item.path) {
            selectedPaths.remove(item.path)
        } else {
            selectedPaths.insert(item.path)
        }
    }
}

/// 通用的单文件列表行（用于分类展开与目录浏览，支持小缩略图预览与安全锁标识）
struct FileItemRowView: View {
    let item: CacheFileItem
    let isSelected: Bool
    let onToggleSelect: () -> Void
    let onTapPreview: () -> Void

    @State private var miniThumb: UIImage?
    @State private var videoDuration: String?

    var body: some View {
        HStack(spacing: 10) {
            // 左侧勾选或保护锁
            Button(action: onToggleSelect) {
                if item.isDeletable {
                    Image(systemName: isSelected ? "checkmark.circle.fill" : "circle")
                        .font(.title3)
                        .foregroundColor(isSelected ? .accentColor : .secondary)
                } else {
                    Image(systemName: "lock.shield.fill")
                        .font(.title3)
                        .foregroundColor(.red)
                }
            }
            .buttonStyle(.plain)
            .disabled(!item.isDeletable)

            // 放大清晰的缩略图（QQ/微信视频直接呈现封面画面与时长）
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

                        HStack(spacing: 6) {
                            Text(item.hintLabel)
                                .font(.caption2)
                                .foregroundColor(item.mediaKind.badgeColor)
                                .lineLimit(1)
                        }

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
                miniThumb = await MediaPreviewService.shared.loadThumbnail(for: item, maxPixelSize: 180)
            }
            if item.mediaKind == .video && videoDuration == nil {
                videoDuration = await MediaPreviewService.shared.loadFormattedDuration(for: item)
            }
        }
    }
}
