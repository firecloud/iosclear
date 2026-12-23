# Windsurf 开发记录

## 2026-12-23
- 初始化 iOS 15 TrollStore 深度清理工具项目 **TrollCleaner（巨魔清道夫）**。
- 完成需求调研与技术方案制定：
  - 确定 TrollStore iOS 15 无沙盒 Entitlements 组合（`platform-application` + `com.apple.private.security.no-sandbox` + `com.apple.private.security.storage.AppDataContainers` 等）。
  - 确定 Objective-C 私有 API (`LSApplicationWorkspace`) + 文件系统容器元数据双重发现架构。
  - 确定基于 Magic Bytes 的无扩展名图片/视频/音频/数据库识别与零拷贝视频软链播放方案。
  - 确定 QQ / TIM / 微信专属规则与四级安全保护机制。
  - 确定 XcodeGen + GitHub Actions macOS runner + `ldid` 签名输出 `.tipa` / `.ipa` 的自动化构建流水线。

### 核心开发完成
- 新增 `project.yml`（XcodeGen 配置）、`Info.plist`、`Entitlements.plist`（完整 TrollStore 无沙盒权限）、1024×1024 `AppIcon.png`。
- 新增 Objective-C 私有 API 桥接层 `TSPrivateAPI.h/.m`：运行时动态调用 `LSApplicationWorkspace` 与 `UIImage` 桌面图标接口。
- 新增核心模型与引擎层：`CacheFileItem.swift`、`AppContainerInfo.swift`、`MagicBytesDetector.swift`、`AppRuleEngine.swift`、`AppDiscoveryService.swift`、`ContainerScanner.swift`、`MediaPreviewService.swift`、`CleanerService.swift`。
- 新增全套 SwiftUI 交互界面：`CleanerViewModel.swift`、`DashboardView.swift`、`AppListView.swift`、`AppDetailView.swift`、`MediaGalleryView.swift`、`MediaPreviewSheet.swift`、`DirectoryBrowserView.swift`、`SettingsAndInfoView.swift` 及配套组件。
- 修复 `DirectoryBrowserView.swift` 中 `.monospaced()` 兼容 iOS 15 写法（改为 `.font(.system(.caption, design: .monospaced))`）。
- 新增 `.github/workflows/build.yml`，使用 macOS runner + XcodeGen + xcodebuild + ldid 自动编译、注入巨魔权限并产出 `.tipa` 和 `.ipa` 安装包。

### 修复 GitHub Actions Runner
- `macos-14` 已停止支持，将 `.github/workflows/build.yml` 中的 `runs-on` 更新为 `macos-latest` 并重新推送触发编译。

### 优化 Runner 镜像为 macos-15
- `macos-latest`（macOS 26）队列长时间等待，显式切换为更稳定且对 iOS 15.0 部署目标兼容极佳的 `macos-15`。

### 修复唯一编译错误
- 修复 `TrollCleaner/Views/AppDetailView.swift` 中 `.toolbar` 内直接条件包裹 `ToolbarItem` 导致的 SwiftUI 重载歧义（将 `if group.category != .protectedData` 移入 `ToolbarItem` 闭包内部），并重新推送触发编译打包。

### 切换 macos-15-intel 避开 macOS arm64 容量排队超时
- GitHub 提示 `macOS arm64 runners` 容量紧张导致排队超时，切换为 `macos-15-intel` 交叉编译 `iphoneos/arm64` 目标。

### 加速 CI 依赖安装（预编译 XcodeGen + Procursus ldid）
- 在 `macos-15-intel` 上 `brew install xcodegen` 触发从源码编译耗时过长，改为直接下载官方预编译 `XcodeGen 2.49.1` 与 `Procursus ldid v2.1.5-procursus8`，数秒内完成环境就绪。
