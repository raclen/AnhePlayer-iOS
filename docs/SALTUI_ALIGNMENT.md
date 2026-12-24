# iOS SaltUI 风格对齐

## 实现边界

- 本客户端继续使用 SwiftUI，不引入 Kotlin / Compose Multiplatform，也不声明已经集成 SaltUI 组件库。
- 参考 SaltUI 的主题、页面分组、控件和 Sheet 交互；播放、音源、导入、账号、备份及队列数据流程不因换肤改变。
- 原生 `NavigationStack`、`List`、`ScrollView`、`Menu` 和 `sheet` 负责导航、惯性滚动、手势仲裁、键盘与安全区域。不模拟 Compose 的滚动或返回手势。

## 参考基线

2026-12-23 基于 [SaltUI 3.1.0 源码](https://github.com/Moriafly/SaltUI/tree/8da6660535bfefcb2443c0382e8607163afe0b7a) 完成全量 24 个 UI 视图的 SaltUI 3.1.0 iOS 视觉体系深度对齐，本地参考仓位于 Git 忽略的 `gittemp/SaltUI/`。

| 领域 | 上游参考 | SwiftUI 映射 |
| --- | --- | --- |
| 颜色与语义 | `SaltColors.kt` 的 iOS 页面、卡片、浮层颜色与语义色 | `AnheTheme.paper`、`panel`、`popup`、`text`、`subText`、`stroke`、`subtleSurface`、`trackInactive`；珊瑚红 `accent` / `accentSurface` / `onAccent` 保留品牌，新增 `success` / `warning` / `danger` / `info` 四组语义前景色与淡底色 |
| 尺寸与发丝线 | `SaltDimens.kt`：iOS Item 52、图标 22、主边距 16、次边距 12 | `AppLayout` 的设置尺寸（52 / 22 / 16 / 12）与 1 物理像素 hairline 描边；歌曲行 64、封面 48、迷你播放器 64、按钮最小热区 44 与播放器留白 32 保持既有约定 |
| 圆角与质感 | `SaltShapes.ios.kt`：16 / 26 / 36 | `AnheShape`（`badge = 8`、`thumb = 10`、`small = 16`、`medium = 26`、`large = 36`）全部采用 `.continuous` 曲率；`.anheCardSurface(radius:)` 与 `.anheFloatingSurface(radius:)` 提供统一卡片与悬浮毛玻璃胶囊表面 |
| 字体 | `SaltTextStyles.ios.kt` 与共享文字层级 | `AnheTypography`（`main`、`sub`、`paragraph`、`title`、`sheetTitle`、`section`、`outerTitle`、`badge`）全部支持动态字体缩放，不锁死字号 |
| 页面与列表 | [BasicScreen / ScreenCard](https://moriafly.com/program/salt-ui/screen.html) | 原生标题栏 `.anheNavigationStyle()`、分组标题 `AnheItemOuterTitle`、底部说明 `AnheItemOuterTip`、分主题 `.anheSettingsListStyle()` / `.anheLibraryListStyle()` |
| 控件与状态 | [Item](https://moriafly.com/program/salt-ui/components/items.html)、[基础组件](https://moriafly.com/program/salt-ui/components/primitives.html) | `AnheButtonStyle`（`.primary`/`.secondary`/`.subtle`/`.plain` + `compact` + 弹簧按压缩放）、`AnhePillButtonStyle`、`AnheIconButtonStyle`、`AnheSegmentedPicker`、`AnheItemInfo`、`AnheItemRow`、`AnheItemSlider`、`AnheItemEdit`、`AnheBadge`、`AnheStateCard`、`AnhePaginationFooter` |
| 悬浮底栏 | Salt Player 悬浮迷你播放器胶囊 | `PlayerBar` 与 `RadioMiniBar` 统一为 `AnheShape.medium` 悬浮毛玻璃胶囊（12pt 水平边距、64pt 高度、独立 44pt 控制热区） |
| 模态面板 | [Sheet](https://moriafly.com/program/salt-ui/sheet.html) | `.anheSheetStyle(detents:)` 统一原生 medium / large 停靠、可见手柄与圆角；深色播放页内嵌的歌词/匹配/音效面板保持暗色沉浸体验；iOS 16.4 起设置背景与圆角，16.0 保留系统面板外观 |
| 侧栏 | 安卓 MainNavigation.kt：屏宽 78%，限制 272–320dp | 对齐相同逻辑宽度规则；主内容、标题栏与悬浮底栏同步平推，不缩放 |

## 不可破坏的交互

- 侧边栏宽度对齐安卓：屏宽 78%，限制 272–320pt，主页面、标题栏和迷你播放器随抽屉一起横向平移，不覆盖或缩放主页面。极窄窗口保留至少 44pt 的关闭命中区，不再按屏宽 65% 计算。边缘右滑打开和左滑关闭共用跟手位移，松手优先参考快速滑动，慢拖按 42% 阈值归位；点主页面遮罩、关闭按钮或菜单项仍可收回。不新增底部 Tab，不累积横向模块切换历史。
- 迷你播放器中封面与标题负责展开，播放和下一首独立命中，不让子控件同时触发展开。
- 全屏播放器继续使用封面 / 歌词横向分页、固定进度区与五列工具栏；默认沉浸式布局（全宽羽化封面、悬浮标题栏、两行歌词预览、封面三段采样背景），可在播放设置或「更多」菜单切换经典封面（三行预览）；深色遮罩保证背景封面的可读性。
- 队列按条目 UUID 处理重复歌曲。搜索、多选、定位与顺序调整继续遵循原有条件；关闭面板不清空队列、不停止播放。
- 设置开关只有一个状态写入入口，保留原生 VoiceOver 开关语义。减少动态效果时不增加缩放动画；减少透明度或增强对比度时，浮层和标题栏使用实色。
- 文件选择器、账号登录和恢复确认保留各自生命周期，不把业务表单的关闭权限替换成通用自动关闭逻辑。

## 验证边界与人工 Todo

不新增 UI 单元测试或 UI 测试脚手架。Windows 的 Swift 语法解析、工程引用检查和 JS 协议测试不能替代 Xcode 编译，更不能替代真机验收。真实 iPhone 编译仍由已有 macOS CI 完成；本轮未授权提交、推送或发版时不触发远端流程。

- [ ] iOS 16 和较新系统：浅色 / 深色的设置卡片、列表、迷你栏及队列文字可读。
- [ ] 窄屏与最大动态字体：侧栏关闭按钮、搜索控件、账号选择栏、队列操作区不挤压或越界。
- [ ] 开关分别点标题和开关本体，只切换一次；VoiceOver 能正确读出开关与选中状态。
- [ ] 侧栏按屏宽 78% 自适应，限制 272–320pt，主页面、标题栏和迷你播放器同步推移，不缩放或重新排版；窄屏和旋转后的剩余点击区可关闭。
- [ ] 边缘右滑和左滑均跟手；短拖回弹、快速甩动、点遮罩、关闭按钮和选菜单项可正确归位，纵向菜单滚动不误触关闭。
- [ ] 导航返回、电台显式退出维持原流程；抽屉展开时后台内容不可误触，VoiceOver 焦点进入菜单并可退出。
- [ ] 迷你栏点播放 / 下一首不展开；点封面或文字、上滑文字区域可展开。
- [ ] 播放器封面 / 歌词切换、拖动进度、上下首、音效、队列和关闭操作正常。
- [ ] 队列展开 / 收起、筛选、多选移除、重复曲目、定位当前项与拖动顺序正确，关闭后仍播放。
- [ ] 减少动态效果、减少透明度、增强对比度和 VoiceOver 下均可操作。
- [ ] 搜索提交 / 清空 / 内容切换 / 平台切换、排行榜与热门歌单分页仍走原有请求流程。
- [ ] 导入、登录、WebDAV 预览与确认不会因通用样式改变时序或触发额外请求。
