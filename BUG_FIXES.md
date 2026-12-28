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
| NX23 | P1 | AI 用量 | Codex 分叉会话把父会话的历史复制到新文件，时间戳是分叉时刻 | 复制的 3 条再次计入：7 条、9,190 Token | 4 条、5,440 Token | 去重键含时间戳，副本得到新键 | UsageLedger.swift 每条记录保存事实（计数、累计状态、会话关系），“计入、有疑义、重放”由事实推出；CodexUsage.swift 标出复制来的历史 | copiedHistoryOfAForkIsNotCountedAgain、originalsKnownFromAnOlderVersionAreRecognized | 通过（1.6.0，合成数据） |
| NX24 | P1 | AI 用量 | 两个子代理各发一次请求，计数恰好相同 | 其中一条被永久删除：2 条、2,170 Token | 3 条、3,290 Token | 只凭累计值相同就判为重放 | UsageLedger.swift 需要会话关系或历史序列作证，证据不足时保留并标为有疑义，不再删除 | equalUsageOfTwoAgentsIsTwoRequests、whatHappenedIsWhatIsCounted（随机历史，多种读取顺序） | 通过（1.6.0，合成数据） |
| NX25 | P1 | AI 用量 | Codex 压缩上下文 | 压缩请求没有计入：2 条、1,610 Token | 3 条、3,060 Token | 这类请求只写在 token_usage_record 中，旧版不读 | CodexUsage.swift 读取该记录，并与同一响应的 token_count 配对 | compactionIsCounted | 通过（1.6.0，合成数据） |
| NX26 | P2 | AI 用量 | Codex 上下文占满 | 标记被当成有疑义的请求 | 不是请求 | 没有识别只有总量的标记 | CodexUsage.swift 单独处理，累计值从此处重新开始 | aFullContextWindowIsNotARequest、aLimitAloneIsNoRequest | 通过（1.6.0，合成数据） |
| NX27 | P2 | AI 用量 | 累计值重新开始，或中间缺少一段 | 整条请求变为有疑义，不计价 | 只有说不清的那部分有疑义 | 差值与本次用量不等时整条存疑 | CodexUsage.swift 以本次用量为准，多出的部分单列一条 | aCounterThatStartsAgainLosesNothing、aGapLeavesOnlyTheRestInDoubt | 通过（1.6.0，合成数据） |
| NX28 | P1 | AI 用量 | Codex 日志带缓存写入量，或完全没有这个字段 | 整条不计价 | $3.52（样本）；没有字段且写入单独收费时标为估算 | 没有 Codex 缓存写入的规则 | PriceBook.swift、CodexUsage.swift | codexCacheWritesArePriced、missingCacheWritesAreOnlyAnEstimateWhereTheyCostExtra | 通过（1.6.0，合成数据） |
| NX29 | P1 | AI 用量 | Codex 会话 7 天未动后被压缩为 .jsonl.zst，或移入归档目录 | 从未读取的会话漏记 | 照常计入，且不重复 | 只识别 .jsonl，只看 sessions 目录 | ZstdDecoder.swift 自带解码器，UsageLogs.swift 增加归档目录 | compressedLogsAreReadAndNotCountedTwice、aDamagedCompressedLogIsReportedAndHarmless；123 个参考文件逐字节一致 | 通过（1.6.0，合成数据） |
| NX30 | P1 | AI 用量 | Claude 流式响应，开头几行的输入是初步估计 | 取总量最大的一行：5,001 Token | 最终一行：4,300 Token | 以总量最大作为完整的依据 | UsageLedger.swift 先比输出，再比总量 | theFinalLineOfAResponseCounts | 通过（1.6.0，合成数据） |
| NX31 | P1 | AI 用量 | Claude 日志缺少缓存字段（多见于兼容接口） | 没有总量，也不计价 | 110 Token，正常计价 | 缺字段一律视为未知 | ClaudeUsage.swift 按 Claude 的语义，缺少即没有缓存 | missingCacheFieldsMeanNoCache | 通过（1.6.0，合成数据） |
| NX32 | P1 | AI 用量 | Claude 响应内部调用另一个模型（advisor） | 只计入主模型 530 Token | 另计 2,300 Token | 没有读取 usage.iterations | ClaudeUsage.swift 按模型拆分 | modelsCalledWithinAResponseAreCounted | 通过（1.6.0，合成数据） |
| NX33 | P2 | AI 用量 | 第三方网关给出重复的弱响应 ID | 两次请求合并成一条 | 2 条、1,050 Token | 只按响应 ID 合并 | ClaudeUsage.swift 标出过短的 ID，合并前还须请求 ID 相同，没有请求 ID 时须在同一会话 | weakResponseIdsDoNotMergeRequests | 通过（1.6.0，合成数据） |
| NX34 | P1 | AI 用量 | 使用 Fast 等档位、美国区域或网页搜索 | 按标准价计算 | 按各自规则计算 | 未读取服务档位，价格表没有对应结构 | ClaudeUsage.swift、CodexUsage.swift、PriceRegistry.swift、PriceBook.swift | claudeServiceLevelsAreRead、serviceLevelsChangeThePrice、longPromptsFollowEachModelsOwnRule | 通过（1.6.0，合成数据） |
| NX35 | P1 | AI 用量 | 用了没有价格的新模型 | 估算并入费用合计 | 确定费用与估算分开 | 汇总只有一个费用字段 | UsageDashboard.swift 分列，各页面标明 | UsageDashboardTests 的估算用例、resoldModelsAreEstimatesAndUnknownOnesStayUnpriced | 通过（1.6.0，合成数据） |
| NX36 | P1 | AI 用量 | 厂商调价后查看以前的用量 | 全部按新价重算 | 按当时价格，可切换 | 每个模型只存一个价格 | PriceRegistry.swift、PriceBook.swift 带历史价格 | aNewPriceAppliesFromTheDayItWasSeen、announcedPricesComeIntoForceByThemselves | 通过（1.6.0，合成数据） |
| NX37 | P1 | AI 用量 | 停止采集，或停止后重新启动应用 | 历史不显示，价格变化不生效 | 历史和计价照常 | 读取、计价和显示都依赖采集开关 | LocalUsageStore.swift、AppContainer.swift 各自独立 | theHistoryAndItsPricesNeedNoPermission | 通过（1.6.0，合成数据） |
| NX38 | P1 | AI 用量 | 某个工具的目录不存在时重建索引；日志清理后重建 | 重建报错；日志已不在的历史被删除 | 其余工具照常重建，历史保留 | 任一目录失败即中止；重建先清空 | UsageIndex.swift、UsageLedger.swift | rebuildingKeepsWhatOnlyTheIndexKnows、onlyVanishedLogsAreForgotten | 通过（1.6.0，合成数据） |
| NX39 | P2 | AI 用量 | 时段内有一条记录缺少计数 | 整个时段的 Token 显示“—” | 显示已知合计并标“≥” | 任一缺失即视为整体未知 | UsageDashboard.swift | anIncompleteRecordHidesNothing | 通过（1.6.0，合成数据） |
| NX40 | P2 | AI 用量 | 开启自动获取价格后使用新模型 | 立即下载，下载时机透露了使用情况 | 只按时钟下载 | 为尽快得到价格而设计 | PriceUpdater.swift 与用量分离 | updatesKeepTheirRhythmWhateverIsUsed、theUpdaterCannotReachUsageData | 通过（1.6.0，合成数据） |
| NX41 | P3 | AI 用量 | 窗口缩到 900×652 | 覆盖率表格被截断，模型与调用明细的费用列要横向滚动才能看到 | 完整显示 | 列宽合计超过最小窗口 | UsageQuality.swift、UsageOverview.swift、UsageCalls.swift | 隔离副本逐页查看 | 已修（1.6.0） |
| NX42 | P3 | AI 用量 | 一段时间内用过六个以上的模型 | “按模型”圆环有一段灰色，没有说明是什么 | 写明其余几个模型及其金额 | 1.5.0 改版时漏掉了这一行 | UsageOverview.swift 圆环与列表使用同一份数据 | 隔离副本逐页查看 | 已修（1.6.0） |
| NX43 | P1 | AI 用量 | 窗口约 1470×846，通过辅助功能（VoiceOver、自动化工具）按下工具栏里的“概览” | 每次都退出，系统报告窗口的 Update Constraints 次数超过视图数 | 正常切换 | 1.6.0 开发中新写的图表标题行在每次测量时都重建分段控件，新控件又要求再布局一次，没有终点。模拟的鼠标点击不触发。1.5.2 没有这段代码，同样操作正常 | UsageComponents.swift 新增 FoldingRow，每个部件只建一次；UsageOverview.swift 的标题行和筛选行改用它 | noSystemControlIsBuiltAnewWhileMeasuring，换回旧写法时按预期失败；隔离副本用同样方式反复切换；新旧画面 16 张逐像素相同 | 已修（1.6.0 发布前） |
| NX44 | P3 | 科研任务 | 全部实验切换到“时间轴”布局 | 实验名称压在图上，日期竖线从文字中间穿过 | 名称独占左侧一列 | 名称标签较宽，图表库默认把它放进绘图区 | ExperimentViews.swift 指定标签排在绘图区外 | 隔离副本离屏绘制，中英文各看一次 | 已修（1.7.0） |
| NX45 | P3 | AI 用量 | 点开 7 天额度的历史图 | 横轴最右侧的日期被裁成一个小点，其余日期偏在对应时刻右侧，指着图也看不到数值 | 日期立在对应时刻正下方，今天始终有名字，指到哪里就给出那一刻的数值 | 日期使用默认对齐方式，靠边时放不下 | Charts.swift 的 labelAnchor 与 chartPointer，UsageLimits.swift 改用它们 | 隔离副本离屏绘制，深浅两色、四个指针位置 | 已修（1.7.0） |
| NX46 | P2 | AI 用量、本机监控、控制台、服务器、菜单栏 | 只用一个工具，或任意模块打开 1.7.0 | 各模型、各指标都是同一种蓝色，只能靠文字区分，视觉效果不如 1.6.0 | 每个模型、每种指标、每个模块有自己固定的颜色 | 1.7.0 定了“单独一个就用中性色”和“数量只用一种颜色”两条规则，验收又只用三个工具的模拟数据，没有看到单一工具时的样子 | ModelHue.swift 按首次使用分配颜色；Theme.swift 新增模型、指标和模块色；各页面改用它们 | ModelHueTests；单模型、多模型、仅 Codex 三份模拟数据，深浅两色、中英文、三种宽度离屏绘制 | 已修（1.7.1） |
| NX47 | P3 | 测试 | 在零点后的第一分钟运行 indexKeepsOriginHoursAndCallCost | 失败 | 任何时刻都通过 | 测试把“60 秒前”的调用当成今天，零点后它属于昨天 | UsageDashboardTests.swift 以调用时刻为当前时间 | 零点后重跑 | 通过（1.7.1） |
