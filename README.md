# 茉莉阅读 · Moli Reader

本地优先的 Android 阅读器。TXT / EPUB / Markdown / MOBI / AZW3 本地书导入后保存在设备本地；**1.1.0 起支持用户自行导入 Legado 书源**（内置 QuickJS 规则运行时）在线搜索、发现、加入书架与阅读。应用不内置任何书源或服务器地址；只有用户自己导入并启用书源后才会访问网络，本地书的导入与离线阅读完全不联网。

> 茉莉结契，愿君莫离。

## 当前版本：1.1.0

- **平台**：Android 为唯一交付目标。iOS / Windows 平台框架已移除（后续如需恢复再按指令加回）；仓库内 `web/` 仅保留预览脚手架，不作交付。
- **安装包**：双 ABI 通用包（arm64-v8a + armeabi-v7a，不含 x86_64），**v1.1.0 书源版（沿用 v1.0.0 全新发布签名）**（独立自持的 Release 身份，与旧 1.0.35 / Android Debug 签名不同，不能覆盖安装旧版；签名密钥不在源码包内，须单独备份，丢失将无法再发可覆盖升级的包）。章节压缩存储；旧版不能读压缩章节，不要降级。
- **包名**：`com.moli.reader.moli_reader`。版本号以 `pubspec.yaml` 为准（1.1.0+110），设置 · 关于的版本标签与之同步。
- **测试**：1.1.0 新增 `test/fix_1_1_*_test.dart`、`legado_js_test.dart`、`quickjs_smoke_test.dart` 等书源/阅读器/合集/导入同意/浮动搜索回归；全量结果见 `NOTES.md` 的 1.1.0 记录（跳过为需手动指定真实书路径等环境条件）。`dart analyze lib test` **0 error**（其余为既有 deprecated info）。性能真机验收见 `PERFORMANCE.md`：全部真机项目目前**未验证**（代码层守卫通过不等于真机帧率通过，不得宣称 120/90/60Hz 达标）。
- **1.1.0 书源**：书源管理 / 网络导入 / 本地导入 / 书源发现（设置·书源组）；书架搜索可选「书架 / 书源」并支持单选某个书源，默认全选；在线书详情、加入书架、按章在线阅读；阅读器顶部菜单下增加可横滑、可复制的「原文网址」；在线失败可原地重试。书源为 Legado JSON 子集，由内置 QuickJS 运行时执行 @js / <js> 规则（详见下文「书源」）。**用户自行导入的书源由第三方站点提供，其内容与可用性不由茉莉保证。**

## 功能

- **书源（1.1.0，新增）**：设置 → 书源：书源管理、书源发现、网络导入、本地导入；书架 ＋ 菜单新增「导入书源」；导入支持单条 / 数组 JSON、多行链接、网页 JSON、本地 .json/.txt；书源可启用 / 停用 / 删除 / 导出。内置 QuickJS 运行时执行 Legado 规则子集：searchUrl / exploreUrl / ruleSearch / ruleExplore / ruleBookInfo / ruleToc / ruleContent 的 @js 与 <js>、JSONPath（$ / $.a / [*] / ..key）、{{}} 模板、##正则## 替换、URL options（POST + headers + body）、书源 header、jsLib 与 Java 兼容层（Base64 / MD5 / BigInteger / RSA / X509 / MessageDigest / StringBuilder / ByteArrayOutputStream / Arrays 等）；发现页支持 select 频道切换（source.getVariable / setVariable + java.refreshExplore）。已用用户提供的「连尚读书」书源真实接口跑通（发现 148 个分类、分类列表、搜索、详情、目录、正文 RSA 解密）。书架搜索：范围行可选书架与书源（默认全选），长按书源可只搜该源；结果分「书架命中」与按源分组在线结果；在线书详情展示封面、作者、分类、字数、最新章节、简介与原文网址，可加入书架并阅读；在线章节失败可原地「重试」。

- **本地导入**：TXT / EPUB / Markdown（.md/.markdown/.mdown/.mkd）/ 非 DRM MOBI、AZW、AZW3，SHA-256 去重；应用内选文件、第三方「打开方式」/分享均可；1.1.0 起导入先询问：授权引用原文件（EPUB 不复制）/ 复制一份 / 取消。Android 清单（含 INTERNET 权限、用途说明）和 `content://` 临时授权/引用通道有回归测试。MOBI6 尾部数据解剥、PalmDOC 压缩与真实 MOBI6+KF8 合订文件的第二头部索引偏移均有真实样书回归。Markdown 支持 YAML title/author、标题、段落、引用、嵌套列表、代码块、GFM 表格、强调/删除线/链接等常用语法；MOBI/AZW3 支持未压缩/PalmDOC、MOBI6 及常见 KF8 头、EXTH、图像与标题粗分章。导入失败给可读提示，逐本隔离、进度可见。
- **存储零复制**：EPUB 引用用户原文件（持久授权 + fd 直读按章懒加载），导入大书不让应用占用同步涨；TXT / Markdown / MOBI / AZW3 解析入库后不留副本。原文件被删/授权失效时书保留为坏书，可重新选择文件恢复（进度、书签、划线保留）；仅真不可寻址时才降级复制并明确提示占用与释放路径。
- **TXT**：编码识别（UTF-8 / UTF-16 / GBK / Big5 / GB18030 等，乱码拒绝入库）；章节识别含卷/番外编号重启、装饰符号剥离、名单类数字行不误切；不编造章节号，无标记文件保持单章。
- **EPUB 2/3**：container → OPF → manifest/spine → nav/NCX；富文本渲染（CSS 级联、色框、列表表格、SVG、内嵌字体、脚注/内链跳转、浮动图文环绕/固定版式整页缩放/竖排/position定位/多栏，降级边界见 NOTES）；不执行脚本、不加载远程图片。
- **阅读器**：真实 `TextPainter` 预分页，进度用「章节 + 内容块 + 字符偏移」锚点；五种翻页方式（滑动/覆盖/滚动/仿真四项一行 + 无动画单独一行，界面设置选择持久化、即时生效；点按/滑动/连点队列一致，跨章跟指衔接，分页几何五方式一致；仿真为纯 Dart 页角卷曲、背面镜像透字，跨章转场同样卷页不降级（向前旧章末页卷走露出新章首页、向后新章末页左上卷回盖住；右上/右中/右下抓取三档折线角度；长按右上/右下/左上页角可自由拖动跟手，松手按进度/速度完成或回弹））；目录/书签/划线/笔记四页抽屉；双手柄长按选文（复制/五色划线/笔记/字典/搜本书）；书内搜索（简繁双向匹配）；书签；亮度/常亮/音量键翻页/自动翻页/睡眠定时；图片放大；大章分片分页让出主线程（与同步分页逐页一致）；主流基线网格排版（1.0.32，1.0.33 扩到无盒普通流全部文本：EPUB 仿标题段落 fontScale/line-height/span 只放大字形不占分数行，满页末行同底边）：固定行高、页容量/段距/章标题/标题引用分隔线占整行，满页末行同底边由构造保证，旧拉伸凑底边逻辑删净；正文默认两端对齐（右边距逐行对齐），网格余量吸收进上下安全区 pad（1.0.34 移出分割线间隙），dividerGap 与四边距恒为声明值、逐页一致，调行距/字号/左右边距互不泄漏；边距 0 档上下正文紧挨分割线不重叠无色块遮挡、左右贴屏边不裁字。行高单一化（行盒=量化行高）、段距入网格、原子块后相位垫回网格。EPUB absolute 标题药丸按原书 CSS 小药丸压边框顶边（不继承容器盒装饰、宽度随字、显式 line-height 尊重源 CSS 不被字形地板顶高；连续同签名盒按源容器分盒、旧书靠标题 overlay 回退分盒）。EPUB 表格尊重源 CSS：声明列宽归一化保比例、整表等比缩放（字体+padding）、能在一页全显示就整表一页（1.0.35，允许字小至约 6dp、不横滚不拆行，剩余高度不够整表推下一页；超页才降级逐行拆/切片/宽表横滚，降级路径 td 约 12dp 下限）、长按表格像图片查看大图全屏缩放（fit 全表后捏合/双击放大）或复制表格文本、长文左对齐、rowspan 感知列号/组不切/跨页重绘、切片对齐行高不裁字、border-collapse/单元格 padding 与字体。聊天群气泡（break-inside:avoid，旧书形态启发式）整组不拆页；absolute 药丸只在盒首片、max-content 不换行；手动翻页后点中间只呼菜单不翻页；行距滑杆显示实际倍率。边距独立：首次调正文左右时同侧页眉/页脚跟随值冻结为当前有效值之后独立，自动/跟随正文/跟随字号标识、单字段长按复位、边距恢复自动覆盖边距页 12 条。目录正序/倒序切换持久化；抽屉/弹窗无右上关闭按钮（手柄下拉/点 scrim/返回关闭）。
- **界面**：三套阅读配色（素白 / 月灰 / 宣纸）+ 自定义背景图；字体（宋体内置、系统字体、用户导入 ttf/otf/ttc 与 WOFF/WOFF2；嵌入字体同支持 WOFF/WOFF2）、字重/字号/字距/行距/段距/缩进、简繁互转、页眉页脚信息模板（{章节}{时间}{电量图标}{页码}{总页数}{书名}{阅读进度}）自由组合。
- **外观**：白蓝双主题（白天 #F4F8FF 纸面/白卡/#1565E8 accent，黑夜深蓝纸面/蓝白字），跟随系统 / 白天 / 黑夜三档全软件同步；语义色令牌统一，次级文字与 accent 双主题对比度 ≥4.5:1，冷蓝阴影。
- **转场与抽屉**：全软件一套进入/返回动画——所有 push 页走框架页面路由 + 单一 `PageTransitionsTheme`（Android PredictiveBack 跟指预览、松手 commit/滑回取消，push/程序 pop 走 FadeForwards 250ms（1.0.19 全软件动画统一 Durations.medium1；1.0.17 全软件动画统一降一档令牌；1.0.18 页面转场再降至 Durations.short4，缩短进入动画期间预返回不认领窗口，进入/返回同令牌））；1.0.16 起抽屉与弹窗本身就是非不透明页面路由（`PageRoute` + `MaterialRouteTransitionMixin`，即 `MaterialPageRoute` 自身的 mixin；其构造器断言 opaque，故不子类化它），浮动卡/弹窗外观与 35%–92% 屏高抽屉规范不变，scrim 点按关闭、嵌套一次只关一层、返回值语义不变，无手势转发器、无手写 transform；书架、统计、设置是同级三根页（底栏切换，不用抽屉）。
- **书架**：点按进阅读器、长按进详情（1.1.0 详情页 Editorial 重设计：大封面、六项统计条、查看书签、编辑书籍、书籍档案；底部「目录」与「开始/继续阅读」双胶囊，目录与阅读器内同一组件（目录/书签/划线/笔记四页，划线与笔记互斥拆分），选章/书签/划线直达阅读器定位；收纳键含编辑书名/作者/封面、置顶、删除）；筛选/排序/网格列表/搜索；继续阅读卡。1.1.0：书架向下滚动后原顶部搜索按钮滚出视野时，在 ＋ 上方出现浮动搜索按钮（滚动迟滞 120/88）；＋ 改为「导入文件 / 导入书源」选择菜单；书架搜索范围可选书架与书源（默认全选，可单选某个书源）。
- **合集页（1.1.0）**：书签 / 划线 / 笔记三页顶部信息栏与标题居中；书签支持多选批量删除（系统返回先退出多选）；划线 / 笔记页签同样居中。
- **界面（1.1.0）**：清理统计 / 详情 / 设置等页面的圆角卡片式堆砌，改为 Editorial 开放排版；统计与设置页顶部/底部使用上下模糊过渡（EdgeBlurBand）；昼夜切换双向同曲线同起点（白→黑不再前半段不动后跳变）；行距等滑条不再显示刻度圆点；弹窗/弹层跟随当前主题（黑夜同款语义色）。
- **统计**：底栏三根页之一（书架/统计/设置）。今日焦点、总览、周/月趋势柱图（拖动读值）、26 周热力图、摘录计数；数据只存本机、不随备份，30 秒记账、后台不计，跨午夜按日切分。
- **分享**：划线/书签多选分享，素笺 / 夜航 / 极简三式样卡（书名作者封面），打开预览不自动复制，点复制才复制，可存图（超长卡条数/像素硬截断）；无系统分享目标时明确提示、不静默复制。
- **数据**：进度/书签/划线/设置存 Drift/SQLite；备份单 JSON（合并/覆盖、校验和、坏文件事务回滚、未导入书记录待匹配）；系统云备份已关闭（allowBackup=false），换机靠备份导出。
- **品牌**：蓝色手写体 M 标；删黑体保留宋体，UI 走系统字体；欢迎流程三页（欢迎语 + 隐私协议 + 免责声明）。

## 运行与构建

环境：Flutter 3.50.4 / Dart 3.14.4、JDK 21、Android SDK。构建细节与已踩的坑（离线依赖仓、Gradle 同进程、中文文件名编码等）见项目根目录 `NOTES.md`。

```bash
flutter pub get
flutter test -j1
flutter analyze
flutter build apk --release --target-platform android-arm,android-arm64
```

产物：`build/app/outputs/flutter-apk/app-release.apk`。正式签名需在项目外备好 keystore 并按 `android/app/build.gradle.kts` 的解析方式提供（缺失时回退 debug 并大声警告，正式包勿用回退产物）。

真实样本复测（可选，样本不进仓库）：

```bash
MOLI_REAL_SAMPLES="/path/a.epub;/path/b.txt" flutter test test/real_samples_test.dart
```

## 代码地图

```
lib/
  core/                 app_theme（白蓝语义令牌/转场/抽屉规范）、reader_settings、content_block、moli_date、duration_format
  data/                 Drift 表定义、AppDatabase、LibraryRepository、备份、reading_stats
  import/               TXT/EPUB/Markdown/MOBI/AZW3 解析与导入、WOFF2 解码、fd 直读、编码识别
  features/library/     书架、统计、设置（三根页）、详情、划线/书签、备份
  features/reader/      分页、阅读器、界面面板、书内搜索、图片查看
  features/sources/     书源模型与存储、HTTP、Legado 规则引擎、QuickJS 桥、发现/详情/导入/管理
  third_party/quickjs/  内置 QuickJS FFI 运行时（vendor 自 flutter_js 0.8.7）
  features/onboarding/  欢迎流程、隐私协议/免责声明
  widgets/              悬浮按钮、统一抽屉/确认框/多选栏、底栏、短提示、分享卡、封面
test/                   按版本命名的回归测试（fix_1_0_x_*、fix_1_1_*）+ 导入/分页/仓库/流程/书源
assets/brand/           moli_mark.png（蓝色手写体 M）
assets/fonts/           NotoSerifSC-VF.ttf、OFL.txt（UI 与黑体走系统字体）
```

## 已知限制

- 书源只实现 Legado 规则的常用子集：不支持 JS 内 java.ajax / 登录 / Cookie 持久化 / 付费章节 / 书源订阅；在线正文内嵌图片暂不显示（正文文本正常）；只支持公开可访问书源，抓取失败以中文原因提示。允许 http 明文书源（用户自行承担来源可信度）。
- 暂不支持 PDF / 漫画；听书 TTS 未立项。MOBI/AZW3 仅做非 DRM 的基础支持：DRM 加密、Huff/CDIC 压缩明确拒绝；复杂固定版式/MOBI 内嵌 CSS 与字体的完整还原未保证。测试已包含余华套装真实 MOBI 的人工全书质量核对，以及 MIT 许可的公开真实中英文 MOBI6+KF8 合订 AZW3 夹具（`test/fixtures/real_azw3/`）的持久回归；真实书仍可能有关联样式/重复小标题等结构边界，不保证所有样书逐像素一致。
- AVIF/HEIC/HEIF：桌面 flutter_tester 已用 libheif 官方真实样例做 sniff+实际解码回归（`test/fixtures/modern_images/`）；Android 依赖系统 ImageDecoder（HEIC 从 API 28 起，AVIF 通常需 API 31+ 且设备支持对应编码，24–27 不支持；未真机验证，动画 HEIF 不承诺）。
- WOFF2/WOFF：支持 WOFF1 zlib、WOFF2 Brotli 与 glyf/loca/hmtx 解码后加载；不支持字体集合(ttcf)及未知变换，CFF 路径没有真实字体 fixture 回归。
- Markdown 不是完整 CommonMark/GFM：不支持 reference links/raw HTML blocks/task checkbox；图片降级为 alt+URL；引用内标题/列表/代码等复杂嵌套丢部分结构。
- EPUB 流式书重排版阅读；固定版式图片页整页缩放，固定版式文本块仍流式重排（降级）；DRM 加密书不支持。
- 翻页五种（滑动/覆盖/滚动/无动画/仿真）；仿真手感与帧率待真机验证。
- 帧率/手感类结论以真机验证为准，自动化测试不宣称保证 120Hz；1.0.16 性能真机清单（`PERFORMANCE.md`）全部未验证，待真机每项测 3 次填平均/最大/原始日志后再下结论。
