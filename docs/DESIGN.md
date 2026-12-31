# ElysiumPlayer UI Design System & Visual Principles

> 本规范基于 **Apple Human Interface Guidelines (macOS)** 与 **Spotify Desktop** 的视觉秩序原则，并沉淀了 ElysiumPlayer 多轮桌面端体验打磨中暴露的真实问题。任何新增或修改桌面端/跨端 UI 的改动，在提交或交付前都必须逐条通过文末的「交付前设计师自检清单」。

---

## 1. 空间层级与边距规范（Spatial Hierarchy & Gutters）

桌面端界面的秩序感来自明确的**父子层级**与**垂直对齐基准线**。

### 1.1 父级框架栏（Chrome Layer）vs. 子级内容区（Content Layer）
- **父级框架栏**（顶部跨分区栏 `_SectionStrip`、底部常驻播放栏 `GlobalPlayerBar`）：
  - 属于窗口级的全局控制框架，左右外边距**更贴近窗口边缘**，用于形成视觉「画框」，凸显其父级地位。
  - 规范值：桌面/中宽窗统一 `16px`（`AppSpacing.md`），紧凑小窗 `12px`。
- **子级内容区**（二级标题行「全部 N 首 + 播放全部 + 导入音乐」、搜索与排序/视图行、筛选 Chip 行、歌曲网格/列表）：
  - 嵌套在父级框架内部，左右外边距**大于或等于父级框架栏**，且**同一面板内所有纵向堆叠行的左右边距必须像素级完全一致**。
  - 规范值：统一使用内容面板自身宽度的 `layout.pageGutter`（紧凑 `12px` / 中等 `16px` / 展开 `24px` / 宽屏 `32px` / 超宽 `40px`）。

### 1.2 禁止跨基准混用（Zero Cross-Source Gutter Drift）
- **硬性铁律**：同一内容面板内，**严禁**部分行使用 `AppResponsive.of(context)`（读取整个窗口宽度 `MediaQuery`），另一部分行使用 `AppResponsive.fromConstraints(constraints)`（读取去掉侧边栏后的内容区宽度）。
- 当存在左侧导航栏（约 `220px`）时，二者会落入不同的宽度断点（例如 `40px` vs `32px`），直接导致左右边缘错位 `8px`。
- **正确做法**：凡是位于侧边栏右侧的内容页面（如 `LocalLibraryExplorerScreen`、`LibraryExplorerHeader`、`LocalLibraryExplorerViews`），统一由 `LayoutBuilder` + `AppResponsive.fromConstraints(constraints)` 计算 `pageGutter`。

---

## 2. 4px / 8px 网格与呼吸感（Spacing & Rhythm）

所有间距必须来自 `AppSpacing`（`xs = 4`、`sm = 8`、`md = 16`、`lg = 24`），杜绝随意硬编码或过密挤压：

| 场景 | 规范间距 | 说明 |
| --- | --- | --- |
| 顶部分区 Chip 之间（歌曲 / 艺人 / 专辑 / 收藏 / 歌单） | `8px`（`AppSpacing.sm`） | 禁止使用 `4px`，避免标签粘连拥挤 |
| 顶部右上角操作按钮之间（歌单下载 / 搜索 / 跨设备传输） | `8px`（`AppSpacing.sm`） | 与左侧 Chip 保持一致的节奏感 |
| 内容区二级标题与主按钮之间（`全部 1 首` -> `播放全部`） | `16px`（`AppSpacing.md`） | 区分标题信息与主操作按钮 |
| 内容区行尾工具图标之间（导入 / 文件夹 / 刷新 / 标签；排序 / 视图） | `4px`（`AppSpacing.xs`） | 同一工具组内紧密聚合，盒体一致 |
| 搜索框行 -> 筛选 Chip 行的纵向间距 | `16px`（`AppSpacing.md`） | 保证功能区块之间的清晰呼吸感，禁止 `8px` 贴死 |
| 底部播放条右侧功能图标之间 | 宽窗 `10px`，中小窗 `8px` | 均匀留白，杜绝图标紧贴 |

---

## 3. 控件尺寸、视觉权重与 Hover 一致性（Controls & Optical Weight）

业余界面最明显的破绽，往往来自同一排按钮的**高度不一致**、**图标视觉大小不一致**、以及**鼠标悬停（Hover）圆圈大小不一致**。

### 3.1 同行等高原则（Row Height Parity）
- **顶部分区栏**：所有 Chip、药丸按钮（`歌单下载`）与圆形图标按钮（`搜索`、`传歌`）统一为 **`36px` 视觉高度**，图标统一 **`18px`**。禁止在小窗下退化成 `48×48` 巨大圆形按钮。
- **内容区二级标题行 & 搜索工具行**：主按钮（`播放全部`）与所有行尾图标按钮统一为 **`34px` 高度**，行尾图标按钮统一 `34×34` 盒体 + **`20px` 图标** + `padding: EdgeInsets.zero` + `tapTargetSize: MaterialTapTargetSize.shrinkWrap`，确保行尾最右图标像素级垂直对齐。

### 3.2 Hover 圆圈与热区绝对统一（Uniform Hover Overlay）
- **底部播放条 `GlobalPlayerBar`** 内所有图标按钮（包括复用的 `LocalFavoriteButton`、`CompactPlaybackModeButton` 以及歌词、添加到歌单、音量、更多、KTV、上一首、下一首）：
  - **必须显式固定相同的按钮盒体**：`fixedSize: Size.square(36)`、`minimumSize: Size.square(36)`、`padding: EdgeInsets.zero`、`tapTargetSize: MaterialTapTargetSize.shrinkWrap`。
  - **严禁**在同一排混用默认 `48×48` / `40×40` 的 `IconButton` 与 `34×34` 的紧凑按钮，否则鼠标 Hover 时会出现大小不一的圆形背景圈。
  - **统一图标视觉字号**：
    - 右侧功能区所有图标（歌词、收藏、添加到歌单、音量、`•••`）：统一 **`20px`**。
    - 中间播控区：主播放键 **`40×40`**（极窄窗 `38×38`），上一首/下一首 **`22px`**，左右对称辅助键（`播放顺序`、`KTV`）统一 **`18px`**。

---

## 4. 底部常驻播放条三区对称与交互规范（Player Bar Architecture）

1. **全局常驻与单一入口**：桌面端所有子页面（含 `NowPlayingScreen` 歌词页）共享同一底部 `GlobalPlayerBar`；禁止在歌词页或 `•••` 菜单中重复摆放底部栏已有的直接按钮。
2. **三区布局与居中对称**：
   - **左区（`Expanded`）**：专辑封面 + 歌名/副标题，点击任意位置切换歌词视图。
   - **中区（视觉居中）**：严格对称的 5 键播控组 `[播放顺序(18)] [上一首(22)] [播放/暂停(40)] [下一首(22)] [KTV(18)]`。
   - **右区（`Expanded` 右对齐）**：`[歌词] [收藏] [添加到歌单(仅宽窗)] [音量] [•••] [队列]`。
3. **音量控制统一规范**：
   - 宽窗与小窗统一采用「点击喇叭图标 -> 向上弹出竖向音量胶囊」交互，避免横向滑块挤占播放条空间。
   - 弹窗必须使用基于 `RenderBox.localToGlobal` 的 `Positioned` 定位 + `ValueNotifier` 局部刷新 + 独立竖向滑块控件，严禁在 `OverlayEntry` 中直接裸放未定位的 `CompositedTransformFollower` 或强行旋转 Material `Slider`，避免拖拽时产生布局/命中异常或红屏。
4. **响应降级与零溢出**：
   - 窄窗下自动将次要入口（如 `添加到歌单`）收纳进 `•••` 菜单，队列按钮精简为数字角标，确保 `600px` 到 `1920px+` 任意宽度均**零 `RenderFlex` 溢出**。

---

## 5. 原生窗口与主题一致性（Platform Chrome & Theme）

- **macOS 原生标题栏联动**：启动默认跟随暗色外观（`.darkAqua`、`titlebarAppearsTransparent = true`、背景色 `#181818`），切换明暗主题时通过 MethodChannel `lyric_forge/window_appearance` 实时同步窗口外观与底色。
- **主题切换按钮**：点击直接切换暗/亮模式（不弹二级菜单）；图标展示**目标主题**（暗色模式显示太阳、亮色模式显示月亮）；宽屏侧边栏底部左对齐，上方不加多余横线。
- **选中态表达**：`ChoiceChip` / `FilterChip` 统一设置 `showCheckmark: false`，仅靠色块与边框对比表达选中态，避免多余对勾破坏图标平衡。
- **设计 Token 约束**：所有颜色必须来自 `AppColors`（除 `Colors.transparent`），所有圆角来自 `AppSpacing`，所有字号来自 `Theme.of(context).textTheme.*`。

---

## 6. 交付前设计师自检清单（Mandatory Pre-Delivery Audit）

每次提交 UI 改动或向用户交付前，必须逐项核对以下 8 条，全部满足方可交付：

1. **左/右对齐线检查**：内容区所有堆叠行（二级标题、搜索/排序、筛选条、网格/列表）是否全部基于 `LayoutBuilder` 的同一 `pageGutter`？左右边缘是否成一条直线？
2. **父子层级检查**：顶部父级栏与底部播放条的左右外边距是否小于内容区 `pageGutter`，形成清晰画框感？
3. **间距呼吸感检查**：Chip 之间、顶部按钮之间、播放条右侧图标之间是否均 `>= 8px`？搜索行与筛选行纵向间距是否 `>= 16px`？
4. **同排等高与 Hover 一致性检查**：同一排所有按钮的高度、图标视觉大小、以及 Hover 圆形背景大小是否完全一致？
5. **对称与居中检查**：底部播放条中间播控组是否视觉居中且左右按键对称？
6. **宽窗 & 小窗零溢出检查**：在宽屏（`1280×800`）与小窗（`680–760×600`）下是否存在任何裁剪或 `RenderFlex overflow`？
7. **交互零异常检查**：弹窗、菜单、音量滑块拖拽、主题切换等交互是否经测试验证无红屏或异常日志？
8. **代码与架构门禁检查**：`dart format`、`flutter analyze`、相关组件测试、`architecture_layer_imports_contract_test.dart` 与 `source_hygiene_test.dart` 是否 100% 通过？
