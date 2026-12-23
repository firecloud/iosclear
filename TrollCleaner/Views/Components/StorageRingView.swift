//
//  StorageRingView.swift
//  TrollCleaner
//
//  仪表盘环形存储空间进度条组件
//

import SwiftUI

struct StorageRingView: View {
    let usedRatio: Double
    let availableText: String
    let totalText: String
    let isScanning: Bool

    private var ringColor: Color {
        if usedRatio > 0.9 { return .red }
        if usedRatio > 0.78 { return .orange }
        return Color.accentColor
    }

    var body: some View {
        ZStack {
            Circle()
                .stroke(Color(.systemGray5), lineWidth: 16)

            Circle()
                .trim(from: 0, to: CGFloat(max(0.02, min(1.0, usedRatio))))
                .stroke(
                    AngularGradient(
                        gradient: Gradient(colors: [Color.cyan, ringColor]),
                        center: .center
                    ),
                    style: StrokeStyle(lineWidth: 16, lineCap: .round)
                )
                .rotationEffect(.degrees(-90))
                .animation(.easeInOut(duration: 0.6), value: usedRatio)

            VStack(spacing: 4) {
                Text("剩余可用")
                    .font(.caption)
                    .foregroundColor(.secondary)

                Text(availableText)
                    .font(.system(size: 24, weight: .bold, design: .rounded))
                    .foregroundColor(.primary)

                Text("总计 \(totalText)")
                    .font(.caption2)
                    .foregroundColor(.secondary)

                if isScanning {
                    ProgressView()
                        .scaleEffect(0.8)
                        .padding(.top, 2)
                }
            }
        }
        .frame(width: 156, height: 156)
    }
}
