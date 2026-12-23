# TrollCleaner（巨魔清道夫）

专为 **iOS 15.0+ TrollStore（巨魔）** 环境打造的深度应用缓存分析与可视化清理工具。

## 核心特性
- **全应用容器读取**：基于 TrollStore 无沙盒 Entitlements + `LSApplicationWorkspace` 私有 API + 容器元数据兜底，直观呈现每个 App 的真实图标、总数据占用与可清理缓存。
- **Magic Bytes 无后缀穿透识别**：直接读取文件前 32 字节魔数，解决 QQ / TIM / 微信缓存图片、动图、短视频没有文件后缀名的问题（支持 JPEG / PNG / GIF / WebP / HEIC / MP4 / MOV / AMR / SILK / PDF / ZIP / SQLite）。
- **QQ / 微信媒体画廊与零拷贝播放**：
  - 3 列相册式缩略图网格，按「全部 / 图片 / 视频 / 动图 / >5MB大文件」快速筛选。
  - 点击直接全屏缩放看高清图、原生 `AVPlayer` 直接播放无后缀缓存视频（零拷贝软链，不额外占空间）。
  - 看到珍贵照片或视频支持一键「保存到系统相册」或「分享导出」，保存后再安心清理。
- **四级安全保护机制**：自动锁定 `QQ.db`、`nt_msg.db`、`MM.sqlite`、SQLite 魔数文件及 `Library/Preferences` 配置，默认禁止勾选删除，保护聊天记录和登录状态不受损。

## 安装方式
1. 下载 GitHub Actions 构建产出的 `TrollCleaner-v1.0.0-iOS15-TrollStore.tipa`（或 `.ipa`）。
2. 在已安装 TrollStore 的 iOS 15 设备上，通过「分享 -> TrollStore」导入安装即可使用。
