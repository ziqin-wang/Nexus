# NEXUS 架构

## 1. 构建方式

- Swift Package Manager，两个产品目标 + 一个测试目标：
  - `NexusCore`（library）：除界面外的一切，可被测试直接导入。
  - `NexusApp`（executable，产品名 `NEXUS`）：SwiftUI 界面与 macOS 系统集成。
  - `NexusCoreTests`：Swift Testing。
- Swift 6 语言模式（严格并发检查），最低 macOS 14，arm64。
- `Scripts/build_app.sh` 将可执行文件组装为 `build.noindex/NEXUS.app`（Info.plist、图标、`en`/`zh-Hans` lproj），ad-hoc 签名并启用 Hardened Runtime。文件夹名以 `.noindex` 结尾，聚焦搜索就不会把构建产物和备份当成应用列出来。
- 开发环境仅有 Command Line Tools：SwiftData 宏不可用，因此持久化使用 JSON + SQLite；`swift test` 在 CLT 下不执行 Swift Testing，`Scripts/test.sh` 通过一个小型运行器加载测试包。

## 2. 分层

```
Presentation (NexusApp)   DesignSystem · Features/* · Shell · MenuBar · App
        │  观察 @Observable Store，调用 Store 方法
Stores (NexusCore)        AppContainer · Workspace · *Store（@MainActor @Observable）
        │
Services                  LiveAccessGate · RepeatingTask · RefreshPolicy · NotificationDispatcher · TerminalLauncher · PriceDownload
Providers                 LocalMetricsProvider · ServerMetricsProvider · NetworkObservationSource（System / Simulated）
Logic                     LinuxParsers · RemoteQuery · SubscriptionMath · AIUsageMath · ConfigBundle
                          PriceRegistry · PriceFeed · PriceBook（内置、公开价目表、自填与估算的合并，见 PRICING_SOURCES.md）
                          NaturalDate · ResearchCapture · SubscriptionCapture（一句话录入）
                          ResearchInsight（实验对比、议程、报告）· SubscriptionExport（CSV、日历）
                          NetworkEpisodes · NetworkRange（网络历史的规则与区间，见 NETWORK.md）
Data                      DataDirectory · JSONFileStore · DocumentWriter · HistoryStore(SQLite) · SecretStore
Domain / Foundation       值类型模型 · Measured<T> · DataProvenance · Localization · Validation · Formatting
```

规则：
- 数据采集与 UI 完全解耦。视图只读 Store 状态；所有 I/O 在 Provider（actor 或 Sendable 类型）中完成，不在主线程阻塞。
- Domain 全部是 `Sendable` 值类型；可选数值使用 `Measured<T>`（`.value` / `.unavailable(reason)`），无法获取的数据从不编造。
- 依赖通过构造函数注入（时钟、Provider、HistoryStore、文件存储、事件回调），测试中可替换为 `ManualClock`、脚本化 Provider、内存数据库。

## 3. 组合根与工作区

`AppContainer`（应用生命周期内唯一）持有：
- `SettingsStore`（全局 `settings.json`）
- `LiveAccessGate`（当前模式）
- `LocalMonitorStore` + 本机历史库 `local-history.sqlite`（本机数据在两种模式下都是真实的）
- 当前 `Workspace`

`Workspace` 按模式整体创建：`Simulation/` 或 `Live/` 目录，各自的 `history.sqlite`、事件库、服务器/SSH/订阅/AI/科研数据；正式工作区另有 `network-history/`（每分钟网络摘要，保留 8 天）。
- 模拟工作区首次创建时写入 `SeedData`（虚构数据，主机均为 `.test` 保留域名或 RFC 5737/3849 文档地址）。
- 正式运行工作区初始为空。
- 科研数据分两个文件：`research.json`（实验，格式与旧版兼容）和 `research-projects.json`（项目）。实验按项目名关联；没有对应项目的旧实验在加载时自动得到同名项目。
- 新增字段都是可选值，旧文件无需迁移即可读取。列表文件无法解析时保留一份 `*.unreadable-*.json`，科研和订阅页显示其位置。
- `--isolated`（或包标识以 `.dev` 结尾）启动隔离实例：本机指标改用 `SimulatedLocalMetrics`，不创建钥匙串、系统通知和终端启动器，不使用默认数据目录，也不能切换到正式模式。
- 切换模式会停止旧工作区的全部采集、刷新落盘、再加载新工作区——模拟数据与真实配置不可能混在一起。

## 4. 采集与调度

| 采集 | Provider | 频率（可见 / 后台） |
|---|---|---|
| 本机 | `SystemMetricsSampler`（actor：host_processor_info、host_statistics64、sysctl、IOKit 电源与 IORegistry、NET_RT_IFLIST2 聚合计数） | 2 s / 10 s（低电量模式、严重热状态时再放慢） |
| 服务器 | `MockServerProvider` / `SSHServerProvider`（`/usr/bin/ssh`，参数向量，无 shell） | 每台服务器自定义（默认 30 s）/ ×3 |
| 网络 | `SystemNetworkSource`（NWPathMonitor、SystemConfiguration、CoreWLAN、接口计数，只读）/ `SimulatedNetworkSource`；质量检测 `QualityProbes`（无特权 ICMP 回显、TCP 握手，默认关闭） | 观测 5 s / 15 s；检测 10 s（按流量计费、低数据、低电量模式 30 s） |

- `RepeatingTask`：主线程上的单飞循环；重新启动会替换旧循环，迭代之间不会重叠，退出或停用时取消。
- `ActivityMonitor` 根据主窗口可见性、应用是否激活、菜单栏面板是否打开得出 `ActivityLevel`，`RefreshPolicy` 据此计算间隔。
- 失败处理：服务器连续 2 次失败判为离线，之后按 `ExponentialBackoff`（基数为轮询间隔，最大 10 分钟）重试；网络问题按 NETWORK.md 中的固定规则从每分钟摘要判定。
- 所有耗时操作有超时：`withTimeout`、`SystemCommandRunner`（超时或取消时终止子进程）、URLSession / NWConnection 超时。

## 5. 历史数据

`HistoryStore`（actor，SQLite WAL）：
- 采样先在内存中按**分钟**聚合（平均 / 最小 / 最大），按批次写入 `minute` 表，并同时滚动到 `hour` 表。
- 查询 ≤ 2 天读分钟表，更长读小时表；降采样保留峰值。
- 5 分钟、15 分钟的实时图表直接读内存环形缓冲区（`RingBuffer`，容量固定）。
- 清理：分钟数据 7 天、小时数据 180 天、事件 90 天且最多 5000 条（可在设置中调整），每 6 小时执行一次并截断 WAL。
- 退出时 `applicationShouldTerminate` 最多等待 2.5 秒完成落盘。

## 6. 网络状态语义

`NetworkStatusEvaluator` 是纯函数：
- 节点**在线**仅当它自己的可达性检测通过；没有检测时为**未知**。
- 服务健康只由“服务”角色的检测决定。
- 端到端状态来自路径覆盖该连线（相邻两跳）的端到端检测。
- **路径已验证**需要同时满足：检测被标记为“路径证据”、配置了基准值、最近一次结果成功且基准值一致、结果在新鲜度窗口内（≥ 2 分钟或 3 个检测周期）。多个节点各自在线、或者连线是你画的，都**不会**被视为已验证。
- 暂停是独立状态。

## 7. 事件与通知

- Store 通过回调投递 `EventDraft`；`EventStore` 用 `AlertPolicy` 处理类别开关、按 dedupKey 的冷却去重、免打扰时段与最低级别。
- 事件始终记录在应用内；系统通知（UserNotifications）是可选项，默认关闭，开启时才请求授权，且只在 .app 包中可用。
- 事件标题与内容以翻译键 + 参数（`LocalizedText`）存储，切换语言后历史事件也会以新语言显示。

## 8. 本地化

- `L("English source")` / `L("format %@", args)` / `LP(singular, plural, n)`；`NXLocalization` 是线程安全且 `Observable` 的单例，SwiftUI 视图在渲染时调用 `L` 会自动订阅语言变化，切换后无需重启、不会丢失页面状态。
- 中文表位于 `Sources/NexusCore/Foundation/Strings+zhHans.swift`；占位符支持 `%@` 和可重排的 `%1$@`。
- `NXFormat` 的数字、日期、货币、时长按应用语言格式化；图表坐标轴使用 `.nxDateTime`（Swift Charts 不读取 SwiftUI 的 locale 环境）。
- 切换语言时同时写入应用自身的 `AppleLanguages`，系统菜单（编辑、窗口等）在下次启动后跟随。

## 9. 扩展接口

| 想要… | 做法 |
|---|---|
| 新的本机指标 | 在 `LocalSnapshot` 增加 `Measured<T>` 字段，在 `SystemMetricsSampler` 中采集，在 `LocalSeries` 中加历史序列 |
| 新的服务器数据源（如 ROCm、DCGM） | 实现 `ServerMetricsProvider`；若需远程命令，扩展 `RemoteQuery` 的常量白名单并补充解析器与测试 |
| 新的模块 | 在 `AppModule` 和 `DashboardCard` 中登记，新增 Store（放入 `Workspace`）与 `Features/<Module>` 视图 |
| 官方 AI 用量接口 | 新建 Provider 产出 `AIUsageRecord(provenance: .official)`，经 `LiveAccessGate` 授权，只在用户配置后启用 |
| 新语言 | 新增 `AppLanguage` case 与对应翻译表，`check_l10n.py` 可复用 |
