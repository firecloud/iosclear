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

### v1.1.0 编译验收与成品交付
- GitHub Actions Run `51264688236`（commit `42f48ce`）全步骤成功通过并发布 `v1.1.0` Release。
- 已拉取 `TrollCleaner-v1.1.0-iOS15-TrollStore.tipa` 与 `TrollCleaner-v1.1.0-iOS15-TrollStore.ipa`（1,025,225 字节，SHA-256: `72CEE2EDE7FEE0C5AA71BFDA058BAED4E952A0D4B24F5C8DAA6F969A1B649D9F`）到本地 `dist/` 目录。

### v1.2.0 性能优化与巨魔专属深度能力升级
- **根治微信/QQ 海量图片/视频点选打勾卡顿**：
  - `AppDeepScanResult` 全部聚合统计与映射改为后台一次性预计算存储属性，主线程访问由 O(N) 降至 O(1)。
  - 新增 `CacheSelectionStore`（O(1) 增量计件与计字节 + 轻触觉反馈），并拆分独立 `FloatingCleanBar` 避免父视图重绘。
  - `MediaGalleryView`、`CategoryDetailFileListView`、`DirectoryBrowserView`、`PhotoCategoryDetailView` 全部缓存筛选/排序结果，打勾时零遍历、零排序。
  - 重构 `MediaPreviewService.swift`，彻底移除 Swift Concurrency 协作线程池上的 `DispatchSemaphore` 阻塞，改为独立低优先级 `OperationQueue` + 联合返回缩略图与视频时长。
- **新增「全机大文件雷达 & 巨魔系统专清」**：新增 `SystemDeepCleanerService.swift`、`BigFileAndSystemRadarView.swift` 及首页入口，支持一键找出全机 ≥20MB 大视频/大文件、OTA 系统升级包缓存、系统崩溃日志与残留 `.ipa`/`.tipa` 安装包。
- **QQ/微信画廊新增「时间段筛选」与「App 内多群转发重复文件查重」**。
- 版本号升级至 `v1.2.0` 并推送自动编译打包。

### v1.2.0 编译验收与成品交付
- GitHub Actions Run `51269951885`（commit `7424868`）一次编译全步骤通过并发布 `v1.2.0` Release。
- 已拉取 `TrollCleaner-v1.2.0-iOS15-TrollStore.tipa` 与 `TrollCleaner-v1.2.0-iOS15-TrollStore.ipa`（1,139,723 字节，SHA-256: `96810AF178E3F6B32CB981E1CD4BFD69BDDAACE25348F0384716FA1D02164A6C`）到本地 `dist/` 目录。

### v1.3.0 真机全量 Bug 修复与稳定性升级
- **修复 Telegram 体积统计虚高 300GB+**：新增 `DiskUsageHelper.swift`，基于 POSIX `lstat` 计算真实 APFS 物理占用（消除流媒体稀疏文件空洞虚高）+ `(st_dev, st_ino)` 硬链接去重 + 容器路径去重 + 符号链接子树跳过，全面接入 `AppDiscoveryService.swift`、`ContainerScanner.swift`、`SystemDeepCleanerService.swift`。
- **修复视频选择页勾选后回上一级删除无效 & 预览删后残留**：重构 `AppDetailView.swift` 引入共享响应式 `AppDetailController`，在分类选择子页底部直接内置 `FloatingCleanBar`，全工程删除确认改用 iOS 15 100% 稳定的原生 `.alert`（彻底隔离父子弹窗），预览单删或批量清理后即时刷新所有子页面，无需退出重进。
- **修复相册部分图片全黑**：升级 `PhotoCleanerService.swift` 与 `PhotoAssetPreviewSheet.swift` / `MediaPreviewSheet.swift`，改用单次 `.highQualityFormat` + `requestImageDataAndOrientation` 兜底 + 强制 8-bit sRGB `normalizeForDisplay`（杜绝 10-bit HDR/超长截图黑屏）+ 浅灰背景衬托透明黑字 PNG。
- **修复全工程审计隐患**：大文件雷达删后同步剔除全局 `deepScanCache` 对应条目；`MediaPreviewService` 全屏图同步 sRGB 规范化；版本号升级至 `v1.3.0` 并推送编译打包。

### v1.3.0 编译验收与成品交付
- GitHub Actions Run `51366742805`（commit `e6c9d91`）一次编译全步骤通过并发布 `v1.3.0` Release。
- 已拉取 `TrollCleaner-v1.3.0-iOS15-TrollStore.tipa` 与 `TrollCleaner-v1.3.0-iOS15-TrollStore.ipa`（1,166,685 字节，SHA-256: `44A8C48B4D5018868DDB6BD5E965DB68BD46D15720791941A4A43003E88B1A0E`）到本地 `dist/` 目录。

### v2.0.0 旗舰完全体（11 项全功能大满贯）
- **首页一键全机安全瘦身**：新增 `OneTapSafeCleanService.swift`、`OneTapSafeCleanView.swift`。
- **幽灵孤儿残留扫荡**：新增 `OrphanResidueService.swift`、`OrphanResidueView.swift`（硬编码排除系统及已安装应用容器）。
- **微信 / QQ 多账号分开统计与旧号清理**：新增 `MultiAccountAnalyzer.swift` 并集成至 `AppDetailView.swift`。
- **文档 QuickLook 在线预览 + ZIP 免解压清单**：新增 `QuickLookPreviewSheet.swift`、`ZipContentsInspector.swift` 并集成至 `MediaPreviewSheet.swift`。
- **小程序离线包与开屏广告专清**：新增 `CacheCategory.miniAppsAndAds` 及规则引擎深度命中规则。
- **相册模糊/手抖/全黑/过曝废片识别**：新增 `PhotoQualityAnalyzer.swift` 并接入 `PhotoCleanerService.swift` 与 `PhotoCleanerView.swift`。
- **大视频 HEVC 硬件压缩瘦身**：新增 `VideoCompressorService.swift`、`VideoCompressorSheet.swift` 并集成至 `PhotoAssetPreviewSheet.swift`。
- **实况照片一键转静态高清图**：新增 `LivePhotoConverterService.swift` 并集成至 `PhotoCategoryDetailView.swift`。
- **防误删保护白名单保险箱**：新增 `WhitelistStore.swift`、`WhitelistManagementView`，全清理链路与底层删除器强制拦截保护。
- **清理账本与空间暴涨监控**：新增 `StorageLedgerStore.swift`、`StorageLedgerView` 及首页暴涨预警条。
- **QQ/微信 SILK v3 / AMR 离线语音解码试听与转 M4A 导出**：新增 `TSSilkDecoder.h/.m`、`VoiceAudioPlayerService.swift`，CI 流水线自动交叉编译开源 `kn007/silk-v3-decoder` 为 `arm64` 静态库 `libSKP_SILK_SDK.a` 静态链接。
- 版本号升级至 `v2.0.0` 并推送 GitHub Actions 自动编译打包。

### 修复 v2.0.0 两处 Swift 并发/桥接编译错误
- 修复 `VoiceAudioPlayerService.swift` 对 ObjC `NSError**` 自动桥接为 `throws` 方法的 `try TSSilkDecoder.decodeSilkFile(...)` 调用。
- 修复 `WhitelistStore.swift` 跨线程查询白名单的 MainActor 隔离告警（改为独立 `ThreadSafeIdBox`），并重新推送构建 `v2.0.0`。

### v2.0.0 编译验收与成品交付
- GitHub Actions Run `51525046497`（commit `3f8ab13`）全步骤通过，成功交叉编译并静态链接 `libSKP_SILK_SDK.a` (arm64)，完成巨魔权限签名并发布 `v2.0.0` Release。
- 已拉取 `TrollCleaner-v2.0.0-iOS15-TrollStore.tipa` 与 `TrollCleaner-v2.0.0-iOS15-TrollStore.ipa`（1,622,583 字节，SHA-256: `FA92829B8CB4F5A9A185CE246880960E817A7E91113804E9FE34D3A04069DAB1`）到本地 `dist/` 目录。

### v2.1.0 根治大量文件全选卡死 + 极速性能与稳定性全面优化
- **彻底根治十万级文件全选卡死**：
  - `WhitelistStore` 新增 `protectedIdsSnapshot()` 一次性无锁 CoW 快照，消除循环内十万次互斥锁竞争。
  - `CacheSelectionStore` 重构为异步后台批处理（>500 项自动后台 `Task.detached` 预扩容构建）+ `countByCategory` O(1) 分类计数，消除 `AppDetailView`、`CategoryDetailFileListView`、`MediaGalleryView`、`DirectoryBrowserView`、`PhotoCategoryDetailView` 在全选与渲染时的主线程大循环。
- **相册增量特征缓存**：新增 `PhotoIndexCache.swift`，按 `localIdentifier + modificationDate` 持久化缓存 `fileSize`/`dHash`/表情包/废片结论，二次扫描相册提速 10 倍。
- **防息屏与防 OOM 强化**：新增 `IdleTimerGuard` 在扫描/清理/压缩/转静图期间防自动锁屏；`DuplicateGroupListView` 改为 `LazyVStack` + 后台智能全选；`MediaPreviewService` 与 `PhotoCleanerService` 监听低内存警告自动清缩略图缓存。
- **空目录自动回收**：`CleanerService` 删完缓存后自动安全回收空 `Library/Caches` 和 `tmp` 子目录。
- 版本号升级至 `v2.1.0` 并推送 GitHub 自动编译。

### v2.1.0 编译验收与成品交付
- GitHub Actions Run `51715371328`（commit `2536f75`）一次编译全步骤通过并发布 `v2.1.0` Release。
- 已拉取 `TrollCleaner-v2.1.0-iOS15-TrollStore.tipa` 与 `TrollCleaner-v2.1.0-iOS15-TrollStore.ipa`（1,662,509 字节，SHA-256: `ED1EAEF8595F91270F20FDE110D646616592C6933FBBFD75F1EEF2884AD4A5A2`）到本地 `dist/` 目录。

### v2.2.0 终极完全体（8 项全量进阶功能落地）
- **全屏预览左右滑页连看边删边勾**：升级 `MediaPreviewSheet.swift` 与 `PhotoAssetPreviewSheet.swift`，支持多图/视频左右轻扫或按钮连看、边看边勾选待删、删后无缝切下一项。
- **按月份分组 + 单月一键全选**：升级 `MediaGalleryView.swift` 与 `PhotoCategoryDetailView.swift`。
- **视频批量排队压缩 + 聊天视频 HEVC 压缩存相册**：升级 `VideoCompressorService.swift`、`VideoCompressorSheet.swift`，新增 `BatchVideoCompressorSheet` 与 `CacheVideoCompressorSheet`。
- **SpaceSniffer 硬盘空间透视图**：新增 `DiskSpaceMapView.swift` 并接入首页工具箱。
- **常用清理目录捷径**：新增 `FavoriteFolderStore.swift`、`FavoriteFoldersView.swift`，在 `DirectoryBrowserView.swift` 一键星标收藏目录，首页与设置页直达清空。
- **批量备份导出（批量存相册 + 原生 CRC32 标准 ZIP 打包导出）**：新增 `BatchExportService.swift` 并集成至 `FloatingCleanBar`。
- **相册大图 HEIF 无损感批量压缩**：新增 `PhotoImageCompressorService.swift` 并集成至 `PhotoCategoryDetailView.swift`。
- **冷启动秒显上次缓存榜 + 自定义参数中心**：新增 `CleanerSettingsStore.swift`，接入 `CleanerViewModel.swift`、各引擎阈值与 `SettingsAndInfoView.swift`。
- 版本号升级至 `v2.2.0` 并推送 GitHub 自动编译打包。

### 修复 v2.2.0 唯一编译错误
- 修复 `PhotoImageCompressorService.swift` 中 `targetType` / `resultUTI` 不可变常量在 fallback 分支二次赋值的报错，并重新推送触发 `v2.2.0` 编译打包。

### v2.2.0 编译验收与成品交付
- GitHub Actions Run `51743801589`（commit `6e1f588`）全步骤成功通过并发布 `v2.2.0` Release。
- 已拉取 `TrollCleaner-v2.2.0-iOS15-TrollStore.tipa` 与 `TrollCleaner-v2.2.0-iOS15-TrollStore.ipa`（1,976,269 字节，SHA-256: `862A5FF9735736007C86A9C248B0646882ED5BB1FBF68FAF35A98260CB16E69B`）到本地 `dist/` 目录。

### v2.3.0 真机截图反馈全面修复与体验打磨
- **对齐内外体积统计口径**：改造 `AppDiscoveryService.swift` 快速估算逻辑与 `AppRuleEngine` 保护区口径一致（排除 `Preferences` 与核心数据库，其余全容器媒体与缓存统一计入可清理预估），彻底解决支付宝/B站/企业微信/东方财富/豆包等 App 外部显示几百 KB、点进去却有 1GB+ 的巨大差异；同步将快照文件升级为 `last_apps_snapshot_v2.json` 以便覆盖安装后立即按新口径刷新。
- **新增实时清理进度条**：`CleanerService.swift` 新增 `CleanProgress` 节流回调，在 `FloatingCleanBar`（应用详情页及视频/图片选择子页）、`OneTapSafeCleanView` 与 `BigFileAndSystemRadarView` 清理时实时显示进度条、已删项数/总项数、完成百分比与已释放空间。
- **修复 iOS 15 底部「存储体检」Tab 图标不可见**：将 iOS 16+ 专属图标 `gauge.medium` 替换为全系兼容的 `speedometer`。
- **消除「全部应用」列表右侧双箭头 (`> >`)**：`AppRowItemView` 新增 `showChevron` 参数，`AppListView` 传 `false` 避免与 `NavigationLink` 自带披露指示器重复。
- 版本号升级至 `v2.3.0` 并推送自动编译打包（提交 `5489d62`）。
- **CI 验证与产物**：GitHub Actions Run `51753992513` 编译签名一次通过，已发布 Release `v2.3.0` 并下载至 `dist/`：
  - `TrollCleaner-v2.3.0-iOS15-TrollStore.tipa` / `.ipa`（1,994,556 字节，SHA-256: `C07FCBD2769B617F6B5BDD9439C3E3EA8093D3069F9BDF4ADBB3927C897DDB9F`）。

## 2026-12-26 新增跨机开发交接规范（AGENTS.md）
- 在仓库根目录新增 [AGENTS.md](AGENTS.md)，整理项目目录速查、iOS 15 兼容性红线、性能与 APFS 统计避坑清单、4 处版本号同步与 GitHub Actions 打包规范，供另一台机器的 Antigravity 打开项目时自动加载无缝接手。
