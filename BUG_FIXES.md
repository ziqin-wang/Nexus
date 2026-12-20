# 1.2.0 缺陷与回归

P0 涉及数据或安全，P1 影响核心功能，P2 影响主要操作，P3 涉及布局与文案。表中的代码审查项记录潜在风险，不表示发生过真实泄露、丢失或外部访问。文件名位于 Sources/NexusCore 或 Sources/NexusApp。

| ID | 级别 | 模块 | 复现步骤 | 实际结果 | 期望 | 根因 | 修复文件与措施 | 回归 | 最终状态 |
|---|---|---|---|---|---|---|---|---|---|
| NX01 | P0 | 持久化 | 连续写入后马上 flush 并重新载入 | 曾读不到刚保存的内容 | 最后修改落盘 | 新建异步任务的入队时机晚于 flush | DataDirectory.swift 和各 Store 同步提交快照，串行合并写入 | MoneyTests.restart、事件持久化、退出再开 | 通过，磁盘故障仍有风险 |
| NX02 | P0 | 模拟重置 | 检查重置删除清单 | 包含手动订阅、用量和额度 | 保留个人记录 | 沿用旧版演示文件清单 | AppContainer.swift 收窄范围 | 清单复核，未对真实数据执行重置 | 已修，静态核验 |
| NX03 | P0 | 配置恢复 | 检查含无效项或重复 ID 的替换流程 | 可能静默漏项或在后续字典构建失败 | 验证失败不替换 | 先过滤再覆盖，未核验引用 | AppContainer.swift 校验全量、端点与唯一性，拒绝脱敏包 | 导入异常与回滚测试针对新向导，全量替换做代码复核 | 已修，非跨文件崩溃事务 |
| NX04 | P0 | 隐私与检测 | 检查默认导出和变更检测地址后的凭证选择 | 可能保留拓扑、别名、备注或复用原地址认证头 | 默认脱敏，认证仅交给对应目标 | 脱敏字段不足，旧键仅按 ID | ConfigExport.swift、SecretStore.swift、LiveProbeProvider.swift、NetworkEditors.swift 屏蔽详情，HTTPS 按 ID 和 URL 摘要隔离，禁重定向 | 脱敏、不同目标键、授权门测试 | 已修，未发送真实请求 |
| NX05 | P1 | 订阅价格 | 旧版粘贴 ₺499,99 或输入 1,299.50 | 提示请输入正确的价格，或错存 1.299 | 所选 TRY 接受本币符号，正确识别分组 | 全局替换逗号，Decimal 可只解析合法前缀 | MoneyInput.swift、SubscriptionsView.swift 全字符串校验，保留编辑原文 | 四地区测试、两组真实 UI | 通过，旧错值提示用户核对 |
| NX06 | P1 | 价格历史 | 新增后读取历史，同日改价 | 初始为零或月度仍取旧金额 | 同日使用最新价格 | 建模时填零，按日初匹配历史 | CollectionStores.swift、Subscription.swift、SubscriptionMath.swift 保存首价及历史币种，按日处理 | 重载、同日修正、真实 UI 再开 | 通过 |
| NX07 | P2 | 续费日 | 从 31 日或闰日跨月跨年 | 可能停留在短月日期 | 恢复原日期锚点 | 按上一次截断后的日期推算 | SubscriptionMath.swift 从原始锚点计算 | calendarAnchors | 通过 |
| NX08 | P1 | AI 用量 | 旧版打开已有本地日志的用量页 | 只有手动和 CSV | 离线自动增量、明示缺失和价格 | 缺少本地来源和价格库 | UsageProviders.swift、UsageIndex.swift、LocalUsageStore.swift、PriceRegistry.swift、OfflineUsageView.swift、Prices.json | 真实日志对照、合成重放、断网拦截测试 | 已交付，CLI 范围见验收表 |
| NX09 | P1 | 实时更新 | 长时间保持日志文件打开并追加 | 单靠目录通知有时延迟至关闭文件 | 活跃文件追加及时显示 | 文件事件会合并 | UsageWatcher.swift、LocalUsageStore.swift 增加有界元数据检查与定时补录 | 实际桌面端、临时双来源追加、重复刷新 | 通过，受写盘延迟限制 |
| NX10 | P1 | 计数 | 比较继承累计值、重复片段和分项冲突 | 可能把继承量或矛盾增量计费 | 有疑义不计价 | 累计与单次的口径不同 | UsageProviders.swift、PriceRegistry.swift 对照各字段，推理不重复相加 | inheritedTotalsAndOrigin、originBreakdownAndInconsistentUsage | 通过，缺唯一 ID 的重放仍可能偏差 |
| NX11 | P1 | 拓扑 | 用匹配基准的端到端结果计算正式路径 | 可能把目标响应视为逐跳证据 | 路径保持未验证 | 将基准当作路由证据 | NetworkStatusEvaluator.swift、ExpectationEvaluator.swift 分离模拟证据，隐藏正式响应值 | realBaselineDoesNotProvePath | 通过 |
| NX12 | P2 | 服务器 | 构造超大数字、大输出和并发轮询 | 有溢出、内存增长和重复连接风险 | 限制资源并忽略失效结果 | 未限制部分算术和同轮请求 | LinuxParsers.swift、ProcessRunner.swift、ServerStore.swift 检查上限、限制输出和三路并发 | 畸形数值、超时、退避，连接上限代码复核 | 已修，实机负载未测 |
| NX13 | P2 | 模块与告警 | 关闭本机模块或单项告警后检查任务 | 采集或事件仍可能触发 | 遵循开关 | 启停调度和事件判断未统一 | AppContainer.swift、LocalMonitorStore.swift、NetworkStore.swift 绑定开关与退避 | 调度、暂停、冷却测试和代码复核 | 已修，系统投递未测 |
| NX14 | P3 | 布局与翻译 | 窄窗选币种，展开来源统计 | 币种标签折行、代码重复，实时显示为正式运行 | 清晰区分币种和采集状态 | 行宽不足，复用工作区词条 | SubscriptionsView.swift、OfflineUsageView.swift、Strings+zhHans.swift 自适应布局和专用词条 | UI 复查、翻译检查 | 已修 |
| NX15 | P1 | AI 用量 | Codex 续接会话的新文件首条用量重放上一文件的最后状态，时间戳不同 | 同一请求按两条计入 Token 合计，真实日志 2 条、190,241 Token | 只计一次 | 去重键含时间戳，重放不共享键 | UsageProviders.swift 返回累计状态与起始状态，UsageIndex.swift 记录跨文件状态，事后判定与顺序无关，重放删除 | resumedReplayIsCountedOnce，两种文件顺序、增量与全量 | 通过，真实索引迁移后 1,934→1,932 |
| NX16 | P1 | AI 用量 | 分叉或子会话首条累计值高于本次请求 | 一律标为有疑义，排除计价，真实日志 9 条 | 起始状态可证时计为确定 | 未利用父会话已有状态 | 同上，起始状态等于已知状态时改为确定 | forkWithKnownBaselineIsCertain，父会话缺失时保持有疑义 | 通过，真实疑义 11→0，Codex 计价全覆盖 |
| NX17 | P1 | AI 用量 | 同一键先读到无上下文的大累计、后读到有上下文的小增量 | 保留较大的有疑义快照 | 保留确定快照 | 覆盖规则只比较总量 | UsageIndex.swift 增加 certain 列，确定优先、其次总量 | certainSnapshotWinsForSameKey，两种顺序 | 通过 |
| NX18 | P2 | AI 用量 | 检查有疑义事件的汇总口径 | 不计费却计入 Token 合计 | 口径一致并单独展示 | 汇总未区分 | UsageIndex.swift 分列 doubtful、doubtfulTokens，OfflineUsageView.swift 注明 | forkWithKnownBaselineIsCertain | 通过 |
| NX19 | P2 | AI 用量 | 审查 Codex 去重键 | 依赖结构体默认描述，增减字段会改键并重复计数 | 键稳定 | 用字符串插值生成 | UsageProviders.swift 以 legacyKey 固定 1.2.0 的拼写，已存键不变 | codexKeySpellingIsFrozen | 通过 |
| NX20 | P3 | AI 用量 | 出现新的 entrypoint 或 source | 归为问号且无法诊断 | 合理归类并可见原始标签 | 映射为固定列表 | UsageProviders.swift 增加前缀与 mcp 映射，保存脱敏原始标签，OfflineUsageView.swift 悬停显示 | launchLabels | 通过 |
| NX21 | P1 | AI 用量 | 2026-12-20 在 macOS 终端运行 codex（CLI 0.179.0）发 3 次请求 | 3 条均归为“桌面端 / 编辑器”，CLI 计数为 0 | 归为 CLI | 新版 Codex 终端会话写 source=vscode，originator=codex-tui；NEXUS 只按 source 判断 | UsageProviders.swift 先看 originator（codex-tui、codex_cli_rs 为 CLI，Codex Desktop 与 vscode 类为桌面端，exec 类为自动化），子代理优先，无 originator 时沿用 source，不认识的 originator 记脱敏标签。UsageIndex.swift 结构版本 2：重读一次 Codex 日志，同键记录只改 origin/rawOrigin，持久标记在完整扫描后清除 | originatorDecidesCodexLaunchSource、relabelsStoredCodexOriginsOnce（含增量更新打断后续上）；真实索引迁移 3 条改为 CLI 且仍为实时，其余字段零变化；真实终端复验 6 条全部为 CLI | 已修复（1.3.1） |
| NX22 | P2 | AI 用量 | 同上，新会话第一次请求 | 首条 8.64 秒后入库，后两条 0.63 与 1.27 秒 | 新会话首条也在约 2 秒内 | Codex 持续打开日志，目录通知不可靠；新文件要等每 60 秒的重新发现才进入 2 秒轮询 | UsageWatcher.swift 增加 track，LocalUsageStore.swift 把目录事件报告的 JSONL 立即加入轮询；重新发现间隔 60→15 秒，跟踪上限仍为 24 | reportedFilesJoinPolling、watcherHandsNewFilesToPolling；真实终端新会话首条 2.11 秒入库，其余 0.84–1.91 秒 | 已修复（1.3.1） |
