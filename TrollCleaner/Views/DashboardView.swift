//
//  DashboardView.swift
//  TrollCleaner
//
//  首页「存储体检」仪表盘：展示设备磁盘空间、TrollStore 无沙盒状态、
//  QQ/微信等社交专清直达卡片、以及大体积缓存应用排行。
//

import SwiftUI

struct DashboardView: View {
    @EnvironmentObject private var viewModel: CleanerViewModel
    @EnvironmentObject private var photoViewModel: PhotoCleanerViewModel
    @ObservedObject private var ledger = StorageLedgerStore.shared
    let onJumpToAllApps: () -> Void
    let onJumpToPhotoCleaner: () -> Void

    var body: some View {
        NavigationView {
            ScrollView {
                VStack(spacing: 16) {
                    // 1. TrollStore 权限状态提示条
                    permissionBanner

                    // 2. 存储空间环形仪表盘卡片
                    storageOverviewCard

                    // 2.2 空间暴涨预警横幅（检测到较上次快照暴涨 >=30MB 的应用）
                    if let topAlert = ledger.growthAlerts.first {
                        growthWarningBanner(topAlert)
                    }

                    // 2.5 一键全机安全瘦身 + 4 大旗舰工具快捷矩阵
                    oneTapSafeCleanCard
                    toolboxGridSection

                    // 3. 社交与重点应用专清区（QQ / 微信 / 抖音 / B站等）
                    if !viewModel.prioritySocialApps.isEmpty {
                        socialSpecialSection
                    }

                    // 4. 缓存占用排行榜 Top 10
                    if !viewModel.apps.isEmpty {
                        topCacheAppsSection
                    }
                }
                .padding(.horizontal, 16)
                .padding(.vertical, 12)
            }
            .background(Color(.systemGroupedBackground).ignoresSafeArea())
            .navigationTitle("巨魔清道夫")
            .toolbar {
                ToolbarItem(placement: .navigationBarTrailing) {
                    Button(action: {
                        if viewModel.isScanningApps {
                            viewModel.cancelScan()
                        } else {
                            viewModel.startFullAppScan()
                        }
                    }) {
                        Image(systemName: viewModel.isScanningApps ? "stop.circle.fill" : "arrow.clockwise")
                    }
                }
            }
        }
        .navigationViewStyle(.stack)
    }

    // MARK: - 权限状态条

    private var permissionBanner: some View {
        HStack(spacing: 10) {
            Image(systemName: viewModel.hasTrollStoreAccess ? "checkmark.shield.fill" : "exclamationmark.triangle.fill")
                .font(.title3)
                .foregroundColor(viewModel.hasTrollStoreAccess ? .green : .orange)

            VStack(alignment: .leading, spacing: 2) {
                Text(viewModel.hasTrollStoreAccess ? "TrollStore 无沙盒权限已激活" : "未检测到全容器访问权限")
                    .font(.subheadline.weight(.semibold))
                Text(viewModel.hasTrollStoreAccess
                     ? "已解锁全部应用容器读取与 QQ/微信多媒体穿透预览"
                     : "请通过 TrollStore 安装 .tipa 包以启用完整清理能力")
                    .font(.caption)
                    .foregroundColor(.secondary)
            }
            Spacer()
        }
        .padding(12)
        .background(Color(.secondarySystemGroupedBackground))
        .cornerRadius(14)
    }

    // MARK: - 存储总览卡片

    private var storageOverviewCard: some View {
        VStack(spacing: 16) {
            HStack(spacing: 18) {
                StorageRingView(
                    usedRatio: viewModel.storage.usedRatio,
                    availableText: ByteFormatHelper.string(from: viewModel.storage.availableCapacity),
                    totalText: ByteFormatHelper.string(from: viewModel.storage.totalCapacity),
                    isScanning: viewModel.isScanningApps
                )

                VStack(alignment: .leading, spacing: 10) {
                    statRow(
                        icon: "internaldrive.fill",
                        color: .blue,
                        title: "已用空间",
                        value: ByteFormatHelper.string(from: viewModel.storage.usedCapacity)
                    )
                    statRow(
                        icon: "sparkles",
                        color: .orange,
                        title: "发现可分析缓存",
                        value: ByteFormatHelper.string(from: viewModel.totalEstimatedCacheSize)
                    )
                    statRow(
                        icon: "checkmark.circle.fill",
                        color: .green,
                        title: "本次已释放",
                        value: ByteFormatHelper.string(from: viewModel.totalFreedInSession)
                    )
                }
                Spacer(minLength: 0)
            }

            if viewModel.isScanningApps {
                VStack(spacing: 6) {
                    ProgressView(value: viewModel.scanProgress)
                        .tint(.accentColor)
                    Text(viewModel.scanStatusText)
                        .font(.caption)
                        .foregroundColor(.secondary)
                        .lineLimit(1)
                }
            } else {
                Text(viewModel.scanStatusText)
                    .font(.caption)
                    .foregroundColor(.secondary)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }

            Button(action: {
                if viewModel.isScanningApps {
                    viewModel.cancelScan()
                } else {
                    viewModel.startFullAppScan()
                }
            }) {
                HStack {
                    Image(systemName: viewModel.isScanningApps ? "stop.fill" : "magnifyingglass")
                    Text(viewModel.isScanningApps ? "停止扫描" : "重新扫描全机应用缓存")
                        .fontWeight(.semibold)
                }
                .frame(maxWidth: .infinity)
                .padding(.vertical, 12)
                .background(viewModel.isScanningApps ? Color.orange : Color.accentColor)
                .foregroundColor(.white)
                .cornerRadius(12)
            }
        }
        .padding(16)
        .background(Color(.secondarySystemGroupedBackground))
        .cornerRadius(18)
    }

    private func statRow(icon: String, color: Color, title: String, value: String) -> some View {
        HStack(spacing: 8) {
            Image(systemName: icon)
                .foregroundColor(color)
                .frame(width: 20)
            VStack(alignment: .leading, spacing: 1) {
                Text(title)
                    .font(.caption2)
                    .foregroundColor(.secondary)
                Text(value)
                    .font(.subheadline.weight(.semibold))
                    .foregroundColor(.primary)
            }
        }
    }

    // MARK: - 空间暴涨预警条

    private func growthWarningBanner(_ alert: AppGrowthAlert) -> some View {
        NavigationLink(destination: StorageLedgerView()) {
            HStack(spacing: 10) {
                Image(systemName: "chart.line.uptrend.xyaxis")
                    .font(.title3)
                    .foregroundColor(.red)
                VStack(alignment: .leading, spacing: 2) {
                    Text("空间暴涨预警：\(alert.appName) 暴涨 +\(ByteFormatHelper.string(from: alert.growthBytes))")
                        .font(.subheadline.weight(.semibold))
                        .foregroundColor(.primary)
                        .lineLimit(1)
                    Text("共检测到 \(ledger.growthAlerts.count) 个应用近期大幅增长，点击查看暴涨榜与清理账本")
                        .font(.caption2)
                        .foregroundColor(.secondary)
                        .lineLimit(1)
                }
                Spacer()
                Image(systemName: "chevron.right")
                    .font(.caption2)
                    .foregroundColor(.secondary)
            }
            .padding(12)
            .background(Color.red.opacity(0.1))
            .cornerRadius(14)
        }
        .buttonStyle(.plain)
    }

    // MARK: - 首页一键全机安全瘦身大卡片

    private var oneTapSafeCleanCard: some View {
        NavigationLink(destination: OneTapSafeCleanView()) {
            HStack(spacing: 12) {
                ZStack {
                    RoundedRectangle(cornerRadius: 12, style: .continuous)
                        .fill(
                            LinearGradient(
                                colors: [Color.green, Color.mint],
                                startPoint: .topLeading,
                                endPoint: .bottomTrailing
                            )
                        )
                        .frame(width: 48, height: 48)
                    Image(systemName: "sparkles")
                        .font(.title2)
                        .foregroundColor(.white)
                }

                VStack(alignment: .leading, spacing: 3) {
                    HStack(spacing: 6) {
                        Text("一键全机安全瘦身")
                            .font(.subheadline.weight(.bold))
                            .foregroundColor(.primary)
                        Text("不碰聊天记录")
                            .font(.system(size: 9.5, weight: .bold))
                            .padding(.horizontal, 5)
                            .padding(.vertical, 1.5)
                            .background(Color.green.opacity(0.16))
                            .foregroundColor(.green)
                            .cornerRadius(4)
                    }
                    Text("一次性清空全机 Caches / 小程序离线包 / 开屏广告 / 崩溃日志")
                        .font(.caption)
                        .foregroundColor(.secondary)
                        .lineLimit(1)
                }

                Spacer(minLength: 4)

                Image(systemName: "chevron.right")
                    .font(.caption.weight(.semibold))
                    .foregroundColor(Color(.tertiaryLabel))
            }
            .padding(13)
            .background(Color(.secondarySystemGroupedBackground))
            .cornerRadius(14)
        }
        .buttonStyle(.plain)
    }

    // MARK: - 2x2 旗舰工具箱网格（相册专清 / 大文件雷达 / 孤儿残留 / 清理账本）

    private var toolboxGridSection: some View {
        LazyVGrid(columns: [GridItem(.flexible(), spacing: 10), GridItem(.flexible(), spacing: 10)], spacing: 10) {
            Button(action: onJumpToPhotoCleaner) {
                toolGridTile(
                    icon: "photo.on.rectangle.angled",
                    colors: [.purple, .pink],
                    title: "相册智能清理",
                    subtitle: "去重/表情包/废片/压缩"
                )
            }
            .buttonStyle(.plain)

            NavigationLink(destination: BigFileAndSystemRadarView()) {
                toolGridTile(
                    icon: "flame.fill",
                    colors: [.orange, .red],
                    title: "大文件与系统",
                    subtitle: "≥20MB/OTA/残留IPA"
                )
            }
            .buttonStyle(.plain)

            NavigationLink(destination: OrphanResidueView()) {
                toolGridTile(
                    icon: "folder.badge.minus",
                    colors: [.indigo, .purple],
                    title: "幽灵孤儿残留",
                    subtitle: "已卸载App无主残骸"
                )
            }
            .buttonStyle(.plain)

            NavigationLink(destination: DiskSpaceMapView()) {
                toolGridTile(
                    icon: "chart.pie.fill",
                    colors: [.teal, .blue],
                    title: "硬盘空间透视",
                    subtitle: "彩色占比抓空间黑洞"
                )
            }
            .buttonStyle(.plain)

            NavigationLink(destination: FavoriteFoldersView()) {
                toolGridTile(
                    icon: "star.fill",
                    colors: [.yellow, .orange],
                    title: "常用清理捷径",
                    subtitle: "收藏高频目录一键清"
                )
            }
            .buttonStyle(.plain)

            NavigationLink(destination: StorageLedgerView()) {
                toolGridTile(
                    icon: "chart.bar.doc.horizontal.fill",
                    colors: [.blue, .cyan],
                    title: "账本与暴涨榜",
                    subtitle: ledger.totalHistoricalFreedBytes > 0
                        ? "累计省 \(ByteFormatHelper.string(from: ledger.totalHistoricalFreedBytes))"
                        : "追踪每次清理成果"
                )
            }
            .buttonStyle(.plain)
        }
    }

    private func toolGridTile(icon: String, colors: [Color], title: String, subtitle: String) -> some View {
        HStack(spacing: 10) {
            ZStack {
                RoundedRectangle(cornerRadius: 10, style: .continuous)
                    .fill(LinearGradient(colors: colors, startPoint: .topLeading, endPoint: .bottomTrailing))
                    .frame(width: 38, height: 38)
                Image(systemName: icon)
                    .font(.callout.weight(.semibold))
                    .foregroundColor(.white)
            }
            VStack(alignment: .leading, spacing: 2) {
                Text(title)
                    .font(.subheadline.weight(.semibold))
                    .foregroundColor(.primary)
                    .lineLimit(1)
                Text(subtitle)
                    .font(.caption2)
                    .foregroundColor(.secondary)
                    .lineLimit(1)
            }
            Spacer(minLength: 0)
        }
        .padding(11)
        .background(Color(.secondarySystemGroupedBackground))
        .cornerRadius(13)
    }

    // MARK: - 社交专清入口区

    private var socialSpecialSection: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Label("聊天与热门应用专清", systemImage: "photo.on.rectangle.angled")
                    .font(.headline)
                Spacer()
                Text("支持看图播视频")
                    .font(.caption)
                    .foregroundColor(.accentColor)
            }

            LazyVGrid(columns: [GridItem(.flexible(), spacing: 12), GridItem(.flexible(), spacing: 12)], spacing: 12) {
                ForEach(viewModel.prioritySocialApps) { app in
                    NavigationLink(destination: AppDetailView(app: app)) {
                        VStack(alignment: .leading, spacing: 10) {
                            HStack(spacing: 10) {
                                AppIconView(app: app, size: 42)
                                VStack(alignment: .leading, spacing: 2) {
                                    Text(app.displayName)
                                        .font(.subheadline.weight(.semibold))
                                        .foregroundColor(.primary)
                                        .lineLimit(1)
                                    Text(app.profile.rawValue)
                                        .font(.caption2)
                                        .padding(.horizontal, 6)
                                        .padding(.vertical, 2)
                                        .background(Color.accentColor.opacity(0.14))
                                        .foregroundColor(.accentColor)
                                        .cornerRadius(5)
                                }
                                Spacer(minLength: 0)
                            }

                            HStack {
                                VStack(alignment: .leading, spacing: 2) {
                                    Text("缓存/媒体")
                                        .font(.caption2)
                                        .foregroundColor(.secondary)
                                    Text(ByteFormatHelper.string(from: app.displayCleanableSize))
                                        .font(.callout.weight(.bold))
                                        .foregroundColor(.orange)
                                }
                                Spacer()
                                VStack(alignment: .trailing, spacing: 2) {
                                    Text("总数据")
                                        .font(.caption2)
                                        .foregroundColor(.secondary)
                                    Text(ByteFormatHelper.string(from: app.totalContainerSize))
                                        .font(.caption.weight(.medium))
                                        .foregroundColor(.secondary)
                                }
                            }
                        }
                        .padding(12)
                        .background(Color(.secondarySystemGroupedBackground))
                        .cornerRadius(14)
                    }
                    .buttonStyle(.plain)
                }
            }
        }
    }

    // MARK: - 缓存占用排行榜

    private var topCacheAppsSection: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Label("缓存占用排行", systemImage: "chart.bar.fill")
                    .font(.headline)
                Spacer()
                Button("查看全部 (\(viewModel.apps.count))", action: onJumpToAllApps)
                    .font(.caption.weight(.semibold))
            }

            VStack(spacing: 0) {
                let topApps = Array(viewModel.apps.prefix(10))
                ForEach(Array(topApps.enumerated()), id: \.element.id) { index, app in
                    NavigationLink(destination: AppDetailView(app: app)) {
                        AppRowItemView(app: app)
                            .padding(.horizontal, 12)
                            .padding(.vertical, 10)
                    }
                    .buttonStyle(.plain)

                    if index < topApps.count - 1 {
                        Divider().padding(.leading, 64)
                    }
                }
            }
            .background(Color(.secondarySystemGroupedBackground))
            .cornerRadius(14)
        }
    }
}

/// 通用的单个应用列表行视图
struct AppRowItemView: View {
    let app: AppContainerInfo
    var showChevron: Bool = true

    var body: some View {
        HStack(spacing: 12) {
            AppIconView(app: app, size: 44)

            VStack(alignment: .leading, spacing: 3) {
                HStack(spacing: 6) {
                    Text(app.displayName)
                        .font(.subheadline.weight(.semibold))
                        .foregroundColor(.primary)
                        .lineLimit(1)

                    if app.profile.isSocialPriority {
                        Text(app.profile.rawValue)
                            .font(.system(size: 10, weight: .semibold))
                            .padding(.horizontal, 5)
                            .padding(.vertical, 1.5)
                            .background(Color.blue.opacity(0.14))
                            .foregroundColor(.blue)
                            .cornerRadius(4)
                    }
                }

                Text(subtitleText)
                    .font(.caption)
                    .foregroundColor(.secondary)
                    .lineLimit(1)
            }

            Spacer()

            VStack(alignment: .trailing, spacing: 2) {
                Text(ByteFormatHelper.string(from: app.displayCleanableSize))
                    .font(.subheadline.weight(.bold))
                    .foregroundColor(app.displayCleanableSize > 100 * 1024 * 1024 ? .orange : .primary)

                Text("总 \(ByteFormatHelper.string(from: app.totalContainerSize))")
                    .font(.caption2)
                    .foregroundColor(.secondary)
            }

            if showChevron {
                Image(systemName: "chevron.right")
                    .font(.caption.weight(.semibold))
                    .foregroundColor(Color(.tertiaryLabel))
            }
        }
    }

    private var subtitleText: String {
        if app.isDeepScanned && app.visualMediaCount > 0 {
            return "已深度分析 · 含 \(app.visualMediaCount) 个图/视频"
        }
        return app.bundleIdentifier
    }
}
