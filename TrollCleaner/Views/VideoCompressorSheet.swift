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

/// 微信 / QQ 缓存大视频 HEVC 压缩瘦身面板（压小后存进系统相册并可选直接删除原占空间缓存）
struct CacheVideoCompressorSheet: View {
    let item: CacheFileItem
    let onDeletedOriginalCache: () -> Void

    @Environment(\.dismiss) private var dismiss
    @StateObject private var compressor = VideoCompressorController()

    @State private var selectedPreset: VideoCompressionPreset = .hevc1080p
    @State private var previewPlayer: AVPlayer?
    @State private var resultAlertText: String?

    var body: some View {
        NavigationView {
            ScrollView {
                VStack(spacing: 16) {
                    VStack(alignment: .leading, spacing: 6) {
                        Text("聊天缓存视频瘦身")
                            .font(.headline)
                        Text("原缓存体积：\(item.formattedSize) · \(item.fileName)")
                            .font(.caption)
                            .foregroundColor(.secondary)
                            .lineLimit(2)
                        Text("硬件转码压小后可一键保存到系统相册并删除原聊天缓存，珍贵视频不丢失且立省 60%~80% 空间。")
                            .font(.caption2)
                            .foregroundColor(.green)
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(14)
                    .background(Color(.secondarySystemGroupedBackground))
                    .cornerRadius(14)

                    if compressor.outcome == nil {
                        VStack(alignment: .leading, spacing: 10) {
                            Text("选择压缩预设")
                                .font(.subheadline.weight(.semibold))
                            ForEach(VideoCompressionPreset.allCases) { preset in
                                Button(action: { selectedPreset = preset }) {
                                    HStack(spacing: 10) {
                                        Image(systemName: selectedPreset == preset ? "largecircle.fill.circle" : "circle")
                                            .foregroundColor(selectedPreset == preset ? .accentColor : .secondary)
                                        VStack(alignment: .leading, spacing: 2) {
                                            Text(preset.rawValue).font(.subheadline.weight(.medium)).foregroundColor(.primary)
                                            Text(preset.shortNote).font(.caption2).foregroundColor(.secondary)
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

                    if compressor.isCompressing {
                        VStack(spacing: 8) {
                            ProgressView(value: compressor.progress).tint(.accentColor)
                            HStack {
                                Text(compressor.statusText).font(.caption).foregroundColor(.secondary)
                                Spacer()
                                Text("\(Int(compressor.progress * 100))%").font(.caption.weight(.bold))
                            }
                        }
                        .padding(14)
                        .background(Color(.secondarySystemGroupedBackground))
                        .cornerRadius(14)
                    }

                    if let err = compressor.errorMessage {
                        Text(err).font(.caption).foregroundColor(.red).padding(10)
                    }

                    if let out = compressor.outcome {
                        VStack(spacing: 12) {
                            HStack {
                                VStack(spacing: 3) {
                                    Text("原缓存").font(.caption2).foregroundColor(.secondary)
                                    Text(ByteFormatHelper.string(from: out.originalBytes)).font(.subheadline.weight(.bold)).strikethrough().foregroundColor(.secondary)
                                }.frame(maxWidth: .infinity)
                                Image(systemName: "arrow.right").foregroundColor(.green)
                                VStack(spacing: 3) {
                                    Text("压缩后").font(.caption2).foregroundColor(.secondary)
                                    Text(ByteFormatHelper.string(from: out.compressedBytes)).font(.title3.weight(.bold)).foregroundColor(.green)
                                }.frame(maxWidth: .infinity)
                                VStack(spacing: 3) {
                                    Text("净省").font(.caption2).foregroundColor(.secondary)
                                    Text("-\(out.savedPercentage)%").font(.subheadline.weight(.bold)).foregroundColor(.orange)
                                }.frame(maxWidth: .infinity)
                            }
                            if let player = previewPlayer {
                                VideoPlayer(player: player).frame(height: 220).cornerRadius(12)
                            }
                        }
                        .padding(14)
                        .background(Color(.secondarySystemGroupedBackground))
                        .cornerRadius(14)
                        .onAppear { previewPlayer = AVPlayer(url: out.outputURL) }

                        Button(action: { commitCacheSave(deleteOriginal: true) }) {
                            HStack {
                                if compressor.isReplacingOriginal { ProgressView().tint(.white).scaleEffect(0.85) }
                                else { Image(systemName: "checkmark.circle.fill") }
                                Text("存相册并删除原聊天缓存（省 \(ByteFormatHelper.string(from: out.savedBytes))）")
                                    .fontWeight(.semibold)
                            }
                            .frame(maxWidth: .infinity)
                            .padding(.vertical, 13)
                            .background(Color.green)
                            .foregroundColor(.white)
                            .cornerRadius(12)
                        }
                        .disabled(compressor.isReplacingOriginal)

                        Button(action: { commitCacheSave(deleteOriginal: false) }) {
                            Text("仅存压缩版到相册（保留原缓存）")
                                .font(.subheadline.weight(.medium))
                                .frame(maxWidth: .infinity)
                                .padding(.vertical, 11)
                                .background(Color(.secondarySystemGroupedBackground))
                                .foregroundColor(.accentColor)
                                .cornerRadius(12)
                        }
                        .disabled(compressor.isReplacingOriginal)
                    } else {
                        Button(action: {
                            if compressor.isCompressing {
                                compressor.cancel()
                            } else {
                                compressor.startCacheVideoCompression(for: item, preset: selectedPreset)
                            }
                        }) {
                            HStack {
                                Image(systemName: compressor.isCompressing ? "stop.fill" : "wand.and.stars")
                                Text(compressor.isCompressing ? "取消压缩" : "开始硬件压缩瘦身")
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
            .navigationTitle("聊天视频压缩瘦身")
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
                Button("完成") { dismiss() }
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

    private func commitCacheSave(deleteOriginal: Bool) {
        previewPlayer?.pause()
        Task {
            do {
                let saved = try await compressor.saveCompressedCacheVideo(
                    originalItem: item,
                    deleteOriginalCache: deleteOriginal
                )
                await MainActor.run {
                    if deleteOriginal {
                        onDeletedOriginalCache()
                        resultAlertText = "压缩后的高清视频已保存到系统相册，原聊天缓存已清除，净省 \(ByteFormatHelper.string(from: saved))！"
                    } else {
                        resultAlertText = "压缩版视频已保存到系统相册，原缓存文件保持不变。"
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

/// 相册大视频「多选批量排队 HEVC 硬件压缩」面板（自动防息屏）
struct BatchVideoCompressorSheet: View {
    let videos: [PhotoAssetItem]
    @ObservedObject var photoVM: PhotoCleanerViewModel
    let onFinishedBatch: () -> Void

    @Environment(\.dismiss) private var dismiss
    @StateObject private var worker = VideoCompressorController()

    @State private var preset: VideoCompressionPreset = .hevc1080p
    @State private var isRunning: Bool = false
    @State private var currentIndex: Int = 0
    @State private var succeededCount: Int = 0
    @State private var skippedCount: Int = 0
    @State private var failedCount: Int = 0
    @State private var totalSavedBytes: Int64 = 0
    @State private var isDone: Bool = false
    @State private var batchTask: Task<Void, Never>?

    private var totalOriginalBytes: Int64 {
        videos.reduce(0) { $0 + $1.fileSize }
    }

    var body: some View {
        NavigationView {
            VStack(spacing: 18) {
                VStack(alignment: .leading, spacing: 6) {
                    Text("批量排队压缩 \(videos.count) 条相册视频")
                        .font(.headline)
                    Text("原始总占用：\(ByteFormatHelper.string(from: totalOriginalBytes)) · 压缩期间自动防锁屏，完成后原视频移入「最近删除」，完整保留拍摄日期与位置。")
                        .font(.caption)
                        .foregroundColor(.secondary)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(14)
                .background(Color(.secondarySystemGroupedBackground))
                .cornerRadius(14)

                if !isRunning && !isDone {
                    VStack(alignment: .leading, spacing: 10) {
                        Text("选择统一编码方案")
                            .font(.subheadline.weight(.semibold))
                        ForEach(VideoCompressionPreset.allCases) { p in
                            Button(action: { preset = p }) {
                                HStack(spacing: 10) {
                                    Image(systemName: preset == p ? "largecircle.fill.circle" : "circle")
                                        .foregroundColor(preset == p ? .accentColor : .secondary)
                                    VStack(alignment: .leading, spacing: 2) {
                                        Text(p.rawValue).font(.subheadline.weight(.medium)).foregroundColor(.primary)
                                        Text(p.shortNote).font(.caption2).foregroundColor(.secondary)
                                    }
                                    Spacer()
                                }
                                .padding(10)
                                .background(preset == p ? Color.accentColor.opacity(0.1) : Color(.tertiarySystemGroupedBackground))
                                .cornerRadius(10)
                            }
                            .buttonStyle(.plain)
                        }
                    }
                    .padding(14)
                    .background(Color(.secondarySystemGroupedBackground))
                    .cornerRadius(14)
                }

                if isRunning || isDone {
                    VStack(spacing: 12) {
                        HStack {
                            Text(isDone ? "批量压缩队列已全部完成" : "正在压缩第 \(currentIndex)/\(videos.count) 条视频...")
                                .font(.subheadline.weight(.semibold))
                            Spacer()
                            Text("已省 \(ByteFormatHelper.string(from: totalSavedBytes))")
                                .font(.subheadline.weight(.bold))
                                .foregroundColor(.green)
                        }

                        if !isDone {
                            ProgressView(value: worker.progress)
                                .tint(.accentColor)
                            Text("当前视频进度：\(Int(worker.progress * 100))%")
                                .font(.caption2)
                                .foregroundColor(.secondary)
                        }

                        HStack(spacing: 16) {
                            Label("成功 \(succeededCount)", systemImage: "checkmark.circle.fill").foregroundColor(.green)
                            Label("跳过 \(skippedCount)", systemImage: "forward.fill").foregroundColor(.orange)
                            Label("失败 \(failedCount)", systemImage: "xmark.circle.fill").foregroundColor(.red)
                        }
                        .font(.caption.weight(.medium))
                    }
                    .padding(16)
                    .background(Color(.secondarySystemGroupedBackground))
                    .cornerRadius(14)
                }

                Spacer()

                if isDone {
                    Button("完成并刷新相册") {
                        onFinishedBatch()
                        dismiss()
                    }
                    .font(.headline)
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 13)
                    .background(Color.green)
                    .foregroundColor(.white)
                    .cornerRadius(12)
                } else {
                    Button(action: {
                        if isRunning {
                            cancelBatch()
                        } else {
                            startBatch()
                        }
                    }) {
                        HStack {
                            Image(systemName: isRunning ? "stop.fill" : "play.fill")
                            Text(isRunning ? "停止队列（已完成的保留）" : "开始批量排队压缩")
                                .fontWeight(.semibold)
                        }
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 13)
                        .background(isRunning ? Color.orange : Color.accentColor)
                        .foregroundColor(.white)
                        .cornerRadius(12)
                    }
                }
            }
            .padding(16)
            .background(Color(.systemGroupedBackground).ignoresSafeArea())
            .navigationTitle("批量视频压缩瘦身")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .navigationBarLeading) {
                    Button("关闭") {
                        cancelBatch()
                        if succeededCount > 0 { onFinishedBatch() }
                        dismiss()
                    }
                }
            }
        }
        .navigationViewStyle(.stack)
        .onDisappear { cancelBatch() }
    }

    private func startBatch() {
        isRunning = true
        isDone = false
        currentIndex = 0
        succeededCount = 0
        skippedCount = 0
        failedCount = 0
        totalSavedBytes = 0
        IdleTimerGuard.shared.beginKeepAwake()

        let chosenPreset = preset
        batchTask = Task {
            for (idx, vid) in videos.enumerated() {
                if Task.isCancelled { break }
                await MainActor.run {
                    self.currentIndex = idx + 1
                    worker.progress = 0
                }
                do {
                    let res = try await worker.compressAndReplaceSingleAlbumVideo(item: vid, preset: chosenPreset)
                    await MainActor.run {
                        if res.skipped {
                            self.skippedCount += 1
                        } else {
                            self.succeededCount += 1
                            self.totalSavedBytes += res.savedBytes
                        }
                    }
                } catch {
                    await MainActor.run {
                        self.failedCount += 1
                    }
                }
            }

            await MainActor.run {
                IdleTimerGuard.shared.endKeepAwake()
                self.isRunning = false
                self.isDone = true
                if self.succeededCount > 0 {
                    StorageLedgerStore.shared.recordClean(
                        moduleTitle: "批量视频 HEVC 压缩",
                        deletedCount: self.succeededCount,
                        freedBytes: self.totalSavedBytes
                    )
                    photoVM.totalFreedBytesInSession += self.totalSavedBytes
                }
            }
        }
    }

    private func cancelBatch() {
        if isRunning {
            IdleTimerGuard.shared.endKeepAwake()
        }
        batchTask?.cancel()
        worker.cancel()
        isRunning = false
    }
}
