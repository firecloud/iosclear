//
//  QuickLookPreviewSheet.swift
//  TrollCleaner
//
//  封装系统原生 QuickLook (QLPreviewController)，支持在 App 内直接翻看
//  微信/QQ 接收的 PDF、Word、Excel、PPT、TXT、CSV、Pages 等办公文档内容。
//  自动复制为 0644 权限带标准扩展名的临时副本，彻底解决 QuickLook 跨容器无法读取的问题。
//

import SwiftUI
import QuickLook

struct QuickLookPreviewSheet: UIViewControllerRepresentable {
    let fileURL: URL

    func makeCoordinator() -> Coordinator {
        Coordinator(url: fileURL)
    }

    func makeUIViewController(context: Context) -> UINavigationController {
        let controller = QLPreviewController()
        controller.dataSource = context.coordinator
        let nav = UINavigationController(rootViewController: controller)
        return nav
    }

    func updateUIViewController(_ uiViewController: UINavigationController, context: Context) {}

    final class Coordinator: NSObject, QLPreviewControllerDataSource {
        let url: URL
        init(url: URL) { self.url = url }

        func numberOfPreviewItems(in controller: QLPreviewController) -> Int { 1 }

        func previewController(_ controller: QLPreviewController, previewItemAt index: Int) -> QLPreviewItem {
            url as NSURL
        }
    }
}

enum QuickLookTempPreparer {
    private static let tempDir: URL = {
        let dir = URL(fileURLWithPath: NSTemporaryDirectory(), isDirectory: true)
            .appendingPathComponent("TrollCleanerQL", isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        try? FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: dir.path)
        return dir
    }()

    /// 将跨容器文档拷贝至 0644 公共临时目录并补全正确扩展名，供 QuickLook 原生渲染
    static func preparePreviewableURL(for item: CacheFileItem) -> URL? {
        let fm = FileManager.default
        try? fm.createDirectory(at: tempDir, withIntermediateDirectories: true)

        var fileName = item.fileName
        let curExt = (fileName as NSString).pathExtension
        if curExt.isEmpty, let inferred = item.detectedExtension, !inferred.isEmpty {
            fileName += ".\(inferred)"
        }
        let dest = tempDir.appendingPathComponent("\(UUID().uuidString.prefix(8))_\(fileName)")
        try? fm.removeItem(at: dest)
        do {
            try fm.copyItem(at: item.url, to: dest)
            try? fm.setAttributes([.posixPermissions: 0o644], ofItemAtPath: dest.path)
            return dest
        } catch {
            return nil
        }
    }

    static func cleanup() {
        try? FileManager.default.removeItem(at: tempDir)
    }
}
