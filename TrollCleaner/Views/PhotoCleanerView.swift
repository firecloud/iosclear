//
//  PhotoCleanerView.swift
//  TrollCleaner
//
//  「相册清理」主页面：
//  - 相册空间总览与一键扫描
//  - 智能重复图片、重复视频、疑似无意义表情包三大核心专清卡片
//  - 全量相册分类清理（超大视频 / 全部视频 / 屏幕截图 / 屏幕录制 / 实况照片 / 连拍 / 自拍 / 人像）
//

import SwiftUI
import Photos

struct PhotoCleanerView: View {
    @EnvironmentObject private var photoVM: PhotoCleanerViewModel

    var body: some View {
        NavigationView {
            ScrollView {
                VStack(spacing: 16) {
                    if !photoVM.isAuthorized {
                        authorizationCard
                    } else {
                        overviewCard

                        if let snap = photoVM.snapshot {
                            smartDedupeSection(snap: snap)
                            categoryListSection(snap: snap)
                        } else if !photoVM.isScanning {
                            emptyScanPromptCard
                        }
                    }
                }
                .padding(.horizontal, 16)
                .padding(.vertical, 12)
            }
            .background(Color(.systemGroupedBackground).ignoresSafeArea())
            .navigationTitle("相册清理")
            .toolbar {
                ToolbarItem(placement: .navigationBarTrailing) {
                    if photoVM.isAuthorized {
                        Button(action: {
                            if photoVM.isScanning {
                                photoVM.cancelScan()
                            } else {
                                photoVM.startScan()
                            }
                        }) {
                            Image(systemName: photoVM.isScanning ? "stop.circle.fill" : "arrow.clockwise")
                        }
                    }
                }
            }
        }
        .navigationViewStyle(.stack)
        .onAppear {
            photoVM.refreshAuthStatus()
            if photoVM.isAuthorized && photoVM.snapshot == nil && !photoVM.isScanning {
                photoVM.startScan()
            }
        }
    }

    // MARK: - 相册授权引导卡

    private var authorizationCard: some View {
        VStack(spacing: 14) {
            Image(systemName: "photo.on.rectangle.angled")
                .font(.system(size: 48))
                .foregroundColor(.accentColor)

            Text("开启系统相册智能分类与查重")
                .font(.headline)

            Text("授权后可离线扫描手机相册，自动识别重复图片、重复视频、无意义表情包、屏幕截图与超大视频。所有删除操作均安全移入系统「最近删除」，30 天内可随时恢复。")
                .font(.caption)
                .foregroundColor(.secondary)
                .multilineTextAlignment(.center)

            Button(action: {
                if photoVM.authStatus == .denied || photoVM.authStatus == .restricted {
                    if let url = URL(string: UIApplication.openSettingsURLString) {
                        UIApplication.shared.open(url)
                    }
                } else {
                    photoVM.requestAccessAndScan()
                }
            }) {
                Text(photoVM.authStatus == .denied ? "前往系统设置开启相册权限" : "授权并开始扫描相册")
                    .fontWeight(.semibold)
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 12)
                    .background(Color.accentColor)
                    .foregroundColor(.white)
                    .cornerRadius(12)
            }
        }
        .padding(20)
        .background(Color(.secondarySystemGroupedBackground))
        .cornerRadius(16)
    }

    // MARK: - 顶部相册体检总览卡片

    private var overviewCard: some View {
        VStack(spacing: 14) {
            HStack(spacing: 14) {
                VStack(alignment: .leading, spacing: 4) {
                    Text("系统相册总占用")
                        .font(.caption)
                        .foregroundColor(.secondary)
                    Text(ByteFormatHelper.string(from: photoVM.snapshot?.totalLibraryBytes ?? 0))
                        .font(.system(size: 26, weight: .bold, design: .rounded))
                    if let snap = photoVM.snapshot {
                        Text("\(snap.totalPhotosCount) 张照片 · \(snap.totalVideosCount) 条视频")
                            .font(.caption)
                            .foregroundColor(.secondary)
                    } else {
                        Text("等待扫描统计")
                            .font(.caption)
                            .foregroundColor(.secondary)
                    }
                }

                Spacer()

                VStack(alignment: .trailing, spacing: 4) {
                    Text("重复可释放")
                        .font(.caption)
                        .foregroundColor(.secondary)
                    let dupBytes = (photoVM.snapshot?.duplicateImageReclaimableBytes ?? 0) +
                        (photoVM.snapshot?.duplicateVideoReclaimableBytes ?? 0)
                    Text(ByteFormatHelper.string(from: dupBytes))
                        .font(.title3.weight(.bold))
                        .foregroundColor(.orange)
                    if photoVM.totalFreedBytesInSession > 0 {
                        Text("已清理 \(ByteFormatHelper.string(from: photoVM.totalFreedBytesInSession))")
                            .font(.caption2.weight(.semibold))
                            .foregroundColor(.green)
                    }
                }
            }

            // 查重敏感度选择
            HStack {
                Text("查重敏感度")
                    .font(.caption)
                    .foregroundColor(.secondary)
                Spacer()
                Picker("查重敏感度", selection: $photoVM.sensitivity) {
                    ForEach(DuplicateSensitivity.allCases) { s in
                        Text(s.rawValue).tag(s)
                    }
                }
                .pickerStyle(.menu)
                .font(.caption.weight(.semibold))
            }

            if photoVM.isScanning {
                VStack(spacing: 6) {
                    ProgressView(value: photoVM.progress.progress)
                        .tint(.accentColor)
                    HStack {
                        Text(photoVM.progress.stageText)
                            .font(.caption.weight(.medium))
                        Spacer()
                        Text(photoVM.progress.detailText)
                            .font(.caption2)
                            .foregroundColor(.secondary)
                            .lineLimit(1)
                    }
                }
            }

            Button(action: {
                if photoVM.isScanning {
                    photoVM.cancelScan()
                } else {
                    photoVM.startScan()
                }
            }) {
                HStack {
                    Image(systemName: photoVM.isScanning ? "stop.fill" : "sparkles")
                    Text(photoVM.isScanning ? "停止扫描" : (photoVM.snapshot == nil ? "开始扫描相册分类与查重" : "重新扫描相册"))
                        .fontWeight(.semibold)
                }
                .frame(maxWidth: .infinity)
                .padding(.vertical, 11)
                .background(photoVM.isScanning ? Color.orange : Color.accentColor)
                .foregroundColor(.white)
                .cornerRadius(12)
            }
        }
        .padding(16)
        .background(Color(.secondarySystemGroupedBackground))
        .cornerRadius(16)
    }

    private var emptyScanPromptCard: some View {
        VStack(spacing: 8) {
            Image(systemName: "photo.on.rectangle.angled")
                .font(.largeTitle)
                .foregroundColor(.secondary)
            Text("点击上方按钮扫描系统相册，自动揪出重复图片、重复视频与无意义表情包")
                .font(.caption)
                .foregroundColor(.secondary)
                .multilineTextAlignment(.center)
        }
        .frame(maxWidth: .infinity)
        .padding(24)
        .background(Color(.secondarySystemGroupedBackground))
        .cornerRadius(14)
    }

    // MARK: - 智能查重与表情包专清区

    private func smartDedupeSection(snap: PhotoLibraryScanSnapshot) -> some View {
        let memeSummary = photoVM.categorySummary(for: .memes)
        let badSummary = photoVM.categorySummary(for: .badQuality)
        return VStack(alignment: .leading, spacing: 10) {
            Label("智能重复、表情包与废片专清", systemImage: "wand.and.stars")
                .font(.headline)

            // 1. 重复与相似图片
            NavigationLink(destination: DuplicateGroupListView(isVideoMode: false, viewModel: photoVM)) {
                highlightCard(
                    icon: "square.on.square",
                    color: .blue,
                    title: "重复与相似图片",
                    subtitle: snap.duplicateImageGroups.isEmpty
                        ? "未发现重复图片"
                        : "发现 \(snap.duplicateImageGroups.count) 组 · \(snap.duplicateImageRedundantCount) 张多余副本",
                    sizeText: ByteFormatHelper.string(from: snap.duplicateImageReclaimableBytes),
                    badgeText: snap.duplicateImageGroups.isEmpty ? nil : "智能保留最佳"
                )
            }
            .buttonStyle(.plain)

            // 2. 重复视频
            NavigationLink(destination: DuplicateGroupListView(isVideoMode: true, viewModel: photoVM)) {
                highlightCard(
                    icon: "film.fill",
                    color: .pink,
                    title: "重复视频（含转发压缩版）",
                    subtitle: snap.duplicateVideoGroups.isEmpty
                        ? "未发现重复视频"
                        : "发现 \(snap.duplicateVideoGroups.count) 组 · \(snap.duplicateVideoRedundantCount) 条多余副本",
                    sizeText: ByteFormatHelper.string(from: snap.duplicateVideoReclaimableBytes),
                    badgeText: snap.duplicateVideoGroups.isEmpty ? nil : "保留高清原版"
                )
            }
            .buttonStyle(.plain)

            // 3. 无意义表情包 / 斗图识别
            NavigationLink(destination: PhotoCategoryDetailView(categoryType: .memes, viewModel: photoVM)) {
                highlightCard(
                    icon: "face.smiling.fill",
                    color: .orange,
                    title: "疑似无意义表情包 / 斗图",
                    subtitle: (memeSummary?.items.isEmpty ?? true)
                        ? "未发现明显表情包或斗图"
                        : "智能检出 \(memeSummary?.items.count ?? 0) 张（GIF/熊猫头/梗图/贴纸）",
                    sizeText: ByteFormatHelper.string(from: memeSummary?.totalSize ?? 0),
                    badgeText: "视觉智能识别"
                )
            }
            .buttonStyle(.plain)

            // 4. 模糊 / 口袋全黑 / 过曝废片识别
            NavigationLink(destination: PhotoCategoryDetailView(categoryType: .badQuality, viewModel: photoVM)) {
                highlightCard(
                    icon: "eye.slash.fill",
                    color: .purple,
                    title: "模糊、手抖与全黑废片",
                    subtitle: (badSummary?.items.isEmpty ?? true)
                        ? "未发现明显糊片或口袋全黑误拍"
                        : "智能检出 \(badSummary?.items.count ?? 0) 张低质量废片",
                    sizeText: ByteFormatHelper.string(from: badSummary?.totalSize ?? 0),
                    badgeText: "清晰度评估"
                )
            }
            .buttonStyle(.plain)
        }
    }

    private func highlightCard(
        icon: String,
        color: Color,
        title: String,
        subtitle: String,
        sizeText: String,
        badgeText: String?
    ) -> some View {
        HStack(spacing: 12) {
            ZStack {
                RoundedRectangle(cornerRadius: 12, style: .continuous)
                    .fill(color.opacity(0.16))
                    .frame(width: 48, height: 48)
                Image(systemName: icon)
                    .font(.title3)
                    .foregroundColor(color)
            }

            VStack(alignment: .leading, spacing: 3) {
                HStack(spacing: 6) {
                    Text(title)
                        .font(.subheadline.weight(.semibold))
                        .foregroundColor(.primary)
                    if let badge = badgeText {
                        Text(badge)
                            .font(.system(size: 9.5, weight: .semibold))
                            .padding(.horizontal, 5)
                            .padding(.vertical, 1.5)
                            .background(color.opacity(0.14))
                            .foregroundColor(color)
                            .cornerRadius(4)
                    }
                }
                Text(subtitle)
                    .font(.caption)
                    .foregroundColor(.secondary)
                    .lineLimit(1)
            }

            Spacer(minLength: 4)

            VStack(alignment: .trailing, spacing: 2) {
                Text(sizeText)
                    .font(.subheadline.weight(.bold))
                    .foregroundColor(.orange)
                Image(systemName: "chevron.right")
                    .font(.caption2)
                    .foregroundColor(.secondary)
            }
        }
        .padding(12)
        .background(Color(.secondarySystemGroupedBackground))
        .cornerRadius(14)
    }

    // MARK: - 相册分类清理列表

    private func categoryListSection(snap: PhotoLibraryScanSnapshot) -> some View {
        let regularCategories = snap.categories.filter { $0.type != .memes && $0.type != .badQuality }
        return VStack(alignment: .leading, spacing: 10) {
            Label("相册分类清理", systemImage: "folder.fill")
                .font(.headline)

            VStack(spacing: 0) {
                ForEach(Array(regularCategories.enumerated()), id: \.element.id) { idx, cat in
                    NavigationLink(destination: PhotoCategoryDetailView(categoryType: cat.type, viewModel: photoVM)) {
                        HStack(spacing: 12) {
                            Image(systemName: cat.type.systemIcon)
                                .font(.title3)
                                .foregroundColor(cat.type.tintColor)
                                .frame(width: 30)

                            VStack(alignment: .leading, spacing: 2) {
                                Text(cat.type.rawValue)
                                    .font(.subheadline.weight(.semibold))
                                    .foregroundColor(.primary)
                                Text("\(cat.items.count) 项 · \(cat.type.subtitle)")
                                    .font(.caption2)
                                    .foregroundColor(.secondary)
                                    .lineLimit(1)
                            }

                            Spacer(minLength: 4)

                            Text(ByteFormatHelper.string(from: cat.totalSize))
                                .font(.subheadline.weight(.bold))
                                .foregroundColor(cat.totalSize > 200 * 1024 * 1024 ? .orange : .primary)

                            Image(systemName: "chevron.right")
                                .font(.caption)
                                .foregroundColor(Color(.tertiaryLabel))
                        }
                        .padding(.horizontal, 12)
                        .padding(.vertical, 11)
                    }
                    .buttonStyle(.plain)

                    if idx < regularCategories.count - 1 {
                        Divider().padding(.leading, 54)
                    }
                }
            }
            .background(Color(.secondarySystemGroupedBackground))
            .cornerRadius(14)
        }
    }
}
