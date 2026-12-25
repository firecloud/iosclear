//
//  DuplicateGroupListView.swift
//  TrollCleaner
//
//  重复图片 / 重复视频分组对比清理页：
//  - 每组以横向卡片并排呈现所有重复副本，自动标出「最佳保留」绿色徽章（画质/分辨率最高）
//  - 支持「一键智能勾选全部多余副本」保留每组最佳 1 项，也可手动微调
//  - 点击任意卡片直接全屏高清放大对比或播放视频，确认无误后一键安全移入系统「最近删除」
//

import SwiftUI

struct DuplicateGroupListView: View {
    let isVideoMode: Bool
    @ObservedObject var viewModel: PhotoCleanerViewModel

    @State private var selectedIds: Set<String> = []
    @State private var selectedBytes: Int64 = 0
    @State private var previewItem: PhotoAssetItem?
    @State private var isDeleting: Bool = false
    @State private var resultAlertMessage: String?

    private var groups: [DuplicateMediaGroup] {
        guard let snap = viewModel.snapshot else { return [] }
        return isVideoMode ? snap.duplicateVideoGroups : snap.duplicateImageGroups
    }

    private func resolveSelectedItems() -> [PhotoAssetItem] {
        var map: [String: PhotoAssetItem] = [:]
        for g in groups {
            for item in g.items where selectedIds.contains(item.id) {
                map[item.id] = item
            }
        }
        return Array(map.values)
    }

    var body: some View {
        ZStack(alignment: .bottom) {
            if groups.isEmpty {
                VStack(spacing: 14) {
                    Spacer()
                    Image(systemName: "sparkles")
                        .font(.system(size: 46))
                        .foregroundColor(.green)
                    Text(isVideoMode ? "未检测到重复视频" : "未检测到重复或相似图片")
                        .font(.headline)
                    Text("可在上一页调整查重敏感度后重新扫描")
                        .font(.caption)
                        .foregroundColor(.secondary)
                    Spacer()
                }
                .frame(maxWidth: .infinity)
                .background(Color(.systemGroupedBackground).ignoresSafeArea())
            } else {
                ScrollView {
                    LazyVStack(spacing: 14) {
                        // 顶部智能选择横幅
                        smartSelectBanner

                        ForEach(Array(groups.enumerated()), id: \.element.id) { index, group in
                            duplicateGroupCard(index: index + 1, group: group)
                        }

                        Color.clear.frame(height: 82)
                    }
                    .padding(.horizontal, 14)
                    .padding(.vertical, 12)
                }
                .background(Color(.systemGroupedBackground).ignoresSafeArea())

                bottomCleanBar
            }
        }
        .navigationTitle(isVideoMode ? "重复视频清理" : "重复与相似图片")
        .navigationBarTitleDisplayMode(.inline)
        .onAppear {
            // 初次进入自动智能勾选每组除「最佳保留」外的多余副本，让用户确认后即可一键清理
            if selectedIds.isEmpty && !groups.isEmpty {
                smartSelectAllRedundant()
            }
        }
        .sheet(item: $previewItem) { item in
            PhotoAssetPreviewSheet(item: item) { deleted in
                performDelete(items: [deleted])
            }
        }
        .alert("重复清理结果", isPresented: Binding(
            get: { resultAlertMessage != nil },
            set: { if !$0 { resultAlertMessage = nil } }
        )) {
            Button("好的", role: .cancel) {}
        } message: {
            Text(resultAlertMessage ?? "")
        }
    }

    // MARK: - 顶部智能勾选提示卡片

    private var smartSelectBanner: some View {
        let totalRedundant = groups.reduce(0) { $0 + $1.redundantItems.count }
        let totalReclaimable = groups.reduce(Int64(0)) { $0 + $1.reclaimableBytes }

        return HStack(spacing: 10) {
            Image(systemName: "wand.and.stars")
                .font(.title2)
                .foregroundColor(.accentColor)

            VStack(alignment: .leading, spacing: 2) {
                Text("共 \(groups.count) 组重复 · \(totalRedundant) 个多余副本")
                    .font(.subheadline.weight(.semibold))
                Text("每组已自动标记「最佳保留」（高画质原版），一键可省 \(ByteFormatHelper.string(from: totalReclaimable))")
                    .font(.caption)
                    .foregroundColor(.secondary)
            }

            Spacer()

            Button("智能全选") {
                smartSelectAllRedundant()
            }
            .font(.caption.weight(.semibold))
            .padding(.horizontal, 10)
            .padding(.vertical, 6)
            .background(Color.accentColor.opacity(0.15))
            .foregroundColor(.accentColor)
            .cornerRadius(8)
        }
        .padding(12)
        .background(Color(.secondarySystemGroupedBackground))
        .cornerRadius(14)
    }

    // MARK: - 单组重复横向对比卡片

    private func duplicateGroupCard(index: Int, group: DuplicateMediaGroup) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 8) {
                Text("第 \(index) 组")
                    .font(.subheadline.weight(.bold))

                Text(group.matchKind.rawValue)
                    .font(.caption2.weight(.semibold))
                    .padding(.horizontal, 6)
                    .padding(.vertical, 2)
                    .background(group.matchKind.badgeColor.opacity(0.16))
                    .foregroundColor(group.matchKind.badgeColor)
                    .cornerRadius(5)

                Text("\(group.items.count) 项 · 可省 \(ByteFormatHelper.string(from: group.reclaimableBytes))")
                    .font(.caption)
                    .foregroundColor(.secondary)

                Spacer()

                Button("保留最佳") {
                    let protected = WhitelistStore.shared.protectedIdsSnapshot()
                    for item in group.items {
                        if item.id == group.recommendedKeepId || protected.contains(item.id) {
                            if selectedIds.remove(item.id) != nil {
                                selectedBytes = max(0, selectedBytes - item.fileSize)
                            }
                        } else {
                            if selectedIds.insert(item.id).inserted {
                                selectedBytes += item.fileSize
                            }
                        }
                    }
                }
                .font(.caption.weight(.medium))
            }

            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 10) {
                    ForEach(group.items) { item in
                        let isBest = (item.id == group.recommendedKeepId)
                        let isSelected = selectedIds.contains(item.id)

                        VStack(alignment: .leading, spacing: 5) {
                            ZStack(alignment: .topLeading) {
                                PhotoAssetThumbnailView(item: item, pixelSize: 280)
                                    .frame(width: 132, height: 132)
                                    .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
                                    .overlay(
                                        RoundedRectangle(cornerRadius: 10, style: .continuous)
                                            .stroke(
                                                isSelected ? Color.red : (isBest ? Color.green : Color.clear),
                                                lineWidth: 2.5
                                            )
                                    )
                                    .onTapGesture {
                                        previewItem = item
                                    }

                                // 左上角：最佳保留徽章
                                if isBest {
                                    Text("最佳保留")
                                        .font(.system(size: 10, weight: .bold))
                                        .padding(.horizontal, 6)
                                        .padding(.vertical, 3)
                                        .background(Color.green)
                                        .foregroundColor(.white)
                                        .cornerRadius(6)
                                        .padding(6)
                                }

                                // 右上角：删除勾选圆点
                                VStack {
                                    HStack {
                                        Spacer()
                                        Button(action: { toggleSelect(item) }) {
                                            Image(systemName: isSelected ? "checkmark.circle.fill" : "circle")
                                                .font(.system(size: 22))
                                                .foregroundColor(isSelected ? .red : .white)
                                                .background(
                                                    Circle()
                                                        .fill(isSelected ? Color.white : Color.black.opacity(0.4))
                                                        .padding(2)
                                                )
                                        }
                                        .padding(6)
                                    }
                                    Spacer()
                                    // 左下角：视频时长
                                    if item.isVideo {
                                        HStack {
                                            Text(item.formattedDuration)
                                                .font(.system(size: 10, weight: .bold, design: .rounded))
                                                .padding(.horizontal, 5)
                                                .padding(.vertical, 2)
                                                .background(Color.black.opacity(0.65))
                                                .foregroundColor(.white)
                                                .cornerRadius(4)
                                                .padding(6)
                                            Spacer()
                                        }
                                    }
                                }
                            }
                            .frame(width: 132, height: 132)

                            HStack {
                                Text(item.formattedSize)
                                    .font(.caption.weight(.bold))
                                    .foregroundColor(isSelected ? .red : .primary)
                                Spacer()
                                Text(item.resolutionText)
                                    .font(.caption2)
                                    .foregroundColor(.secondary)
                            }
                            .frame(width: 132)
                        }
                    }
                }
            }
        }
        .padding(12)
        .background(Color(.secondarySystemGroupedBackground))
        .cornerRadius(14)
    }

    // MARK: - 底部一键清理栏

    private var bottomCleanBar: some View {
        HStack(spacing: 12) {
            VStack(alignment: .leading, spacing: 2) {
                Text(selectedIds.isEmpty ? "请勾选多余副本" : "待删 \(selectedIds.count) 个副本")
                    .font(.caption)
                    .foregroundColor(.secondary)
                Text(ByteFormatHelper.string(from: selectedBytes))
                    .font(.headline.weight(.bold))
                    .foregroundColor(selectedIds.isEmpty ? .secondary : .orange)
            }

            Spacer()

            if !selectedIds.isEmpty {
                Button("清空") {
                    selectedIds.removeAll()
                    selectedBytes = 0
                }
                .font(.caption)
                .foregroundColor(.secondary)
            }

            Button(action: { performDelete(items: resolveSelectedItems()) }) {
                HStack(spacing: 6) {
                    if isDeleting {
                        ProgressView().tint(.white).scaleEffect(0.8)
                    } else {
                        Image(systemName: "trash.fill")
                    }
                    Text(isDeleting ? "删除中..." : "清理选中副本")
                        .fontWeight(.semibold)
                }
                .padding(.horizontal, 16)
                .padding(.vertical, 11)
                .background(selectedIds.isEmpty || isDeleting ? Color.gray : Color.red)
                .foregroundColor(.white)
                .cornerRadius(12)
            }
            .disabled(selectedIds.isEmpty || isDeleting)
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 12)
        .background(.ultraThinMaterial)
        .overlay(Divider(), alignment: .top)
    }

    private func toggleSelect(_ item: PhotoAssetItem) {
        guard !WhitelistStore.shared.isProtected(item.id) else { return }
        if selectedIds.contains(item.id) {
            selectedIds.remove(item.id)
            selectedBytes = max(0, selectedBytes - item.fileSize)
        } else {
            selectedIds.insert(item.id)
            selectedBytes += item.fileSize
        }
    }

    private func smartSelectAllRedundant() {
        let protected = WhitelistStore.shared.protectedIdsSnapshot()
        let currentGroups = groups
        Task {
            let (newIds, newBytes) = await Task.detached(priority: .userInitiated) {
                var ids = Set<String>()
                var bytes: Int64 = 0
                for group in currentGroups {
                    for redundant in group.redundantItems where !protected.contains(redundant.id) {
                        if ids.insert(redundant.id).inserted {
                            bytes += redundant.fileSize
                        }
                    }
                }
                return (ids, bytes)
            }.value
            await MainActor.run {
                self.selectedIds = newIds
                self.selectedBytes = newBytes
            }
        }
    }

    private func performDelete(items: [PhotoAssetItem]) {
        guard !items.isEmpty else { return }
        isDeleting = true
        Task {
            do {
                let res = try await viewModel.deletePhotoItems(items)
                await MainActor.run {
                    isDeleting = false
                    for item in items {
                        if selectedIds.remove(item.id) != nil {
                            selectedBytes = max(0, selectedBytes - item.fileSize)
                        }
                    }
                    resultAlertMessage = "已安全将 \(res.count) 个重复副本移入系统「最近删除」，预计释放 \(ByteFormatHelper.string(from: res.freedBytes))。"
                }
            } catch {
                await MainActor.run {
                    isDeleting = false
                    resultAlertMessage = "删除取消或失败：\(error.localizedDescription)"
                }
            }
        }
    }
}
