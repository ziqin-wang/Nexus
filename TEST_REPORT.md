# NEXUS 测试报告

日期：2026-12-19 · 环境：Apple Swift 6.3.3，macOS SDK 26.5（Command Line Tools），arm64 · 命令：`Scripts/test.sh`

## 自动化测试结果

```
✔ Test run with 93 tests in 17 suites passed after 0.741 seconds.
```

| 套件 | 覆盖内容 |
|---|---|
| Linux & nvidia-smi parsing | /proc/stat 差分、meminfo、df、loadavg、uptime、CPU 型号、nvidia-smi 的 `[N/A]`/`[Not Supported]`、进程映射、分段输出，异常输入不产生伪造数值 |
| Input validation & command-injection protection | 合法/非法主机（含 `-oProxyCommand`、`;`、`$()`、反引号、换行、引号）、用户名、端口、路径、URL、shell 转义 |
| SSH command construction | 参数向量、显示命令转义、ssh:// 与 .command 启动请求、注入在启动前被拒绝、监控调用参数锁定（`-F none`、BatchMode、known_hosts、禁用转发）、远程脚本只读白名单 |
| Live access is off by default | 默认设置安全、未确认的 live 被降级、Gate 在模拟模式拒绝全部能力、SSH Provider 不启动进程、Live 检测拒绝 I/O、终端连接仅模拟、模拟容器运行全部检测与轮询后零次真实访问、正式运行需确认且工作区为空 |
| Fictional data only | 种子数据只使用 `.test`、192.0.2/24、198.51.100/24、2001:db8::/32 和示例路径 |
| Export redaction & import sanitising | 脱敏导出不含主机/用户/路径/基准值；导入项全部关闭 |
| Network status semantics | 无检测→未知；失败阈值；在线节点不代表路径已验证；无证据端到端成功仍未验证；新鲜且一致的证据才验证；过期/不一致不验证；相邻跳覆盖规则；暂停独立 |
| Expectation evaluation | 状态码、延迟、响应内容、JSON 比较、默认 HTTP 成功范围、超时/权限映射、基准值一致/不一致/缺失、DNS 基准、ICMP 校验和与回包识别 |
| Mock network scenarios (integration) | 全部正常、单节点离线、多节点离线、节点在线但端到端失败、延迟骤增、基准值不一致（事件去重为 1 条）、检测超时、路径无法验证、暂停与恢复、拓扑编辑、环形拓扑布局 |
| Server monitoring | 离线阈值与恢复事件（离线只通知一次）、指数退避增长与上限、GPU 空闲与显存告警、未启用的服务器从不轮询、模拟 Gamma 的确定性断线窗口、不安全配置被拒绝 |
| Alerting, deduplication and quiet hours | 冷却、类别关闭、系统通知开关与最低级别、跨午夜免打扰、EventStore 去重/已读/持久化往返 |
| Persistence & history | JSON 0600/0700 与原子写、写入合并、分钟聚合保留峰值、小时汇总、主库与 WAL/SHM 均为 0600、保留期清理、设置容错解码、密钥存储、环形缓冲与降采样 |
| Subscriptions & AI usage math | 月/年折算、续费滚动、多币种不混加、手动汇率折算、价格历史、续费日历、剩余额度仅限官方来源、CSV 导入跳过非法行且拒绝“模拟”来源 |
| Bilingual localization | 格式化（顺序/位置占位符、%）、双向切换、存储文本在当前语言重新渲染、领域标题与错误本地化、中文表无空值且占位符一致、语言设置持久化、时长参数随语言重新格式化 |
| Concurrency | 超时并取消慢任务、子进程超时被终止、RepeatingTask 单飞与停止、刷新策略随可见性/低电量/热状态调整 |
| Local metrics | CPU 计数差分与回绕、真实采样器（首帧等待、CPU/内存/磁盘合理、SoC 温度为不可用）、持续高负载才告警、电量告警 |
| Research tasks | 状态迁移时间戳、模拟模式按预计时长完成并通知、正式运行模式从不自动改状态、日志尾部只读取指定文件 |

翻译覆盖：`python3 Scripts/check_l10n.py` → 源码中 1024 个键全部有中文翻译，占位符数量一致，无重复键。

## 未覆盖的部分（按安全约束有意不做）

- 正式运行 Provider（SSH、TCP、HTTP、DNS、ICMP）没有针对真实网络或真实主机执行：开发约束禁止真实网络探测与远程连接。其纯逻辑部分（参数构造、校验、解析、报文与校验和、Gate 拒绝）已被测试覆盖。
- UserNotifications 推送与“在终端中连接”的真实启动未自动化测试（需要用户授权 / 会打开终端）。

## 视觉审查（仅针对 NEXUS 窗口）

**第 1 轮（浅色、英文 → 中文实时切换）**
- 中文切换即时生效，侧边栏、工具栏、表格、状态与 VoiceOver 标签全部切换。
- 问题：8 个 GPU 的图例被挤成竖排 → 新增 `FlowLayout` 自动换行；图表时间轴仍为英文 → 新增 `.nxDateTime`；内嵌设置页的 TabView 漂浮在标题栏 → 改为与其他模块一致的工具栏分段控件；若干闭包内字符串未翻译 → 补全；仪表盘跳转按钮的无障碍标签为符号名 → 补标签。

**第 2 轮（中文、深色）**
- 系统菜单在重启后变为中文（文件/编辑/显示/窗口/帮助）。
- 问题：服务器详情页头部控件挤压，主机名折成三行、“编辑…”按钮被压到约 10 pt → 控件移到独立一行；网络图例被 Divider 撑宽 → `fixedSize`；看板第 5 列溢出 → 列宽随窗口计算；深色侧边栏品牌标志不明显 → 加细描边；本机监控剩余英文 → 补全。
- 中文时长“2分”改为“2分钟”；事件中的时长改为语言无关参数，切换语言后同步变化。

**第 3 轮（英文、深色，验证修复）**
- 服务器头部、看板 5 列、本机监控副标题（“Sampling every 4 s”——窗口可见但未激活时自动放慢）均正常；模拟的 Server Gamma 断线期间仪表盘正确显示“Retrying / 1 failed attempt, retrying with backoff”。
- 问题：时间轴最后一个刻度标签被截断 → 改为整分钟/小时刻度，最后一个标签右对齐。

## 性能测量（release 构建，模拟模式，3 台模拟服务器 + 9 项检测）

| 状态 | CPU 时间 | 平均占用（单核） | 常驻内存 |
|---|---|---|---|
| 窗口可见（未激活） | 0.45 s / 30 s | ≈ 1.5 % | 173 MB |
| 应用隐藏（后台节奏） | 0.35 s / 60 s | ≈ 0.6 % | 174 MB（无增长） |

本次开发会话后数据目录总计 368 KB；可执行文件 11.3 MB。
