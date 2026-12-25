//
//  DiskSpaceMapView.swift
//  TrollCleaner
//
//  SpaceSniffer / DaisyDisk 风格「硬盘空间透视图」（v2.2.0）：
//  - 顶部彩色分段横向堆叠占比条（直观展示 Top 大户 App、其他 App、系统与相册、剩余可用空间占比）
//  - 双栏视觉占比色块卡片 + 详细占比进度条，点击任意 App 直达深度分析清理页
//

import SwiftUI

struct DiskSpaceMapView: View {
    @EnvironmentObject private var viewModel: CleanerViewModel

    private let palette: [Color] = [
        .blue, .pink, .orange, .purple, .teal, .indigo, .mint, .red
    ]

    private var sortedAppsByTotal: [AppContainerInfo] {
        viewModel.apps.sorted { $0.totalContainerSize > $1.totalContainerSize }
    }

    private var totalCapacity: Int64 {
        max(1, viewModel.storage.totalCapacity)
    }

    private var topSixApps: [AppContainerInfo] {
        Array(sortedAppsByTotal.prefix(6))
    }

    private var otherAppsBytes: Int64 {
        sortedAppsByTotal.dropFirst(6).reduce(0) { $0 + $1.totalContainerSize }
    }

    private var systemAndPhotosBytes: Int64 {
        let allApps = viewModel.totalAppsDataSize
        return max(0, viewModel.storage.usedCapacity - allApps)
    }

    var body: some View {
        ScrollView {
            VStack(spacing: 16) {
                // 1. 整机容量横向堆叠透视条
                wholeDiskBarCard

                // 2. Top 应用彩色面积色块网格（Treemap 风格）
                if !topSixApps.isEmpty {
                    topAppColorBlocksSection
                }

                // 3. 全部应用占用占比排行榜
                if !sortedAppsByTotal.isEmpty {
                    allAppsBreakdownSection
                }
            }
            .padding(16)
        }
        .background(Color(.systemGroupedBackground).ignoresSafeArea())
        .navigationTitle("硬盘空间透视")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .navigationBarTrailing) {
                Button(action: { viewModel.startFullAppScan() }) {
                    Image(systemName: "arrow.clockwise")
                }
                .disabled(viewModel.isScanningApps)
            }
        }
    }

    // MARK: - 整机堆叠占比条

    private var wholeDiskBarCard: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                VStack(alignment: .leading, spacing: 2) {
                    Text("整机存储分布透视")
                        .font(.headline)
                    Text("已用 \(ByteFormatHelper.string(from: viewModel.storage.usedCapacity)) / 共 \(ByteFormatHelper.string(from: viewModel.storage.totalCapacity))")
                        .font(.caption)
                        .foregroundColor(.secondary)
                }
                Spacer()
                Text("剩 \(ByteFormatHelper.string(from: viewModel.storage.availableCapacity))")
                    .font(.subheadline.weight(.bold))
                    .foregroundColor(.green)
            }

            // 多彩比例堆叠条
            GeometryReader { geo in
                let w = max(1, geo.size.width)
                HStack(spacing: 1.5) {
                    ForEach(Array(topSixApps.enumerated()), id: \.element.id) { idx, app in
                        let frac = max(0.012, Double(app.totalContainerSize) / Double(totalCapacity))
                        Rectangle()
                            .fill(palette[idx % palette.count])
                            .frame(width: max(4, w * CGFloat(frac)))
                    }
                    if otherAppsBytes > 0 {
                        let frac = Double(otherAppsBytes) / Double(totalCapacity)
                        Rectangle()
                            .fill(Color.cyan)
                            .frame(width: max(4, w * CGFloat(frac)))
                    }
                    if systemAndPhotosBytes > 0 {
                        let frac = Double(systemAndPhotosBytes) / Double(totalCapacity)
                        Rectangle()
                            .fill(Color(.systemGray3))
                            .frame(width: max(4, w * CGFloat(frac)))
                    }
                    Rectangle()
                        .fill(Color(.systemGray5))
                }
                .frame(height: 24)
                .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
            }
            .frame(height: 24)

            // 图例说明
            LazyVGrid(columns: [GridItem(.flexible()), GridItem(.flexible())], alignment: .leading, spacing: 6) {
                ForEach(Array(topSixApps.enumerated()), id: \.element.id) { idx, app in
                    legendDot(color: palette[idx % palette.count], name: app.displayName, size: app.totalContainerSize)
                }
                if otherAppsBytes > 0 {
                    legendDot(color: .cyan, name: "其余应用", size: otherAppsBytes)
                }
                legendDot(color: Color(.systemGray3), name: "系统/相册/其他", size: systemAndPhotosBytes)
            }
        }
        .padding(16)
        .background(Color(.secondarySystemGroupedBackground))
        .cornerRadius(16)
    }

    private func legendDot(color: Color, name: String, size: Int64) -> some View {
        HStack(spacing: 6) {
            Circle().fill(color).frame(width: 8, height: 8)
            Text(name)
                .font(.caption2)
                .foregroundColor(.primary)
                .lineLimit(1)
            Spacer(minLength: 2)
            Text(ByteFormatHelper.string(from: size))
                .font(.caption2.weight(.semibold))
                .foregroundColor(.secondary)
        }
    }

    // MARK: - Top 大户色块图

    private var topAppColorBlocksSection: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("空间黑洞 Top 6（点击直接钻取清理）")
                .font(.headline)

            LazyVGrid(columns: [GridItem(.flexible(), spacing: 10), GridItem(.flexible(), spacing: 10)], spacing: 10) {
                ForEach(Array(topSixApps.enumerated()), id: \.element.id) { idx, app in
                    let color = palette[idx % palette.count]
                    let pct = Double(app.totalContainerSize) / Double(totalCapacity) * 100.0

                    NavigationLink(destination: AppDetailView(app: app)) {
                        VStack(alignment: .leading, spacing: 10) {
                            HStack(spacing: 8) {
                                AppIconView(app: app, size: 34)
                                VStack(alignment: .leading, spacing: 1) {
                                    Text(app.displayName)
                                        .font(.subheadline.weight(.bold))
                                        .foregroundColor(.white)
                                        .lineLimit(1)
                                    Text(String(format: "占整机 %.1f%%", pct))
                                        .font(.caption2)
                                        .foregroundColor(.white.opacity(0.85))
                                }
                                Spacer(minLength: 0)
                            }

                            VStack(alignment: .leading, spacing: 2) {
                                Text(ByteFormatHelper.string(from: app.totalContainerSize))
                                    .font(.title3.weight(.bold))
                                    .foregroundColor(.white)
                                Text("可清缓存约 \(ByteFormatHelper.string(from: app.displayCleanableSize))")
                                    .font(.caption2)
                                    .foregroundColor(.white.opacity(0.85))
                                    .lineLimit(1)
                            }
                        }
                        .padding(13)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .background(
                            LinearGradient(
                                colors: [color.opacity(0.92), color.opacity(0.72)],
                                startPoint: .topLeading,
                                endPoint: .bottomTrailing
                            )
                        )
                        .cornerRadius(14)
                    }
                    .buttonStyle(.plain)
                }
            }
        }
    }

    // MARK: - 全量应用占比条

    private var allAppsBreakdownSection: some View {
        let maxAppSize = max(Int64(1), sortedAppsByTotal.first?.totalContainerSize ?? 1)
        return VStack(alignment: .leading, spacing: 10) {
            Text("全机应用体积占比明细 (\(sortedAppsByTotal.count))")
                .font(.headline)

            VStack(spacing: 10) {
                ForEach(Array(sortedAppsByTotal.prefix(30).enumerated()), id: \.element.id) { idx, app in
                    let ratio = min(1.0, max(0.03, Double(app.totalContainerSize) / Double(maxAppSize)))
                    let barColor = palette[idx % palette.count]

                    NavigationLink(destination: AppDetailView(app: app)) {
                        VStack(alignment: .leading, spacing: 6) {
                            HStack(spacing: 10) {
                                AppIconView(app: app, size: 30)
                                Text(app.displayName)
                                    .font(.subheadline.weight(.medium))
                                    .foregroundColor(.primary)
                                    .lineLimit(1)
                                Spacer()
                                Text(ByteFormatHelper.string(from: app.totalContainerSize))
                                    .font(.subheadline.weight(.bold))
                                    .foregroundColor(.primary)
                            }

                            GeometryReader { geo in
                                ZStack(alignment: .leading) {
                                    RoundedRectangle(cornerRadius: 4)
                                        .fill(Color(.systemGray5))
                                    RoundedRectangle(cornerRadius: 4)
                                        .fill(barColor)
                                        .frame(width: geo.size.width * CGFloat(ratio))
                                }
                            }
                            .frame(height: 7)
                        }
                        .padding(12)
                        .background(Color(.secondarySystemGroupedBackground))
                        .cornerRadius(12)
                    }
                    .buttonStyle(.plain)
                }
            }
        }
    }
}
