# NEXUS

**原生 macOS 个人数字基础设施控制中心** · Native macOS control center for your personal infrastructure

NEXUS 把本机硬件、远程 GPU 服务器、网络拓扑健康、SSH 连接、科研任务、软件订阅与 AI 工具用量集中在一个原生 SwiftUI 应用里。它默认运行在**模拟模式**：所有外部数据均为虚构、不会访问任何网络或远程主机；正式运行模式必须由你主动开启，且只访问你自己配置并启用的数据源。

- 原生 Swift 6 / SwiftUI / Swift Charts，Apple silicon（arm64），无 Electron、无 WebView、无第三方依赖
- 中英文界面，运行时随时切换（设置 › 通用、侧边栏 `EN/中` 按钮、⌘K 命令面板）
- 主窗口 + 菜单栏常驻面板，后台自动降低采样频率
- 无遥测、无云服务、无自动发现；配置与历史数据仅保存在本机，权限 0700/0600

## 功能模块

| 模块 | 内容 |
|---|---|
| 控制台 | 系统健康摘要、本机生命体征、需要处理的问题、服务器集群、GPU 容量、网络健康、运行中实验、即将续费、AI 用量、最近事件；卡片可显示/隐藏/拖动排序 |
| 本机监控 | CPU 总体与各核心负载、内存构成与压力、Swap、磁盘容量与读写速率、电池（电量/状态/健康度/循环次数/温度/功率）、系统级网络吞吐量（仅聚合计数）、运行时间、热状态；无公开 API 的读数（SoC 温度、封装功耗）明确标记为不可用 |
| 服务器 | 通过 SSH 执行一条**固定只读**查询采集 CPU/内存/磁盘/负载/运行时间与 NVIDIA GPU（nvidia-smi）；离线判定、指数退避重试、GPU 空闲与显存阈值告警、GPU 实时趋势、经授权的 GPU 进程列表 |
| 网络 | 可视化拓扑编辑器（拖拽、缩放平移、连线、自动布局、导入导出）；ICMP/TCP/HTTP(S)/DNS 检测，状态码、延迟、响应内容、JSON 字段、基准值一致性；严格区分节点在线/不可达、服务正常/异常、端到端成功/失败、路径已验证/未验证、未知、已暂停 |
| SSH | 手动维护主机、分组、收藏、标签、最近使用；一键在“终端”中连接（参数严格校验，防命令注入）；不导入 ssh_config、不读取私钥 |
| 科研任务 | 列表 / 看板（拖拽改状态）/ 时间轴；关联服务器与 GPU，实时显示 GPU 负载；完成/失败通知；仅管理元数据，从不启动或停止真实任务 |
| AI 用量 | 手动录入或导入 CSV；每日/每周趋势；额度与重置时间；**官方 / 本地统计 / 手动 / 导入 / 估算 / 未知** 来源明确区分，本地 Token 不会被当作剩余额度 |
| 订阅 | 多币种分别统计（可用手动汇率折算并标为估算）、续费日历、即将到期、支出趋势、分类占比、历史价格、续费提醒 |
| 通知 | 事件分级、已读状态、筛选、免打扰时段、去重与冷却；系统通知可选且默认关闭 |
| 设置 | 语言、外观、数据源模式、模块开关、刷新频率、历史保留、通知偏好、菜单栏显示项、隐私采集开关、配置导出/导入（默认排除敏感信息） |

## 构建与运行

环境：macOS 14+，Swift 6（Command Line Tools 即可，无需 Xcode）。

```bash
Scripts/build_app.sh            # 生成 build/NEXUS.app（release，arm64，ad-hoc 签名）
open build/NEXUS.app
```

开发时可把数据目录放在项目内，避免写入 `~/Library/Application Support`：

```bash
open -n build/NEXUS.app --args --data-dir "$PWD/.devdata"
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

1. 首次启动处于**模拟模式**，内置虚构的 Server Alpha/Beta/Gamma、Node A–E 拓扑、订阅、实验与 AI 用量，方便熟悉界面。网络页工具栏的“场景”菜单可注入故障（单节点离线、端到端失败、延迟骤增、基准值不一致、超时、路径无法验证等）。
2. 准备好后，在 **设置 › 通用 › 启用正式运行模式…** 阅读说明并确认。正式运行模式使用独立的、初始为空的工作区，模拟数据不会混入。
3. 添加服务器（选择 SSH agent 或身份文件路径，NEXUS 只保存路径）、拓扑节点与检测，并逐项开启。新建的服务器监控与网络检测默认关闭。

## 快捷键

| 快捷键 | 作用 |
|---|---|
| ⌘1 … ⌘9 | 切换模块 |
| ⌘K | 命令面板（跳转模块、服务器、主机、节点、实验，切换语言等） |
| ⌘N | 在当前模块新建项目 |
| ⌘R | 刷新当前页面 |
| ⌘, | 设置窗口 |
| ⌘↩ | 在 SSH 页面连接当前主机 |

## 数据位置

- 默认：`~/Library/Application Support/NEXUS/`（`settings.json`、`local-history.sqlite`、`Simulation/`、`Live/`）
- HTTP 检测的 Authorization 头（可选，仅正式运行模式）保存在钥匙串，服务名 `local.nexus.NEXUS`
- 应用自身偏好仅写入两项：`NSQuitAlwaysKeepsWindows=false`、`AppleLanguages`（让系统菜单跟随所选语言）

## 文档

- [ARCHITECTURE.md](ARCHITECTURE.md)：架构与模块设计、扩展接口
- [SECURITY.md](SECURITY.md)：安全边界、权限模型、数据处理规则
- [DESIGN_SYSTEM.md](DESIGN_SYSTEM.md)：视觉设计规范
- [TEST_REPORT.md](TEST_REPORT.md)：测试与验收结果
- [PROGRESS.md](PROGRESS.md)：开发进度
- [CHANGELOG.md](CHANGELOG.md)：版本记录

## 目录结构

```
Package.swift
Sources/NexusCore/      领域模型、逻辑、数据层、采集 Provider、服务、可观察 Store（可测试，无 UI）
Sources/NexusApp/       SwiftUI 界面、设计系统、应用入口与系统集成
Tests/NexusCoreTests/   Swift Testing 测试
Scripts/                build_app.sh、test.sh、make_icon.swift、check_l10n.py
Resources/              Info.plist、AppIcon.icns（由 make_icon.swift 生成的原创图标）
```
