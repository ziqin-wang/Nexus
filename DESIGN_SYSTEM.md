# NEXUS 设计系统

代码位置：`Sources/NexusApp/DesignSystem/`（`Theme.swift`、`Components.swift`、`Charts.swift`、`Graphics.swift`、`FlowLayout.swift`）。

## 原则

- 原生 macOS：系统侧边栏材质、统一工具栏、原生表单、表格、菜单与快捷键。
- 大道至简：每个元素都要有存在的理由。常用操作直接可见，低频操作放进菜单、检查器或悬停时出现。
- 克制：层级来自排版和间距，不靠描边、阴影、渐变或图标底块。内容直接放在页面上，只有需要归为一组时才用面板。
- 颜色有含义：强调色只表示“可以操作”或“已选中”；普通数量一律用数据色 `data`；状态色只在异常时出现。
- 图形要能自己说明白：每条线、每根柱子都有日期、名称或悬停提示。说不清含义的图形不画。
- 诚实：模拟模式在侧边栏底部常驻紫色标识，侧边栏隐藏时改在工具栏显示；不可用的读数显示“不可用”及原因；数据来源用标签标出。
- 颜色从不单独表达含义：每个状态都配有图标和文字。

## 颜色

| Token | 浅色 | 深色 | 用途 |
|---|---|---|---|
| canvas | #FFFFFF | #18181B | 页面 |
| surface | #F6F6F7 | #212125 | 面板，无描边无阴影 |
| raised | #FFFFFF | #2B2B30 | 面板上的控件、弹窗 |
| track / hover | 黑 7% / 4% | 白 10% / 5.5% | 仪表底槽、悬停 |
| hairline | 黑 8% | 白 9% | 分隔线、网格线 |
| data | #5B6EE1 | #7D8FF2 | 圆环、仪表、柱形、单条折线；底槽为同色 16% |
| dataSecond | #00B894 | #00A888 | 同一张图里的第二条线 |
| dataSoft | 同色淡化 | 同色淡化 | 预计而非已发生的数量 |
| share(0…4) | 同色由深到浅 | 同色由亮到暗 | 整体中的各部分，最大的在前，其余为灰 |
| accent | #3D52D5 | #8FA0FF | 选中、可操作；其上的文字用 onAccent |
| simulated | #7A5AC8 | #B08CFA | 模拟数据标识 |

状态色（两种模式一致，Warning 在浅色下加深以保证可读）：good #0AAC23 · warning #E59A00/#FBB315 · serious #F18A59 · critical #DC3C3D · unknown 灰 · paused 灰蓝。对应 `Tone` 的图标：✓ 圆、⚠ 三角、! 圆、× 八边形、i 圆、? 圆、暂停。

### 图表配色

八色分类色板（浅/深两套步进，已按色觉缺陷与相邻对比验证的顺序）：蓝、橙、青、黄、品红、绿、紫、红。规则：
- 按实体分配颜色（GPU 0 永远是蓝色），从不按排名循环。
- 单一序列用 `data`，两条线用 `data` 与 `dataSecond`；多序列只用线并显示图例（`FlowLayout` 自动换行）。
- 整体的构成用 `share` 单色阶，不用彩虹色。带身份的对象（Claude Code、Codex）保留自己的颜色。
- 量级用单色深浅（`IntensityRows`、`ActivityGrid`）。
- 不同货币或不同单位绝不画在同一坐标轴上（订阅支出一次只显示一种货币）。
- 所有折线图有十字准线 + 悬停提示；纵轴范围固定（百分比 0–100），实时更新不会跳动；数据还很少时横轴只取有数据的一段；时间轴按整秒/分钟/小时/天取刻度，最后一个标签右对齐避免截断。

## 字体

系统字体（中英文均为 SF / 苹方）。

| Token | 规格 |
|---|---|
| pageTitle | 22 semibold |
| sectionTitle | 15 semibold |
| cardTitle / body | 13 semibold / 13 regular |
| callout / caption / micro | 12 / 11 / 10 semibold |
| hero / metricL/M/S | 40 / 26 / 19 / 14 medium，等宽数字；一页最多一个 hero |
| mono | 12 / 11 等宽（主机、命令、路径） |

## 间距与形状

间距：2 · 4 · 8 · 12 · 16 · 24 · 32。圆角：6（标签）· 9（行、提示框）· 12（卡片）。页面内边距：水平 24、垂直 20。

## 组件

- 结构：`Page`、`SectionTitle`、`Card`、`CardHeader`、`CardColumns`（等宽卡片，放不下就换行）、`InspectorLayout`（宽窗口并排显示检查器，窄窗口整页显示并提供“返回”）、`PropertyRow`、`KeyValueRow`。
- 操作：`.quiet` 按钮样式、`CheckCircle`、`InlineText`（点击文字即可编辑）、`hoverHighlight`、`clickable`、`valueMenu`、`RangePicker`。
- 数量：`MeterBar`、`SegmentBar`（段间 2 px 间隙）、`RingGauge`、`MetricBlock`、`TimeSeriesChart`、`SeriesStatsRow`、`LegendSwatch`。
- 图形：`DayStrip`（未来若干天的日期条）、`ShareRing`（构成圆环，悬停高亮）、`IntensityRows`（多设备随时间的深浅）、`ActivityGrid`（每日活动）、`MilestoneLine`（里程碑时间线）。
- 状态与标识：`StatusPill`、`StatusDot`、`SimulatedBadge`、`ProvenanceBadge`、`TagChip`、`Monogram`、`UnavailableValue`、`EmptyStateView`、`Notice`、`LoadingRow`、`unreadableNotice`。
- 弹窗与气泡一律加 `.panelSurface()`，打开时用 `.takesFocus()` 把光标放进第一个输入框。

## 窗口宽度

最小窗口（内容区 900 × 600）下不得裁切内容、不得把侧边栏挤出窗口。优先用 `ViewThatFits`、`CardColumns` 自然改排；列表 + 详情页用 `GeometryReader` 收窄列表。需要按宽度改排时用 `.offeredWidth($width)` 测量可用宽度，不要测量内容自身的宽度。自定义 `Layout` 必须能处理无限宽度的提案。

## 撤销

可撤销的操作不弹确认框，直接执行并在提示条提供“撤销”（8 秒，或 ⌘Z）。只有无法恢复的操作才先确认。

## 品牌

原创图标与标志：六边形节点星座（六个外围节点 + 中心核心节点），深靛蓝底，靛蓝→青色连线渐变。图标由 `Scripts/make_icon.swift` 用 CoreGraphics 生成。

## 状态覆盖

加载（`LoadingRow`、图表“正在采集数据…”）、空数据（`EmptyStateView`）、离线（卡片降低不透明度 + “最后已知”标签）、错误（`Notice` critical）、数据文件损坏（`unreadableNotice`）、权限不足（`UnavailableReason.permissionDenied`、通知授权提示）、未配置（`notConfigured`、检测“未配置”说明）、模拟数据标识、工具提示（`.help`）、键盘快捷键与 VoiceOver 标签。
