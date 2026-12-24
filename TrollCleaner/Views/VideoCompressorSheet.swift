//
//  VideoCompressorSheet.swift
//  TrollCleaner
//
//  珍贵大视频 HEVC (H.265) 硬件压缩瘦身面板：
//  - 选择编码预设（HEVC 1080p / HEVC 720p / H.264 1080p）
//  - 实时进度条 + 压缩前后体积对比 + 节省百分比
//  - 支持压缩后直接内置播放核验画质，满意后一键「保存并替换原视频」（完整保留原拍摄日期与 GPS）
//

import SwiftUI
import AVKit

struct VideoCompressorSheet: View {
    let item: PhotoAssetItem
    @ObservedObject var photoVM: PhotoCleanerViewModel
    let onReplacedOriginal: () -> Void

    @Environment(\.dismiss) private var dismiss
    @StateObject private var compressor = VideoCompressorController()

    @State private var selectedPreset: VideoCompressionPreset = .hevc1080p
    @State private var previewPlayer: AVPlayer?
    @State private var resultAlertText: String?

    var body: some View {
        NavigationView {
            ScrollView {
                VStack(spacing: 16) {
                    // 原视频信息卡
                    HStack(spacing: 12) {
                        PhotoAssetThumbnailView(item: item, pixelSize: 160)
                            .frame(width: 72, height: 72)
                            .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))

                        VStack(alignment: .leading, spacing: 4) {
                            Text("原视频体积：\(item.formattedSize)")
                                .font(.headline)
                            Text("分辨率 \(item.resolutionText) · 时长 \(item.formattedDuration)")
                                .font(.caption)
                                .foregroundColor(.secondary)
                            Text("压缩将完整保留拍摄时间、GPS 定位与收藏星标")
                                .font(.caption2)
                                .foregroundColor(.green)
                        }
                        Spacer()
                    }
                    .padding(14)
                    .background(Color(.secondarySystemGroupedBackground))
                    .cornerRadius(14)

                    // 压缩预设选择
                    if compressor.outcome == nil {
                        VStack(alignment: .leading, spacing: 10) {
                            Text("选择硬件压缩方案")
                                .font(.subheadline.weight(.semibold))

                            ForEach(VideoCompressionPreset.allCases) { preset in
                                Button(action: { selectedPreset = preset }) {
                                    HStack(spacing: 10) {
                                        Image(systemName: selectedPreset == preset ? "largecircle.fill.circle" : "circle")
                                            .foregroundColor(selectedPreset == preset ? .accentColor : .secondary)
                                        VStack(alignment: .leading, spacing: 2) {
                                            Text(preset.rawValue)
                                                .font(.subheadline.weight(.medium))
                                                .foregroundColor(.primary)
                                            Text(preset.shortNote)
                                                .font(.caption2)
                                                .foregroundColor(.secondary)
                                        }
                                        Spacer()
                                    }
                                    .padding(10)
                                    .background(selectedPreset == preset ? Color.accentColor.opacity(0.1) : Color(.tertiarySystemGroupedBackground))
                                    .cornerRadius(10)
                                }
                                .buttonStyle(.plain)
                                .disabled(compressor.isCompressing)
                            }
                        }
                        .padding(14)
                        .background(Color(.secondarySystemGroupedBackground))
                        .cornerRadius(14)
                    }

                    // 进度条
                    if compressor.isCompressing {
                        VStack(spacing: 10) {
                            ProgressView(value: compressor.progress)
                                .tint(.accentColor)
                            HStack {
                                Text(compressor.statusText)
                                    .font(.caption)
                                    .foregroundColor(.secondary)
                                Spacer()
                                Text("\(Int(compressor.progress * 100))%")
                                    .font(.caption.weight(.bold))
                            }
                        }
                        .padding(14)
                        .background(Color(.secondarySystemGroupedBackground))
                        .cornerRadius(14)
                    }

                    // 错误提示
                    if let err = compressor.errorMessage {
                        Text(err)
                            .font(.caption)
                            .foregroundColor(.red)
                            .padding(12)
                            .frame(maxWidth: .infinity)
                            .background(Color.red.opacity(0.1))
                            .cornerRadius(10)
                    }

                    // 压缩成功对比 & 预览区
                    if let out = compressor.outcome {
                        VStack(spacing: 12) {
                            HStack {
                                VStack(spacing: 3) {
                                    Text("原体积")
                                        .font(.caption2)
                                        .foregroundColor(.secondary)
                                    Text(ByteFormatHelper.string(from: out.originalBytes))
                                        .font(.subheadline.weight(.bold))
                                        .strikethrough()
                                        .foregroundColor(.secondary)
                                }
                                .frame(maxWidth: .infinity)

                                Image(systemName: "arrow.right")
                                    .foregroundColor(.green)

                                VStack(spacing: 3) {
                                    Text("压缩后")
                                        .font(.caption2)
                                        .foregroundColor(.secondary)
                                    Text(ByteFormatHelper.string(from: out.compressedBytes))
                                        .font(.title3.weight(.bold))
                                        .foregroundColor(.green)
                                }
                                .frame(maxWidth: .infinity)

                                VStack(spacing: 3) {
                                    Text("立省空间")
                                        .font(.caption2)
                                        .foregroundColor(.secondary)
                                    Text("-\(out.savedPercentage)% (\(ByteFormatHelper.string(from: out.savedBytes)))")
                                        .font(.subheadline.weight(.bold))
                                        .foregroundColor(.orange)
                                }
                                .frame(maxWidth: .infinity)
                            }

                            if let player = previewPlayer {
                                VideoPlayer(player: player)
                                    .frame(height: 220)
                                    .cornerRadius(12)
                            }
                        }
                        .padding(14)
                        .background(Color(.secondarySystemGroupedBackground))
                        .cornerRadius(14)
                        .onAppear {
                            previewPlayer = AVPlayer(url: out.outputURL)
                        }

                        // 操作按钮
                        VStack(spacing: 10) {
                            Button(action: { commitSave(deleteOriginal: true) }) {
                                HStack {
                                    if compressor.isReplacingOriginal {
                                        ProgressView().tint(.white).scaleEffect(0.85)
                                    } else {
                                        Image(systemName: "checkmark.circle.fill")
                                    }
                                    Text("保存新视频并替换原视频（省 \(ByteFormatHelper.string(from: out.savedBytes))）")
                                        .fontWeight(.semibold)
                                }
                                .frame(maxWidth: .infinity)
                                .padding(.vertical, 13)
                                .background(Color.green)
                                .foregroundColor(.white)
                                .cornerRadius(12)
                            }
                            .disabled(compressor.isReplacingOriginal)

                            Button(action: { commitSave(deleteOriginal: false) }) {
                                Text("仅保存副本（保留原视频）")
                                    .font(.subheadline.weight(.medium))
                                    .frame(maxWidth: .infinity)
                                    .padding(.vertical, 11)
                                    .background(Color(.secondarySystemGroupedBackground))
                                    .foregroundColor(.accentColor)
                                    .cornerRadius(12)
                            }
                            .disabled(compressor.isReplacingOriginal)
                        }
                    } else {
                        Button(action: {
                            if compressor.isCompressing {
                                compressor.cancel()
                            } else {
                                compressor.startCompression(for: item, preset: selectedPreset)
                            }
                        }) {
                            HStack {
                                Image(systemName: compressor.isCompressing ? "stop.fill" : "wand.and.stars")
                                Text(compressor.isCompressing ? "取消转码" : "开始硬件压缩瘦身")
                                    .fontWeight(.semibold)
                            }
                            .frame(maxWidth: .infinity)
                            .padding(.vertical, 13)
                            .background(compressor.isCompressing ? Color.orange : Color.accentColor)
                            .foregroundColor(.white)
                            .cornerRadius(12)
                        }
                    }
                }
                .padding(16)
            }
            .background(Color(.systemGroupedBackground).ignoresSafeArea())
            .navigationTitle("视频压缩瘦身")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .navigationBarLeading) {
                    Button("关闭") {
                        previewPlayer?.pause()
                        compressor.cancel()
                        compressor.cleanupTempOutput()
                        dismiss()
                    }
                }
            }
            .alert("处理完成", isPresented: Binding(
                get: { resultAlertText != nil },
                set: { if !$0 { resultAlertText = nil } }
            )) {
                Button("完成") {
                    dismiss()
                }
            } message: {
                Text(resultAlertText ?? "")
            }
        }
        .navigationViewStyle(.stack)
        .onDisappear {
            previewPlayer?.pause()
            compressor.cancel()
            compressor.cleanupTempOutput()
        }
    }

    private func commitSave(deleteOriginal: Bool) {
        previewPlayer?.pause()
        Task {
            do {
                let saved = try await compressor.saveAndReplaceOriginal(
                    originalItem: item,
                    deleteOriginal: deleteOriginal,
                    photoVM: photoVM
                )
                await MainActor.run {
                    if deleteOriginal {
                        onReplacedOriginal()
                        resultAlertText = "压缩版已写入系统相册（完整保留原拍摄日期与位置），原大视频已安全移入「最近删除」，净省空间 \(ByteFormatHelper.string(from: saved))！"
                    } else {
                        resultAlertText = "已将压缩后的新视频保存到系统相册，原视频保持不变。"
                    }
                }
            } catch {
                await MainActor.run {
                    compressor.errorMessage = "保存失败：\(error.localizedDescription)"
                }
            }
        }
    }
}
