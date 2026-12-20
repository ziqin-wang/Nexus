# 离线 AI 用量

在 AI 用量页面授权读取以下两个目录。已为本次授权的默认数据目录开启采集。新数据目录仍需主动启用。

- Claude Code 的 `~/.claude/projects/**/*.jsonl`
- Codex 的 `~/.codex/sessions/**/*.jsonl`

只读本机 JSONL，不读取账号认证文件。程序逐行在内存中筛选字段，丢弃聊天内容。仅保存来源、时间、模型、计数、覆盖标记、去重摘要与游标。手动和 CSV 记录另表展示，不与自动统计相加。数据不包括其他设备、网页、归档目录或工具未写入的请求，不能推断配额。

## 采集与去重

首次启动后台索引。活动时约每五分钟检查，后台约十五分钟，另有一分钟调度粒度。刷新或 ⌘R 立即检查，页面切换不会启动新采集任务。按文件设备号、inode、偏移和末段指纹恢复。跳过符号链接、隐藏文件和多硬链接。文件截短或替换后重新解析。末行等换行完成后再读，超大行约 16 MiB 上限，异常记录跳过并计数。已入库历史保留至重建或删除，每次刷新按本机日历汇总索引。

Claude 使用 assistant.message.usage，按 message.id 去重，缺失时用 requestId，重复流式片段保留总量较大的快照。Codex 使用 turn_context.model 与 event_msg/token_count.info。累计值仅取差，首条优先使用 last_token_usage。相同累计不再累加，按时间与计数摘要跨文件去重。同一键有多个快照时，确定的快照优先，其次取总量较大者。

1.2.1 起，若某文件首条用量的累计值高于本次请求（续接、分叉或子会话），程序会到其他文件已出现的累计状态中比对，与文件顺序无关。累计值与已知状态完全相同，说明这是换了时间戳的重放，不计入。起始状态（累计减本次）与已知状态相同，说明这是一次真实的新请求，记为确定。两者都不符合时保持“有疑义”。有疑义事件列入请求数，但不计入 Token 合计和费用，模型排名中单独注明条数和 Token。父会话日志从未被索引、不同文件计数重置、无标识的独立同时请求和未记录的事件仍可能造成偏差。未知模型不猜价。

## 管理

默认目录为 `~/Library/Application Support/NEXUS/Usage/`。usage.sqlite 是派生索引，enabled.json 是采集授权，prices.json 是可选手动价格表。停止自动采集后不再扫描。重建在事务内重新读取当前可见文件，历史日志若已移走，对应统计会消失。取消或读源失败时回滚重建。删除索引同时关闭采集，保留原始日志、订阅、手动记录和价格表。价格说明见 [PRICING_SOURCES.md](PRICING_SOURCES.md)。

## 实时更新与可验证范围

1.2 使用 macOS FSEvents 只监听两个已授权目录，0.3 秒事件延迟后合并约 0.45 秒的变化。不订阅系统网络，不开放端口。收到变更只处理对应 JSONL 的新增完整行，SQLite 同一主键覆盖同一响应的更新快照。若文件系统等写入者关文件才通知，每 2 秒检查近期文件元数据，后台每 5 秒一次。每个工具最多跟踪最近一天的 12 个文件，每分钟重新发现活跃文件。丢失事件、重启和低频校准走相同游标和去重键。未刷盘的请求没有事件可读。

实时指由文件变化触发并且记录时间距处理时刻不超过 120 秒的事件。首次建库、历史和迟到记录归为补录。重建会重置实时归类。每种来源显示 CLI 数、实时与补录数、解析错误数和完整率。悬停来源可看实时 CLI 数。展开“按启动来源查看覆盖率”，按工具和启动来源查看实时、补录、高可信占比和有限可信条数。最近调用默认折叠，显示全部来源最新 12 条，悬停查看输入输出。完整率分母是已索引的去重事件，分子要求模型、输入、输出、总量齐全且相加一致，推理不超过输出，累计与单次分项不存在已知冲突。高可信是对这些字段的判断，不能衡量未写入的请求，也不保证可计价。一次 Codex 累计增量有可能覆盖多次请求。

Claude Code 按 entrypoint 和 isSidechain 判别终端、桌面和子代理，claude- 开头的入口归为桌面或编辑器，sdk- 开头归为 SDK。Codex 从 session_meta.source 区分 cli、编辑器或桌面、exec 与 mcp（SDK / Exec）和子代理。无法归类时显示问号，悬停可看原始启动标签及条数，标签只保留短标识字符。仅有 CLI 标签不能证明人工操作。新终端会话可在正常使用后检查 CLI 实时计数，再手动刷新检查计数不重复。不会主动启动任何客户端。

### 官方接口调查

- [Claude Code Monitoring](https://code.claude.com/docs/en/monitoring-usage) 支持 OpenTelemetry 的 claude_code.api_request，其中有模型、请求 ID 和分项计数。要使用需显式设置 CLAUDE_CODE_ENABLE_TELEMETRY、日志导出方式及接收端，可能还会产生其他属性。本版没有启用或接收 OTLP。
- [Claude Code Status line](https://code.claude.com/docs/en/statusline) 可向配置的命令发送上下文快照，压缩后数据会变化，不能代替逐请求账本。没有新增 statusLine、hook 或包装命令。
- [Codex App Server](https://developers.openai.com/codex/app-server/) 提供活动线程用量更新。[codex exec --json](https://developers.openai.com/codex/noninteractive/) 可输出 turn.completed.usage。两者都不能证明捕获其他独立运行的交互终端。
- [Codex Advanced Configuration](https://developers.openai.com/codex/config-advanced/) 支持配置 otel 导出。NEXUS 不启用或修改该配置。不依赖终端启动方式，不读取认证文件，也不尝试连接其他 App Server。

上述文档仅用于开发调查。本地 JSONL 字段取自已授权目录中出现的格式，不承诺未来版本兼容。若工具停止保存日志、变更路径或格式，覆盖率会下降。
