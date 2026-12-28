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
                          UsageDashboard · UsageSnapshot · ModelHue（用量的汇总、口径与模型配色，见第 10 节）
                          ModelIdentity · PriceRegistry · PriceFeed · PricePackage · PriceBook · ExchangeBook（见 PRICING_SOURCES.md）
                          NaturalDate · ResearchCapture · SubscriptionCapture（一句话录入）
                          ResearchInsight（实验对比、议程、报告）· SubscriptionExport（CSV、日历）
                          NetworkEpisodes · NetworkRange（网络历史的规则与区间，见 NETWORK.md）
Data                      DataDirectory · JSONFileStore · DocumentWriter · HistoryStore(SQLite) · SecretStore
                          UsageLogs · ZstdDecoder · UsageLedger(SQLite) · UsageIndex（AI 用量）
Domain / Foundation       值类型模型 · Measured<T> · DataProvenance · Localization · Validation · Formatting
```

规则：
- 数据采集与 UI 完全解耦。视图只读 Store 状态；所有 I/O 在 Provider（actor 或 Sendable 类型）中完成，不在主线程阻塞。
- Domain 全部是 `Sendable` 值类型；可选数值使用 `Measured<T>`（`.value` / `.unavailable(reason)`），无法获取的数据从不编造。
- 依赖通过构造函数注入（时钟、Provider、HistoryStore、文件存储、事件回调），测试中可替换为 `ManualClock`、脚本化 Provider、内存数据库。

## 3. 组合根与工作区

`AppContainer`（应用生命周期内唯一）持有：
- `SettingsStore`（全局 `settings.json`）
- `LocalUsageStore`（AI 用量，`Usage/`）与 `PriceUpdater`（公开价格，`Prices/`），互不持有对方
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
| 新的 AI 工具 | 在 `LocalSource` 增加一项，在 `LogFolder` 登记目录与文件名规则，写一个把日志行转成 `UsageReading` 的解析器；入库、去重、计价和界面无需改动 |
| 新语言 | 新增 `AppLanguage` case 与对应翻译表，`check_l10n.py` 可复用 |

## 10. AI 用量

```
日志文件 ─ UsageWatcher（FSEvents）与 RecentUsageFiles（轮询）发现变化
   │        LogFolder / LogFile：哪些文件算日志，能否安全打开
   ▼
解析器     ClaudeUsage · CodexUsage · GeminiUsage：一行日志 → UsageReading（计数 + 证据）
   ▼
UsageLedger  usage.sqlite：事实一行一条；计入、有疑义、重放是由事实推出的结论
   ▼
UsageIndex   按 15 分钟汇总 → UsageSnapshot ◀─ PriceBook ◀─ 价格文件
   ▼
LocalUsageStore（主线程）→ UsageDashboard → 概览、控制台卡片、菜单栏、订阅详情

PriceUpdater ─ PublicPriceDownload（唯一联网处）→ Prices/ 目录 → 通知重新计价
```

**从 1.5 保留**　增量读取、完整行解析、事务提交、按设备号与 inode 跟踪文件、实时与补录走同一条路径、只存计数、`UsageDashboard` 作为各页面唯一的汇总入口。它们在合成数据上表现正确，没有理由重写。

**在 1.6.0 改动**

| 部分 | 原因 |
|---|---|
| 去重由“比较计数后删除”改为“保存事实、推出结论” | 旧规则会删掉恰好同数的真实请求，也认不出换了时间戳的副本，而且删除后无法更正 |
| 数据库结构 3：列存储代替 JSON，15 分钟汇总增量更新 | 旧版一条记录变化就要重读全部历史 |
| 价格键由“工具 + 模型”改为“厂商 + 模型”，每个模型带历史 | 同一模型在不同工具里价格相同；历史用量需要当时的价格 |
| 采集、历史、计价、显示各自独立 | 旧版停止采集后既看不到历史，也不能重新计价 |
| 价格下载从用量存储中拆出 | 旧版由用量存储发起下载，时机会受使用情况影响 |

**没有做的事**

- *独立的沙盒进程*：评估后没有采用。应用本身没有启用系统沙盒（SSH 和终端功能需要），单独为采集建立受限进程意味着额外的打包、签名、进程间通信和故障处理，而解析器只读取本机文件、不执行内容，也没有第三方依赖。现在的做法是把联网能力限制在 `PriceDownload.swift` 一个文件，并用 `UsageIsolationTests` 静态检查：采集核心的源文件不得引用任何网络、进程或界面接口，价格组件不得引用用量数据，项目不得引入依赖。这是源码层面的约束，不是系统强制的权限。
- *预聚合与缓存*：8 万条请求、2000 个文件的合成数据上，启动 0.46 秒，新增一条约 1 毫秒，计算 100 次页面合计 16 毫秒，没有必要再加一层。
- *通用的“其他工具”适配器*：每种工具的字段含义都不同，通用猜测会得到错误的数字。
