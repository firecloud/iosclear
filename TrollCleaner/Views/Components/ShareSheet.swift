//
//  ShareSheet.swift
//  TrollCleaner
//
//  封装系统 UIActivityViewController，支持将预览到的缓存图片/视频/文档分享或导出到「文件」App
//

import SwiftUI
import UIKit

struct ShareSheet: UIViewControllerRepresentable {
    let activityItems: [Any]

    func makeUIViewController(context: Context) -> UIActivityViewController {
        UIActivityViewController(activityItems: activityItems, applicationActivities: nil)
    }

    func updateUIViewController(_ uiViewController: UIActivityViewController, context: Context) {}
}
