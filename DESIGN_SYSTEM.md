# NEXUS 设计系统

代码位置：`Sources/NexusApp/DesignSystem/`（`Theme.swift`、`Components.swift`、`Quiet.swift`、`Charts.swift`、`Graphics.swift`、`TwoColumns.swift`、`FlowLayout.swift`）。

## 原则

- 原生 macOS：系统侧边栏材质、统一工具栏、原生表单、菜单与快捷键。
- 大道至简，但不省：数据和图都要在，功夫花在陈列上。每个元素都要有存在的理由；常用操作直接可见，低频操作放进菜单、检查器或悬停时出现。
- 先说最要紧的：页面开头是一个主数字（旁边最多三个指标）或一排读数，其余按重要程度往下排。同一个数字一页只出现一次。
- 克制：层级来自排版和间距，不靠描边、阴影、渐变或图标底块。图、表格和列表直接放在页面上；每页最多一块底色面板，留给最需要连着看的一组读数。设置表单、看板和命令原文除外。
- 说明不占位置：解释放进悬停提示、可展开的段落或页尾一行；提醒只在有事时出现。
- 颜色用来认东西：模块、指标、模型和订阅各有固定的颜色，在哪一页都一样，只有一个时也用它自己的颜色。强调色只表示“可以操作”或“已选中”；琥珀和红只在需要注意时出现。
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
| data | #5B6EE1 | #7D8FF2 | 没有自己颜色的数量，例如实验进度、支出；底槽为同色 16% |
| dataSoft | 同色淡化 | 同色淡化 | 预计而非已发生的数量 |
| share(0…4) | 同色由深到浅 | 同色由亮到暗 | 整体中的各部分，最大的在前，其余为灰 |
| accent | #3D52D5 | #8FA0FF | 选中、可操作；其上的文字用 onAccent |
| simulated | #7A5AC8 | #B08CFA | 模拟数据标识 |

状态色（两种模式一致，Warning 在浅色下加深以保证可读）：good #0AAC23 · warning #E59A00/#FBB315 · serious #F18A59 · critical #DC3C3D · unknown 灰 · paused 灰蓝。对应 `Tone` 的图标：✓ 圆、⚠ 三角、! 圆、× 八边形、i 圆、? 圆、暂停。

### 图表配色

八色分类色板（浅/深两套步进，已按色觉缺陷与相邻对比验证的顺序）：蓝、橙、青、黄、品红、绿、紫、红。规则：
- 按实体分配颜色，从不按排名，也不因为只剩一个就换成中性色。只用一个工具、一个模型的人看到的页面，同样要好看。
- 指标：CPU 蓝 `cpu`、内存青 `memory`、磁盘品红 `disk`、GPU 紫 `gpu`、电池绿 `battery`、下行蓝 `download`、上行橙 `upload`。控制台、本机监控、服务器和菜单栏一致。`Tone.load` 平时返回指标色，超过阈值才变琥珀或红。
- 同一张图里的第二条线：同一种指标用同色相的深浅（内存与压力、读取与写入），不同指标各用自己的颜色。内存构成用内存色的四级深浅。
- 模型：每家一个色系（Claude 暖，GPT 冷，各 5 色；Gemini 绿、其他紫，各 3 色），由 `NX.model` 给出，谁用哪一个由核心层的 `ModelHue` 按首次使用的顺序决定。新增颜色时，同一色系内两两都要分得清：正常视觉 ΔE 约 15、色觉缺陷约 8 以上。
- 估算与已知费用画在一起时，估算保留六成颜色（`NX.estimated`），并注明“淡色为估算”；只有估算时用原色。
- 没有身份的构成用 `share` 单色阶，合并的“其他”用中性灰 `others`。
- 量级用同一颜色的深浅（`IntensityStrip`、`ActivityGrid`）。
- 模块：`NX.module` 只给图标上色，用在侧边栏、控制台区块标题、⌘K 面板和菜单栏底部，不用于数量。
- 不同货币或不同单位绝不画在同一坐标轴上（订阅支出一次只显示一种货币）。
- 折线图和柱形图都能指着看：悬停时给出日期和数值，提示框立在所指位置旁边有空位的一侧，不遮住所指的数据；折线图另有十字准线。
- 纵轴范围固定（百分比 0–100），实时更新不会跳动；数据还很少时横轴只取有数据的一段。
- 时间轴按整秒/分钟/小时/天取刻度；按天的图从今天往回数，今天始终有名字。日期立在对应时刻正下方，只有最边上的向内收，避免截断。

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

- 主次：`Headline`（主数字，旁边最多三个指标）、`Reading`（数字 + 横条）、`TrendBlock`（名称、当前值、走势）、`TrendStats`（平均、峰值、最低）。
- 结构：`Page`、`SectionTitle`、`TwoColumns`（两列，窄窗口改成上下排；标了 `FullWidth` 的部分占满整行）、`Card`、`CardHeader`、`CardColumns`（等宽，放不下就换行，各行数量尽量均匀）、`Fold`（点开才看的一段）、`InspectorLayout`（宽窗口并排显示检查器，窄窗口整页显示并提供“返回”）、`PropertyRow`、`KeyValueRow`。
- 选择：`QuietTabs`（并排的文字，选中的有浅底）、`QuietMenu`（选项多时用）、`QuietSearch`。工具栏里仍用系统分段控件。
- 操作：`.quiet` 按钮样式、`CheckCircle`、`InlineText`（点击文字即可编辑）、`hoverHighlight`、`clickable`、`valueMenu`、`RangePicker`。
- 列表：`QuietTable`（没有线的表格：点表头排序，指到的行亮起，可点开详情）、`AttentionRow`（等待处理的事项）、`CodeBlock`（命令和配置原文）。
- 数量：`MeterBar`、`SegmentBar`（段间 2 px 间隙）、`RingGauge`、`MetricBlock`、`TimeSeriesChart`、`LegendSwatch`。
- 图形：`DayStrip`（未来若干天的日期条）、`ShareRing`（构成圆环，悬停高亮）、`IntensityStrip` 与 `IntensityAxis`（多台设备随时间的深浅，共用时间轴和指针）、`ActivityGrid`（每日活动）、`MilestoneLine`（里程碑时间线）。
- 图表提示：`.chartPointer` 跟随指针并放好 `ChartTip`，`labelAnchor` 放好横轴日期。新图表直接用，不另写提示框。
- 状态与标识：`StatusPill`、`StatusDot`、`SimulatedBadge`、`ProvenanceBadge`、`TagChip`、`Monogram`、`UnavailableValue`、`EmptyStateView`、`Notice`、`LoadingRow`、`unreadableNotice`。
- 弹窗与气泡一律加 `.panelSurface()`，打开时用 `.takesFocus()` 把光标放进第一个输入框。

## 窗口宽度

最小窗口（内容区 900 × 600）下不得裁切内容、不得把侧边栏挤出窗口。放不下时换行、合并或改画法，不丢数据：几列合成一列，圆环改成同色横条；名称实在太长才截断，并在悬停时给出全文。优先用 `FlowLayout`、`CardColumns`、`TwoColumns` 自然改排；列表 + 详情页用 `GeometryReader` 收窄列表。`ViewThatFits` 里只放文字和图形：它每次测量都会重建内容，系统控件（选择器、菜单、输入框等）经不起，测试会检查。需要按宽度改排时用 `.offeredWidth($width)` 测量可用宽度，不要测量内容自身的宽度。自定义 `Layout` 必须能处理无限宽度的提案。

## 撤销

可撤销的操作不弹确认框，直接执行并在提示条提供“撤销”（8 秒，或 ⌘Z）。只有无法恢复的操作才先确认。

## 品牌

原创图标与标志：六边形节点星座（六个外围节点 + 中心核心节点），深靛蓝底，靛蓝→青色连线渐变。图标由 `Scripts/make_icon.swift` 用 CoreGraphics 生成。

## 状态覆盖

加载（`LoadingRow`、图表“正在采集数据…”）、空数据（`EmptyStateView`）、离线（读数变淡，标题旁注明“最后已知”）、错误（`Notice` critical）、数据文件损坏（`unreadableNotice`）、权限不足（`UnavailableReason.permissionDenied`、通知授权提示）、未配置（`notConfigured`、检测“未配置”说明）、模拟数据标识、工具提示（`.help`）、键盘快捷键与 VoiceOver 标签。
