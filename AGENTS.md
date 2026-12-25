# TrollCleaner（巨魔清道夫）项目开发与交接指南

> 本文件位于仓库根目录，Antigravity 打开工作区时会自动加载。请严格遵守以下协作规范、架构约束与历史避坑清单。

---

## 1. 协作规范（必读）

- **交流语言**：全程使用**简体中文**与用户沟通，回答简洁、不重复。
- **代码注释**：关键逻辑、规则与性能/兼容处理需写清中文注释。
- **变更记录**：每次代码或重要配置修改，必须同步追加记录到仓库根目录的 `Windsurf.md`（含版本号、改动点及 CI 构建产物校验信息）。
- **交付闭环**：代码修改完成后直接提交推送到 GitHub `main` 分支，监控 GitHub Actions 自动编译签名，拉取 Release 中的 `.tipa` / `.ipa` 到本地 `dist/` 目录并校验 SHA-256，最后交付本地文件路径与 Release 链接。
- **纯文档提交**：如果本次仅修改文档（如 `AGENTS.md`、`README.md`、`Windsurf.md`），提交信息务必包含 `[skip ci]`，避免触发无意义的重复编译覆盖已有 Release。

---

## 2. 项目概况与当前基线

- **应用名称**：`TrollCleaner`（巨魔清道夫）
- **运行环境**：iOS 15.0+（ARM64），**TrollStore 巨魔无沙盒权限**（通过 `TrollCleaner/Resources/Entitlements.plist` + `ldid` 签名获得 `platform-application` 与无沙盒文件访问能力）
- **技术栈**：Swift 5 + SwiftUI + Objective-C 私有 API/C 库桥接 + XcodeGen（`project.yml`）
- **Bundle ID**：`com.firecloud.trollcleaner`
- **GitHub 仓库**：`https://github.com/firecloud/iosclear.git`（分支 `main`）
- **当前基线版本**：`v2.3.0`（`CURRENT_PROJECT_VERSION: 8`），全部历史演进与细节见 `Windsurf.md`。

---

## 3. 代码结构速查

```text
project.yml                                  # XcodeGen 工程配置（自动扫描 TrollCleaner/ 下所有源码）
.github/workflows/build.yml                  # GitHub Actions 自动编译、ldid 签名、打包 .tipa/.ipa 与发布 Release
Windsurf.md                                  # 完整开发与版本修复日志（v1.0.0 -> 最新）
dist/                                        # 本地下载校验后的 .tipa/.ipa（已在 .gitignore 中忽略）

TrollCleaner/
├── Bridge/                                  # Objective-C 桥接层
│   ├── TrollCleaner-Bridging-Header.h
│   ├── TSPrivateAPI.{h,m}                   # LSApplicationWorkspace 枚举应用、容器路径、AppGroup 与图标提取
│   └── TSSilkDecoder.{h,m}                  # 微信/QQ SILK v3 语音解码桥接（链接 libSKP_SILK_SDK.a）
├── Models/                                  # 数据模型
│   ├── AppContainerInfo.swift               # 应用容器、KnownAppProfile（含微信/QQ/抖音/Telegram/支付宝/企业微信等）
│   ├── CacheFileItem.swift                  # 缓存文件项、分类枚举、预计算 AppDeepScanResult
│   └── PhotoCleanerModels.swift             # 相册分类、相似/重复组、表情包检测结果模型
├── Engine/                                  # 核心引擎与持久化
│   ├── AppDiscoveryService.swift            # 快速扫描各 App 体积与快捷缓存估值（与 AppRuleEngine 保护规则对齐）
│   ├── ContainerScanner.swift               # 深度扫描 App 容器 + AppGroup 文件并按规则归类
│   ├── AppRuleEngine.swift                  # 应用专属清理规则 + 核心受保护文件判定（防误删登录态/数据库）
│   ├── DiskUsageHelper.swift                # POSIX lstat 物理占用(st_blocks*512) + 硬链接去重 + 防符号链接循环
│   ├── CleanerService.swift                 # 批量删除执行器，支持 CleanProgress 100ms 节流实时进度回调
│   ├── OneTapSafeCleanService.swift         # 一键安全清理引擎
│   ├── OrphanResidueService.swift           # 卸载残留孤儿数据/AppGroup 扫描
│   ├── SystemDeepCleanerService.swift       # 系统级缓存/大文件/日志雷达
│   ├── MultiAccountAnalyzer.swift           # 微信/QQ 多账号目录体积拆解
│   ├── MagicBytesDetector.swift             # 无后缀缓存文件魔数嗅探（图片/视频/音频/压缩包等）
│   ├── MediaPreviewService.swift            # 独立 OperationQueue 缩略图生成（视频首帧、图片、防主线程卡顿）
│   ├── VoiceAudioPlayerService.swift        # 语音播放（SILK 自动转 WAV 播放）
│   ├── ZipContentsInspector.swift           # 压缩包免解压目录预览
│   ├── BatchExportService.swift             # 批量导出/分享文件
│   ├── PhotoCleanerService.swift            # 相册分类扫描（截图/录屏/实况/连拍/大视频/模糊等）
│   ├── PhotoDuplicateDetector.swift         # 感知哈希/特征指纹重复与相似图/视频聚类
│   ├── MemeDetectorEngine.swift             # 无意义表情包/贴纸/低信息图识别
│   ├── PhotoQualityAnalyzer.swift           # 清晰度/过暗过曝质量评分
│   ├── PhotoImageCompressorService.swift    # 图片有损/尺寸压缩瘦身
│   ├── LivePhotoConverterService.swift      # 实况照片转静态图瘦身
│   ├── VideoCompressorService.swift         # 视频转码压缩瘦身
│   ├── PhotoIndexCache.swift                # 相册索引增量缓存
│   ├── WhitelistStore.swift                 # 白名单保护（内置无锁 CoW 快照 protectedIdsSnapshot）
│   ├── StorageLedgerStore.swift             # 清理账本历史记录
│   ├── FavoriteFolderStore.swift            # 常用目录收藏夹
│   └── CleanerSettingsStore.swift           # 应用设置持久化
├── ViewModels/
│   ├── CleanerViewModel.swift               # 全局存储体检、应用列表快照（last_apps_snapshot_v2.json）
│   └── PhotoCleanerViewModel.swift          # 相册清理状态管理
├── Views/
│   ├── ContentView.swift                    # 4 Tab 根视图（存储体检 / 全部应用 / 相册清理 / 安全与设置）
│   ├── DashboardView.swift                  # 首页存储仪表盘与快捷入口
│   ├── AppListView.swift                    # 全部应用列表（注意传 showChevron: false 避免双箭头）
│   ├── AppDetailView.swift                  # 应用深度清理页、AppDetailController、CacheSelectionStore、FloatingCleanBar
│   ├── MediaGalleryView.swift               # 微信/QQ 图片与视频网格多选视图
│   ├── MediaPreviewSheet.swift              # 媒体大图/视频/语音/文本预览及单删同步
│   ├── OneTapSafeCleanView.swift            # 一键安全清理页（含实时进度条）
│   ├── BigFileAndSystemRadarView.swift      # 大文件与系统深层清理页（含实时进度条）
│   ├── DiskSpaceMapView.swift               # 目录空间占用可视化图
│   ├── DirectoryBrowserView.swift           # 容器目录浏览器
│   ├── OrphanResidueView.swift              # 卸载残留清理页
│   ├── PhotoCleanerView.swift               # 相册清理主页
│   ├── PhotoCategoryDetailView.swift        # 相册分类明细页
│   ├── DuplicateGroupListView.swift         # 重复/相似图组清理页
│   ├── PhotoAssetPreviewSheet.swift         # 相册单图/视频预览页
│   ├── VideoCompressorSheet.swift           # 视频压缩页
│   ├── LedgerAndWhitelistViews.swift        # 清理账本与白名单管理
│   ├── FavoriteFoldersView.swift            # 收藏目录页
│   ├── QuickLookPreviewSheet.swift          # QuickLook 通用文档预览
│   └── SettingsAndInfoView.swift            # 设置、权限状态与版本号展示
└── Resources/
    ├── Info.plist                           # 应用元数据与版本号
    ├── Entitlements.plist                   # TrollStore 签名权限声明
    └── Assets.xcassets/                     # 图标与主题色
```

---

## 4. 架构约束与历史避坑清单（切勿复犯）

### 4.1 iOS 15.0 严格兼容性
1. **禁用 iOS 16+ SwiftUI API**：不得使用 `NavigationStack`、`Font.monospaced()`（改用 `.font(.system(.caption, design: .monospaced))` 或 `.monospacedDigit()`）、`ShareLink` 等。
2. **禁用 iOS 16+ SF Symbols**：在 iOS 15 上不存在的图标会完全空白（曾踩坑 `gauge.medium`、`film.stack.fill`、`photo.stack.fill`）。新增任何 `systemName:` 前必须确认支持 **iOS 15.0**（如用 `speedometer` 替代 `gauge.medium`）。
3. **删除确认一律用 `.alert`**：不要用 `.confirmationDialog`，在 iOS 15 配合 `NavigationLink` 返回后极易无响应。
4. **`.toolbar` 写法**：禁止直接在 `.toolbar { if ... { ToolbarItem(...) } }` 写条件分支（会触发 SwiftUI 重载歧义编译报错 `ambiguous use of 'toolbar(content:)'`），应将 `if` 放在 `ToolbarItem { ... }` 内部。
5. **相册录屏识别**：`PHAssetCollectionSubtype` 没有 `smartAlbumScreenRecordings`，需通过 `.smartAlbum` 标题匹配（“屏幕录制” / “Screen Recording”）并结合 `RPReplay_` 原始文件名前缀。

### 4.2 性能与大文件量防卡顿
1. **点选与批量全选防卡死**：应用详情页勾选统一走 `CacheSelectionStore`（超过 500 项在后台队列批处理，通过 `countByCategory` O(1) 统计，禁止在主线程全量遍历）；白名单检查使用 `WhitelistStore.protectedIdsSnapshot()` 无锁快照。
2. **预计算与响应式同步**：`AppDeepScanResult` 扫描后即预计算分类聚合属性；详情页、子分类列表与预览页共用 `AppDetailController`，任一页面删除文件后立即同步移除内存状态，确保返回上一级不会出现“幽灵项”。
3. **缩略图与主线程隔离**：图片/视频缩略图加载统一走 `MediaPreviewService` 的独立 `OperationQueue`，避免阻塞 SwiftUI 手势点击响应。
4. **长耗时清理体验**：所有删除操作必须传入 `CleanerService.deleteFiles(_:onProgress:)` 的 `CleanProgress` 回调并显示实时进度条（项数、百分比、实时释放字节），同时配合 `IdleTimerGuard` 防止锁屏中断。

### 4.3 文件系统与体积统计准确性
1. **物理体积与稀疏文件/硬链接去重**：所有目录与文件大小计算必须走 `DiskUsageHelper`（基于 POSIX `lstat` 物理块 `st_blocks * 512` 处理 APFS 稀疏文件、按 `(st_dev, st_ino)` 对硬链接去重、跳过符号链接子树）。**切勿直接累加 `URLResourceKey.fileSizeKey`**，否则 Telegram 等使用稀疏缓存文件的 App 会在 256GB 手机上统计出 300GB+。
2. **外部估值与内部深扫口径一致**：`AppDiscoveryService` 的快捷缓存估算必须与 `AppRuleEngine.isCoreProtectedFile` 保持排除法口径一致（排除偏好设置与非缓存核心库，统计剩余容器及 AppGroup 媒体缓存）。如果未来调整快照结构或统计口径，请递增 `CleanerViewModel` 中的快照缓存文件名（当前为 `last_apps_snapshot_v2.json`）强制刷新旧缓存。

### 4.4 相册显示与 ObjC 桥接细节
1. **修复全黑相册图**：加载 `PHAsset` 预览/缩略图需采用 `.highQualityFormat` + `requestImageDataAndOrientation` 兜底 + 8-bit sRGB `normalizeForDisplay` 归一化，且为透明 PNG 提供浅灰底板（如 `Color(white: 0.90)`），避免在黑底预览中呈现全黑。
2. **SILK 解码桥接**：`TSSilkDecoder.decodeSilkFile(atPath:toWavAtPath:)` 在 ObjC 中遵循 `NSError**` 规范，Swift 侧应使用 `try` 调用。
3. **List 内 NavigationLink**：`AppRowItemView` 默认带右侧 `>` 箭头，在原生 `List { NavigationLink { ... } }` 中使用时必须传 `showChevron: false`，防止出现双重 `> >`。

---

## 5. 发版与 GitHub Actions CI/CD 规范

### 5.1 发版前必须同步修改的 4 处版本号
每次发布新版本（例如 `2.4.0` / Build `9`），以下 4 处必须一致：
1. `project.yml`：`MARKETING_VERSION` 与 `CURRENT_PROJECT_VERSION`
2. `TrollCleaner/Resources/Info.plist`：`CFBundleShortVersionString` 与 `CFBundleVersion`
3. `TrollCleaner/Views/SettingsAndInfoView.swift`：界面展示的版本号字符串
4. `.github/workflows/build.yml`：产物包名（`.tipa`/`.ipa`）与 Release Tag（`vX.Y.Z`）

### 5.2 CI 工作流红线（`.github/workflows/build.yml`）
- **Runner 必须保持 `macos-15-intel`**（`macos-14` 已退役会直接取消；`macos-latest`/`macos-15` arm64 队列常严重排队超时）。
- **工具安装必须保持预编译二进制下载**（`XcodeGen 2.49.1` + `ProcursusTeam/ldid v2.1.5-procursus8`）。切勿改回 `brew install xcodegen ldid`（在 Intel runner 上会触发源码编译卡死超过 8 分钟）。
- CI 会自动拉取 `kn007/silk-v3-decoder` 并用 `xcrun --sdk iphoneos clang` 编译 `arm64` 静态库 `ThirdParty/SilkDecoder/lib/libSKP_SILK_SDK.a`，然后 `xcodegen generate` → `xcodebuild` → `ldid -STrollCleaner/Resources/Entitlements.plist` → 打包 `.tipa`/`.ipa` → 发布 GitHub Release（通常总耗时 1.5–2.5 分钟）。

### 5.3 查询 CI 与下载产物约定
- 可通过 `git credential fill`（`protocol=https` / `host=github.com`）在内存中安全读取 GitHub Token 调用 GitHub REST API 查询 workflow 状态、抓取失败日志、下载 Release 资产到 `dist/` 并用 SHA-256 校验。
- **严禁**在终端输出、日志或回复中打印任何 Token / Password。
- Windows 环境下注意默认 Shell 可能是 PowerShell 5.1（不支持 `&&` / `||`，请用 `;` 和 `$LASTEXITCODE`）。

---

## 6. 新机器接手自检清单

在另一台电脑拉取本仓库后，只需确认：
1. `git remote -v` 指向 `https://github.com/firecloud/iosclear.git` 且已完成 GitHub 认证（`git push` / `git credential fill` 正常）。
2. 如需回顾历史设计与某项功能的实现细节，直接查阅 `Windsurf.md`。
