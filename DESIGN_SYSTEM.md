# NEXUS 设计系统

代码位置：`Sources/NexusApp/DesignSystem/`（`Theme.swift`、`Components.swift`、`Charts.swift`、`FlowLayout.swift`）。

## 原则

- 原生 macOS：系统侧边栏材质、统一工具栏、原生表单、表格、菜单与快捷键。
- 克制：无装饰性渐变和过度玻璃效果；层级来自排版、间距和细描边。
- 诚实：模拟数据处处带紫色 **SIMULATED / 模拟数据** 标识；不可用的读数显示“不可用”及原因；数据来源用标签标出。
- 颜色从不单独表达含义：每个状态都配有图标和文字。

## 颜色

| Token | 浅色 | 深色 | 用途 |
|---|---|---|---|
| canvas | #F6F6F8 | #131315 | 内容区背景 |
| surface | #FFFFFF | #1C1C1F | 卡片 |
| sunken | #EFEFF2 | #111113 | 代码块、内嵌区域 |
| hairline | 黑 8% | 白 8% | 卡片描边、网格线 |
| accent | #4F5FF0 | #8291FF | 品牌色、选中、主要操作 |
| simulated | #8A55E6 | #B08CFA | 模拟数据标识 |

状态色（两种模式一致，Warning 在浅色下加深以保证可读）：good #0AAC23 · warning #E59A00/#FBB315 · serious #F18A59 · critical #DC3C3D · unknown 灰 · paused 灰蓝。对应 `Tone` 的图标：✓ 圆、⚠ 三角、! 圆、× 八边形、i 圆、? 圆、暂停。

### 图表配色

八色分类色板（浅/深两套步进，已按色觉缺陷与相邻对比验证的顺序）：蓝、橙、青、黄、品红、绿、紫、红。规则：
- 按实体分配颜色（GPU 0 永远是蓝色），从不按排名循环。
- 单一序列用面积渐变 + 2 px 线；多序列只用线并显示图例（`FlowLayout` 自动换行）。
- 量级用单色顺序色阶（GPU 热力格：浅蓝 → 深蓝）。
- 不同货币或不同单位绝不画在同一坐标轴上（订阅支出一次只显示一种货币）。
- 所有折线图有十字准线 + 悬停提示；纵轴范围固定（百分比 0–100），实时更新不会跳动；时间轴按整分钟/小时/天取刻度，最后一个标签右对齐避免截断。

## 字体

系统字体（中英文均为 SF / 苹方）。

| Token | 规格 |
|---|---|
| pageTitle | 22 semibold |
| sectionTitle | 15 semibold |
| cardTitle / body | 13 semibold / 13 regular |
| callout / caption / micro | 12 / 11 / 10 semibold |
| metricXL/L/M/S | 34 / 26 / 19 / 14，SF Rounded semibold，等宽数字 |
| mono | 12 / 11 等宽（主机、命令、路径） |

## 间距与形状

间距：2 · 4 · 8 · 12 · 16 · 24 · 32。圆角：6（标签）· 9（行、提示框）· 12（卡片）。页面内边距：水平 24、垂直 20。

## 组件

`Card`、`CardHeader`、`Page`、`SectionTitle`、`StatusPill`、`StatusDot`、`SimulatedBadge`、`ProvenanceBadge`、`TagChip`、`UnavailableValue`、`MeterBar`、`SegmentBar`（段间 2 px 间隙）、`RingGauge`、`MetricBlock`、`KeyValueRow`、`IconTile`、`EmptyStateView`、`Notice`、`LoadingRow`、`RangePicker`、`LegendSwatch`、`TimeSeriesChart`、`Sparkline`、`SeriesStatsRow`、`FlowLayout`、`DashboardGrid`（按行打包，4/2/1 列自适应，同行等高）。

## 品牌

原创图标与标志：六边形节点星座（六个外围节点 + 中心核心节点），深靛蓝底，靛蓝→青色连线渐变。图标由 `Scripts/make_icon.swift` 用 CoreGraphics 生成。

## 状态覆盖

加载（`LoadingRow`、图表“正在采集数据…”）、空数据（`EmptyStateView`）、离线（卡片降低不透明度 + “最后已知”标签）、错误（`Notice` critical）、权限不足（`UnavailableReason.permissionDenied`、通知授权提示）、未配置（`notConfigured`、检测“未配置”说明）、模拟数据标识、工具提示（`.help`）、键盘快捷键与 VoiceOver 标签。
