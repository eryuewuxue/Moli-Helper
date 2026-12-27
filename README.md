<p align="center">
  <img src="docs/icon.png" width="160" alt="茉莉助手图标">
</p>

<h1 align="center">茉莉助手 · Moli-Helper</h1>

<p align="center">本地优先的 Android 电子书阅读器，带 QuickJS 驱动的 JavaScript 扩展系统。</p>

> 茉莉结契，愿君莫离。

## 简介

茉莉助手以设备端阅读为核心：导入到本机的电子书可完全离线阅读，书库、进度、书签、划线、笔记与统计都保存在本地。软件不内置任何第三方内容；在线内容来自用户自行导入的 JS 扩展，扩展只提供数据与逻辑，排版与阅读由软件统一完成。

## 主要功能

- **本地阅读**：导入 TXT、EPUB、Markdown，以及非 DRM 的 MOBI / AZW / AZW3；SHA-256 去重，支持文件选择器与「打开方式」导入。TXT 自动识别编码与章节；EPUB 支持 CSS 样式、内嵌字体、SVG、表格、脚注与图文混排。
- **阅读体验**：覆盖、滚动、仿真等翻页方式；目录、书签、划线、笔记、书内搜索；主题、背景、字体、字号、行距等版式设置；亮度、自动翻页与定时关闭。
- **TTS 听书**：调用系统语音引擎朗读当前书籍，带迷你播放器控制。
- **JS 扩展系统**：以 QuickJS 为引擎的数据层扩展。用户可通过文件、链接或粘贴导入扩展，启用后在「扩展」页浏览其发现内容、搜索、查看详情与目录，加入书架后在阅读器中现取正文并缓存。扩展运行在隔离沙盒中（每扩展独立作用域、Cookie 与存储隔离），可用标准 Web 习惯的 API（`fetch`、`localStorage`、`console`、`URL`、定时器、`crypto` 等）与 `moli.*` 专有接口（按钮、事件、UI 声明等），并提供调试日志定位扩展错误。
- **聚合搜索**：一次搜索可同时覆盖书架与任意组合的已启用书籍扩展，结果合并为单一列表、按最佳匹配排序，谁先返回谁先显示。
- **统计**：今日阅读、累计时长、趋势、热力图与每本阅读统计。
- **备份与恢复**：完整备份为单个 ZIP，包含全部书籍原文件、章节、进度、书签、划线/笔记、设置及字体/背景，导出与恢复均流式处理并显示进度；旧版 JSON 备份（不含书籍原文件）仍可合并或覆盖恢复。恢复带校验与中断回滚保护，失败不破坏现有数据。

## 版本与安装

| 项目 | 说明 |
| --- | --- |
| 运行平台 | Android |
| 软件包名 | `com.moli.reader.moli_reader` |
| 安装格式 | 单一通用 APK（arm64-v8a、armeabi-v7a） |
| 发布渠道 | GitHub Releases 预发行版（Pre-release） |

预发行编号从 `0.0.1` 起递增（`v0.0.1`、`v0.0.2`……），用于测试与尝鲜；正式版版本号由项目维护者决定。详细约定见 [RELEASE_POLICY.md](RELEASE_POLICY.md)。

## 构建

开发环境：Flutter 3.50.4 / Dart 3.14.4、JDK 21、Android SDK、NDK。

```bash
flutter pub get
flutter test -j1
flutter analyze
flutter build apk --release --target-platform android-arm,android-arm64
```

构建产物位于 `build/app/outputs/flutter-apk/`。GitHub Actions 仅做静态检查与预发行 APK 打包，不发布正式版。构建缓存、日志及本机路径不得提交到仓库。

## 代码地图

```text
lib/
  core/                 主题、阅读设置、内容块与格式化
  data/                 Drift 表、书库仓库、备份与阅读统计
  import/               TXT / EPUB / Markdown / MOBI / AZW3 解析与导入
  features/library/     书架、搜索、统计、我的、详情与备份
  features/reader/      分页、阅读器、控制面板、TTS 与书内搜索
  features/extensions/  QuickJS 扩展运行时、聚合搜索与扩展管理
  features/onboarding/  欢迎流程与隐私说明
  third_party/quickjs/  内置 QuickJS 运行时
  widgets/              悬浮按钮、抽屉、选择器、底栏与提示
test/                   单元、组件与回归测试
docs/                   项目图标与预览图
assets/                 运行时加载的品牌标识、字体与样例
```

## 已知边界

- 扩展目前只落地书籍型容器；漫画、音频、视频容器尚未实现，导入此类扩展会明确报错。
- 不支持 PDF；MOBI / AZW3 仅支持非 DRM 基础格式，复杂固定版式与内嵌字体不保证完整还原。
- 扩展的内容可用性取决于扩展自身与第三方服务；付费未购章节只会得到服务端给出的预览，软件不绕过付费与访问控制。
- 当前仓库未附带开源许可证。如无许可证，默认保留全部权利；如需开放再利用，请先由项目维护者明确选择许可证。

## 反馈

欢迎通过 GitHub Issues 提交可复现的问题或改进建议。提交书籍样本前请确保有权分享，并避免上传含个人信息、付费内容或受版权保护的大段正文。

---

茉莉助手 · Moli-Helper — 本地优先，自主阅读。
