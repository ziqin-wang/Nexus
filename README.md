# NEXUS

**原生 macOS 个人数字基础设施控制中心** · Native macOS control center for your personal infrastructure

NEXUS 把本机硬件、远程 GPU 服务器、网络状态与质量、SSH 连接、科研任务、软件订阅与 AI 工具用量集中在一个原生 SwiftUI 应用里。首次进入**模拟模式**，服务器和网络使用虚构结果。本机传感器和授权后的自动用量来自这台 Mac。正式模式的网络页读取本机系统报告的网络状态；远程监控与网络质量检测需要单独启用。

- 原生 Swift 6 / SwiftUI / Swift Charts，Apple silicon（arm64），无 Electron、无 WebView、无第三方依赖
- 中英文界面，运行时随时切换（设置 › 通用、⌘K 命令面板）
- 主窗口 + 菜单栏常驻面板，后台自动降低采样频率
- 无遥测、无云服务、无自动发现；配置与历史数据仅保存在本机，权限 0700/0600

## 功能模块

| 模块 | 内容 |
|---|---|
| 控制台 | 一排读数概括本机、服务器、GPU 和网络；下面依次是需要处理的问题、服务器集群与每块 GPU、网络健康、待办与运行中实验、即将续费、AI 用量、最近事件；各部分可显示/隐藏/拖动排序 |
| 本机监控 | CPU 总体与各核心负载、内存构成与压力、Swap、磁盘容量与读写速率、电池（电量/状态/健康度/循环次数/温度/功率）、系统级网络吞吐量（仅聚合计数）、运行时间、热状态；无公开 API 的读数（SoC 温度、封装功耗）明确标记为不可用 |
| 服务器 | 通过 SSH 执行一条**固定只读**查询采集 CPU/内存/磁盘/负载/运行时间与 NVIDIA GPU（nvidia-smi）；离线判定、指数退避重试、GPU 空闲与显存阈值告警、GPU 实时趋势、经授权的 GPU 进程列表 |
| 网络 | 一句话结论、过去 24 小时概览、本机 → Wi-Fi/有线 → 路由器 → DNS → 互联网的链路；延迟、Wi-Fi 信号、流量按 1 小时 / 24 小时 / 7 天查看；断开、无应答、变慢、信号弱按天列出。被动观测不发送数据；质量检测（ICMP 回显 + TCP 握手）默认关闭。每分钟摘要在本机保留 7 天。详见 [NETWORK.md](NETWORK.md) |
| SSH | 手动维护主机、分组、收藏、标签、最近使用；一键在“终端”中连接（参数严格校验，防命令注入）；正式模式可选择导入 SSH 配置中的主机信息，支持系统别名，不读取私钥 |
| 科研任务 | 以项目为中心：阶段、下一步、里程碑、实验、日志、链接；“今天”页汇总所有项目；一句话记录待办或实验；实验对比表、看板、时间轴；关联服务器与 GPU；进展复制为 Markdown；仅管理元数据，从不启动或停止真实任务 |
| AI 用量 | 授权一次后自动统计 Claude Code、Codex、Claude Desktop、Gemini CLI 和 Antigravity 写在本机的日志：API 等价费用、Token 和请求，完全离线。每个模型有固定的颜色，各处一致。新模型自动识别，历史按当时价格计算；没有价格的模型按最接近的版本估算，标“≈”且不并入合计。时段与工具筛选联动指标、图表、模型明细和最近调用，另有调用明细、价格、数据质量和手动录入标签页。控制台卡片、菜单栏和订阅详情使用同一套数字。网页和其他设备上的使用不在本机留下记录，无法统计 |
| 订阅 | 一句话添加、多行批量添加；试用、暂停、取消、手动续费、费用分摊；需要留意的事项、续费日历、支出分析、价格历史、续费提醒；手动汇率折算，缺少汇率的币种单独注明；导出 CSV 和日历文件 |
| 通知 | 事件分级、已读状态、筛选、免打扰时段、去重与冷却；系统通知可选且默认关闭 |
| 设置 | 语言、外观、数据源模式、模块开关、刷新频率、历史保留、通知偏好、菜单栏显示项、隐私采集开关、配置导出/导入（默认排除敏感信息） |

## 构建与运行

环境：macOS 14+，Swift 6（Command Line Tools 即可，无需 Xcode）。

```bash
Scripts/build_app.sh            # 生成 build.noindex/NEXUS.app（release，arm64，ad-hoc 签名）
open build.noindex/NEXUS.app
```

开发验收用隔离模式和独立临时目录：所有数据（包括本机指标）都是虚构的，不访问钥匙串、不发系统通知、不打开终端。

```bash
open -n build.noindex/NEXUS.app --args --isolated --data-dir "$(mktemp -d)"
```

运行测试（Command Line Tools 下 `swift test` 不会执行 Swift Testing，脚本自带一个小型运行器；装有 Xcode 时会直接调用 `swift test`）：

```bash
Scripts/test.sh
```

检查中文翻译覆盖率与占位符：

```bash
python3 Scripts/check_l10n.py
```

构建脚本不会把应用安装到“应用程序”文件夹，也不会设置登录项。

## 首次使用

1. 首次打开是模拟模式：服务器、网络和科研页面显示虚构数据，可以放心试用，也可以演练故障。正式使用前在设置 → 通用切换到正式模式。服务器、SSH、网络、科研、订阅和手动用量按工作区隔离，在模拟模式里录入的内容不会带到正式模式。
2. 打开 AI 用量，点“允许并开始”。NEXUS 只读取 AI 工具写在本机的用量日志，不保存对话内容，不联网，也不改变工具的设置。之后全部自动进行，停止采集也不影响查看历史。只想统计 Claude Code 和 Codex 时，选旁边的按钮。
3. 想让新模型自动有价格，在“价格”页开启一次“自动获取最新价格”，以后每天自动更新。它默认关闭；不开启时使用随应用附带的价格。
4. 正式模式的工作区最初是空的。在服务器页添加服务器，或在设置 → 隐私与数据中导入。新添加和导入的服务器都不会自动监控，核对系统 SSH 别名和主机密钥后再逐台启用。
5. 在订阅页按 ⌘N，用一句话写下名称、价格、周期和扣费日，例如“ChatGPT Plus 20 美元 每月26号”，识别结果可在添加前修改。金额可使用 499,99 或 1,299.50 等格式。三位尾数只允许符合当前地区分组的写法。计划支出按周期推算，不读取银行或付款流水。

## 快捷键

| 快捷键 | 作用 |
|---|---|
| ⌘1 … ⌘9 | 按侧边栏顺序切换模块 |
| ⌘K | 命令面板（跳转模块、服务器、主机、节点、实验，切换语言等） |
| ⌘N | 在当前模块新建（科研：待办、实验或日志；订阅：添加订阅） |
| ⌘Z | 撤销刚才的操作（提示条显示期间） |
| ⌘R | 刷新当前页面 |
| ⌘, | 设置窗口 |
| ⌘↩ | 在 SSH 页面连接当前主机 |

## 数据位置

- 默认：`~/Library/Application Support/NEXUS/`（`settings.json`、`local-history.sqlite`、`Simulation/`、`Live/`、`Usage/`、`Prices/`、`Imports/`）
- HTTP 检测的 Authorization 头（可选，仅正式运行模式）保存在钥匙串，服务名 `local.nexus.NEXUS`
- 应用自身偏好仅写入两项：`NSQuitAlwaysKeepsWindows=false`、`AppleLanguages`（让系统菜单跟随所选语言）

## 文档

- [验收结果](QA_REPORT.md) · [缺陷和回归](BUG_FIXES.md)
- [AI 用量与实时覆盖](AI_USAGE_GUIDE.md) · [价格来源](PRICING_SOURCES.md)
- [本机配置与导入](CONFIGURATION_GUIDE.md)

- [ARCHITECTURE.md](ARCHITECTURE.md)（初版设计，1.2 的采集与安全行为见上方指南）
- [SECURITY.md](SECURITY.md)：安全边界、权限模型、数据处理规则
- [DESIGN_SYSTEM.md](DESIGN_SYSTEM.md)：视觉设计规范
- [TEST_REPORT.md](TEST_REPORT.md)：测试与验收结果
- [PROGRESS.md](PROGRESS.md)（历史记录）
- [CHANGELOG.md](CHANGELOG.md)：版本记录

## 目录结构

```
Package.swift
Sources/NexusCore/      领域模型、逻辑、数据层、采集 Provider、服务、可观察 Store（可测试，无 UI）
Sources/NexusApp/       SwiftUI 界面、设计系统、应用入口与系统集成
Tests/NexusCoreTests/   Swift Testing 测试
Scripts/                build_app.sh、test.sh、make_icon.swift、check_l10n.py、prices/（价格包构建任务，未启用）
Resources/              Info.plist、AppIcon.icns（由 make_icon.swift 生成的原创图标）
```
