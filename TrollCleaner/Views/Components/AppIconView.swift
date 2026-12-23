//
//  AppIconView.swift
//  TrollCleaner
//
//  异步加载并展示真实的 iOS App 桌面图标，带圆角与兜底样式
//

import SwiftUI

struct AppIconView: View {
    let app: AppContainerInfo
    let size: CGFloat

    @State private var image: UIImage?

    var body: some View {
        Group {
            if let image = image {
                Image(uiImage: image)
                    .resizable()
                    .aspectRatio(contentMode: .fill)
            } else {
                ZStack {
                    LinearGradient(
                        colors: fallbackGradient,
                        startPoint: .topLeading,
                        endPoint: .bottomTrailing
                    )
                    Text(String(app.displayName.prefix(1)).uppercased())
                        .font(.system(size: size * 0.44, weight: .bold, design: .rounded))
                        .foregroundColor(.white)
                }
            }
        }
        .frame(width: size, height: size)
        .clipShape(RoundedRectangle(cornerRadius: size * 0.22, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: size * 0.22, style: .continuous)
                .stroke(Color.black.opacity(0.08), lineWidth: 0.5)
        )
        .task(id: app.bundleIdentifier) {
            if image == nil {
                let targetApp = app
                let loaded = await Task.detached(priority: .utility) {
                    AppDiscoveryService.shared.loadAppIcon(for: targetApp)
                }.value
                await MainActor.run {
                    self.image = loaded
                }
            }
        }
    }

    private var fallbackGradient: [Color] {
        switch app.profile {
        case .qq, .tim: return [.blue, .cyan]
        case .wechat: return [.green, .mint]
        case .bilibili: return [.pink, .purple]
        case .xiaohongshu: return [.red, .pink]
        case .douyin: return [.black, .purple]
        default: return [.indigo, .blue]
        }
    }
}
