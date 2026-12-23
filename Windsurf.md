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

### 编译成功与成品交付
- GitHub Actions Run `51261169874`（commit `dde4430`）全步骤成功通过。
- `ldid -e` 验证已正确嵌入 `platform-application`、`com.apple.private.security.no-sandbox`、`com.apple.private.security.storage.AppDataContainers`、`com.apple.private.MobileContainerManager.allowed` 等全部巨魔无沙盒权限。
- 已发布 GitHub Release `v1.0.0` 并将 `TrollCleaner-v1.0.0-iOS15-TrollStore.tipa` 与 `TrollCleaner-v1.0.0-iOS15-TrollStore.ipa`（SHA-256: `6d5ffcf807c86072c922dce7d7d233ed67e3012c993581c142265a2a913007f3`）同步拉取到本地 `dist/` 目录。

### v1.1.0 功能升级：相册分类清理 + 重复图片/视频去重 + 无意义表情包识别 + QQ/微信视频缩略图增强
- 新增 `PhotoCleanerModels.swift`、`PhotoDuplicateDetector.swift`（64-bit dHash + 4×16-bit Multi-Index 图片查重 + 时长分桶与关键帧视频查重）、`PhotoCleanerService.swift`、`PhotoCleanerViewModel.swift`。
- 新增 `MemeDetectorEngine.swift`：纯本地多维视觉表情包识别引擎（GIF/WebP 动图 + 透明贴纸 + 白底/黑白熊猫头像素占比 + 低色彩丰富度 + 无相机 EXIF 小尺寸方图），同时支持相册分类与 QQ/微信媒体画廊「疑似表情包」一键筛选。
- 新增 `PhotoCleanerView.swift`、`DuplicateGroupListView.swift`、`PhotoCategoryDetailView.swift`、`PhotoAssetPreviewSheet.swift`，并在主 TabBar 与首页接入「相册清理」入口。
- 升级 `MediaPreviewService.swift`、`MediaGalleryView.swift`、`MediaPreviewSheet.swift`、`DirectoryBrowserView.swift`、`AppDetailView.swift`：为 QQ/微信视频提供伴生封面 + 零拷贝软链 + 0644 临时抓帧三重缩略图保障，视频缩略图直接呈现封面、播放角标与时长，聊天视频/图片分类默认大图网格浏览。
- 版本号升级至 `v1.1.0`，推送 GitHub Actions 自动编译打包并发布 `v1.1.0` Release。

### 修复 v1.1.0 唯一编译错误（屏幕录制识别）
- `PHAssetCollectionSubtype` 公开枚举不含 `.smartAlbumScreenRecordings`，改为通过遍历系统 `.smartAlbum` 匹配「屏幕录制 / Screen Recordings」智能相簿 + 原始文件名 `RPReplay_` 前缀双重精准识别，并重新推送编译打包。
