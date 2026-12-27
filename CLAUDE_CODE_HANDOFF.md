# NEXUS 1.2.0 · 给 Claude Code 的工程交接

Codex 交接于 2026-12-19　｜　macOS 14+ · Apple Silicon · Swift 6 · SwiftUI · Swift Charts · SQLite

**建议先做一件事：验证真实交互式 CLI 新增调用能否被及时、准确地采集。** 已确认 Claude Code 的真实终端历史和 Codex 桌面端的实时写入。两种工具的新增交互终端调用仍缺现场证据。先验证已有实现，再判断是否需要新增事件源。

## 1. 接手前先保护工作区

- 项目根目录为 `/Users/wangziqin/Nexus`，应用在 `build.noindex/NEXUS.app`。Git 基线为 `f028a25`。1.2.0 是工作区版本，尚未提交。写入本交接文档前有 38 个已跟踪文件修改、18 个未跟踪文件。新增采集器、价格表和测试都在未跟踪文件中，单看 `git diff` 会漏掉它们。不要执行清理或重置，也不要用旧压缩包覆盖工作区。
- 交接时逐文件核对过 1.2.0 源码包，包内 118 个文件与工作区完全一致。交接文档随后新增，单独提供。早期的 PROGRESS.md 和 ARCHITECTURE.md 仅作历史参考。
- 应用默认使用 `~/Library/Application Support/NEXUS/`。其中 `Usage/` 存放自动统计，`Live/` 存放正式配置，`Simulation/` 存放模拟工作区。自动用量与本机指标跨模式共享。旧实例的 `.devdata` 另行保留，未迁移。不要让两个实例同时写入同一数据根目录。

在项目根目录复现基线。测试使用独立临时目录。发布脚本会替换构建产物，需要重建时再执行。

```bash
cd /Users/wangziqin/Nexus
git status --short
git diff --stat
git ls-files --others --exclude-standard
Scripts/test.sh
python3 Scripts/check_l10n.py
Scripts/build_app.sh
codesign --verify --deep --strict build.noindex/NEXUS.app
```

隔离 UI 测试可使用 `open -n build.noindex/NEXUS.app --args --data-dir "$(mktemp -d)"`。新数据目录没有个人配置或采集授权。验证真实用量时优先观察现有已授权实例。

## 2. 本轮更新与代码入口

以下核心路径相对 `Sources/NexusCore/`，界面路径相对 `Sources/NexusApp/Features/`。

| 模块 | 本轮变更 | 优先阅读 |
|---|---|---|
| 订阅 | 复现并修复 ₺499,99 被拒、1,299.50 错存为 1.299。编辑中保留原文，提交时完整校验并转 Decimal。支持十种币种，修正首价、同日改价、月底和闰年续费 | `Logic/MoneyInput.swift`、`Logic/SubscriptionMath.swift`、`Stores/CollectionStores.swift`、`Subscriptions/SubscriptionsView.swift` |
| AI 采集 | 从手工与 CSV 扩展到只读 JSONL 监听、增量补录、去重、按来源统计和最近调用。手工记录与自动统计分开 | `Providers/UsageProviders.swift`、`Services/UsageWatcher.swift`、`Stores/LocalUsageStore.swift`、`Data/UsageIndex.swift`、`AIUsage/OfflineUsageView.swift` |
| API 等价成本 | 内置 10 个精确模型 ID 的标准价快照，处理缓存与长上下文。支持手动导入。缺字段、增量冲突和未知价格排除计价，显示部分覆盖 | `Logic/PriceRegistry.swift`、`Prices.json`、`Package.swift`、`Scripts/build_app.sh` |
| 服务器与拓扑 | 新增白名单导入、预览、冲突跳过或整批拒绝、取消与写入失败回滚。已在本机转换并导入正式工作区，监控和检测均默认暂停 | `Logic/Infrastructure.swift`、`Settings/InfrastructureSheet.swift`、`Stores/AppContainer.swift` |
| SSH 与网络 | 支持已有 SSH 别名，限制并发和输出，完善 Linux 异常解析及退避。认证头绑定检测 ID 与 HTTPS 地址，禁止重定向。基准相符仍不能证明逐跳路径 | `Providers/ServerProviders.swift`、`Providers/ProcessRunner.swift`、`Providers/LiveProbeProvider.swift`、`Logic/NetworkStatusEvaluator.swift` |
| 持久化与隐私 | 修正异步入队晚于退出刷盘的竞态。模拟重置保留手工订阅和用量。加强脱敏导出、恢复前校验、模块启停和告警开关 | `Data/DataDirectory.swift`、`Logic/ConfigExport.swift`、`Stores/AppContainer.swift`、`Stores/NetworkStore.swift` |

旧版错存的金额没有自动改写。计划支出由周期推算。价格表版本为 `2026.12.19-standard`，全期按当前快照重估，不能用于核对历史账单或推断账号额度。

## 3. 采集机制与验收证据

**事件流**　`AppContainer` 启停采集 → `LocalUsageStore` 合并变化 → `UsageIndex.scan/update` 按文件游标处理完整行 → 两个 Provider 筛选元数据 → SQLite 去重 → `UsageSnapshot` 汇总并展示。

- FSEvents 监听授权目录。长时间打开的文件可能延迟通知，因此再检查活跃文件元数据，前台约 2 秒一次，后台约 5 秒一次。约每 5 或 15 分钟增量校准。实时分类要求由变化触发，且日志时间距处理时刻不超过 120 秒。这个阈值不能用来衡量实际延迟。
- Claude 使用 `assistant.message.usage`，首选 `message.id`，回退到 `requestId`。相同响应保留总量更大的快照。Codex 从 `turn_context` 取模型，对 `token_count` 累计量求差，首条优先取单次量。推理已在输出内。跨文件按时间和计数摘要去重。
- “高可信比例”的分母仅为已索引的去重事件。未写盘、其他设备、网页和无法解析的请求无法由此估计。Codex 一个累计增量可能包含多次调用。
- 重建会按当前可读日志重算并重置实时分类。已移走的日志可能使历史减少。测试重建与删除一律使用合成样本和临时目录。

| 1.2.0 验收时的观察 | 结论 |
|---|---|
| 3 份真实 Claude Code 终端历史，52 个响应 | 逐条核对模型、输入、输出、缓存读取及写入，52/52 一致。未见新增实时 CLI 样本 |
| Codex 桌面端 46 条实时事件 | 手动刷新时补录数稳定，重启后补录继续。没有找到真实 Codex CLI 样本 |
| Claude Code 779/779、Codex 1,914/1,925 高可信 | 11 条 Codex 记录存在增量疑义，已排除计价。以上属于当时快照 |
| 旧版 102 项 → 1.2.0 的 120 项、22 套 | 工作区和解压后的干净构建均通过。发布版为本地 ad-hoc 签名，未公证 |

新增回归重点在 `Tests/NexusCoreTests/UsageTests.swift`、`MoneyTests.swift`、`InfrastructureTests.swift`。其中 `interactiveStreamsAndCatchup` 使用合成记录，不能充当真实 CLI 验收证据。

## 4. 下一轮建议和完成标准

### P1 · 先验证真实终端，再改采集器

1. 在已授权实例中展开 **AI 用量 → 按启动来源查看覆盖率** 和 **最近调用**。分工具记下 CLI 实时、补录、受限条数和时间。保持监听，不重建。
2. 等待用户正常使用现有交互终端。在用户确认的时间段对照来源标记。Claude 核对 `entrypoint=cli` 且非子代理，Codex 核对 `session_meta.source=cli`。单凭来源标签不能确认人工操作。不能把桌面端、SDK 或 exec 结果计作终端验收。
3. 对照已写入的完整事件，核验模型和各项计数，记录日志落盘到 UI 更新的延迟。一个用户回合可能触发多个请求。若只有累计差值，记录可证的增量，避免推断请求次数。
4. 在无新增事件的区间连续刷新两次，正常退出重开。核对去重总量和已知费用不变。分别记录两个客户端的样本数、实时数、补录数、差异和延迟。没有样本就保留“待验证”。
5. 若漏记，按“是否写盘 → 来源识别 → 监听与游标 → 去重键 → 汇总展示”的顺序排查。先用最小合成夹具复现。官方遥测选项及适用范围已记录在 [AI 采集指南](AI_USAGE_GUIDE.md)。

### P1 · 补强计数和保存可靠性

- **计数边界**　为同时间同计数的独立会话、父子重放改写时间、累计重置、同总量但更完整的快照补测试。验收时比较实时追加、重启补录与干净重建的事件和计价结果，单独检查实时标签的预期变化。
- **写入失败**　`DocumentWriter.flush()` 当前写失败只记录通用日志。建议保留未落盘快照、显示可重试状态，防止旧重试覆盖新编辑。为配置导入增加中断恢复方案，目前四个文件的回滚依赖进程仍在运行。用临时目录注入失败验证。

### P2 · 长期运行与其余验收

- 用合成大日志测冷启动、连续追加、后台、休眠唤醒与跨日切换，记录 CPU、RSS、索引增长和每轮读取量。当前用量库没有自动过期策略，先评估压缩或聚合对去重和重建的影响。
- 在隔离实例补测菜单栏唤回、自定义项目、通知关闭与冷却。系统通知实际送达、真实 SSH/GPU 和网络可达性仍未实测，分别列项，获得所需授权后再做。

## 5. 必须保留的边界

只读用量范围限 `~/.claude/projects/` 和 `~/.codex/sessions/` 的 JSONL。只在内存筛选元数据。不得输出正文、原始日志、凭证或私人拓扑，不把运行数据带入仓库、测试、对话或报告。采集和计价保持离线，不主动调用模型制造样本，不抓包、不装证书、不改代理或网络。若未来要启用 hook、状态栏命令或 OpenTelemetry，先说明具体配置、影响的会话、数据字段、接收位置及撤销方式，等用户明确同意。

真实环境已经导入，无需重复导入。不得执行参考项目脚本、读取 SSH 私钥或自动启用连接。真实检测前须列出目标类别、用途、方式和频率并获得授权。默认脱敏导出不可用于恢复。不要用 sudo、安装守护进程或自动设置登录项。

更多细节见 [模块验收表](QA_REPORT.md)、[缺陷与回归](BUG_FIXES.md)、[测试记录](TEST_REPORT.md)、[价格来源](PRICING_SOURCES.md)、[配置指南](CONFIGURATION_GUIDE.md) 和 [安全说明](SECURITY.md)。
