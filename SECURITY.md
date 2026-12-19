# NEXUS 安全与隐私

## 1. 总体模型

| 模式 | 外部访问 |
|---|---|
| 模拟（默认） | 无。服务器、网络检测、终端连接全部由 Mock 实现，不会产生任何网络连接或子进程。 |
| 正式运行（需你在设置中阅读说明并确认） | 只访问你**手动配置并逐项开启**的服务器与检测；新建项默认关闭。 |

纵深防御：每个正式运行 Provider 在执行 I/O 前都会调用 `LiveAccessGate.authorize(...)`。即使误构造了真实 Provider，在模拟模式下也会被拒绝（测试覆盖：`DefaultOffTests`）。

`settings.json` 中的 `mode: live` 如果没有记录确认时间，启动时会被强制回到模拟模式。

## 2. NEXUS 不会做的事

- 不扫描或发现网络，不读取系统代理、路由、防火墙、DNS 配置，不获取公网 IP，不预置任何第三方检测地址。
- 不读取 `~/.ssh/config`、私钥内容、Cookie、钥匙串中其他应用的项目或其他应用的数据。
- 不枚举进程、网络连接或其他应用；本机网络吞吐量只读取所有非回环接口的**总字节计数**（`NET_RT_IFLIST2`），不读取接口名、地址或对端。
- 不执行任意远程命令，不修改远程主机，不启动/停止任何任务。
- 无遥测、无分析、无远程日志、无云端后端、无付费 API。
- 不使用 sudo，不安装后台服务或登录项，不安装到“应用程序”文件夹。

## 3. SSH 监控（正式运行模式）

调用方式（参数向量，不经过 shell）：

```
/usr/bin/ssh -F none -T -x -a -o BatchMode=yes -o ConnectTimeout=8 -o ServerAliveInterval=5 -o ServerAliveCountMax=2
  -o StrictHostKeyChecking=accept-new -o UserKnownHostsFile="<数据目录>/Live/known_hosts" -o GlobalKnownHostsFile=/dev/null
  -o PasswordAuthentication=no -o KbdInteractiveAuthentication=no -o ControlMaster=no -o ControlPath=none
  -o ClearAllForwardings=yes -o PermitLocalCommand=no -o LogLevel=ERROR -p <端口> -l <用户> [-i <密钥路径> -o IdentitiesOnly=yes]
  -- <主机> "exec /bin/sh -c '<固定脚本>'"
```

- `-F none`：不读取任何 ssh_config；主机密钥写入 NEXUS 自己的 known_hosts（首次使用时信任，之后变更会被拒绝）。
- 认证：SSH agent 或你选择的身份文件路径。NEXUS 只保存路径，从不打开密钥；后台监控不使用密码。
- 远程脚本完全由 `RemoteQuery` 中的常量拼装，不插入任何用户输入，只包含只读命令：`head`、`sleep`、`nproc`/`getconf`、`grep`、`df`、`cat`、`nvidia-smi --query-*`、`echo`。脚本全文在服务器详情页“NEXUS 在此服务器上执行的内容”中公开。测试会校验禁止词和命令白名单。
- GPU 进程列表仅在你为该服务器勾选授权后查询。
- 输出最多读取 512 KB；超时（25 s）或取消时终止 ssh 进程。

## 4. 网络检测（正式运行模式）

- 目标只能由你输入；主机名、IP、端口、URL 均经白名单校验（URL 仅 http/https，禁止内嵌凭据）。
- HTTP：临时会话（无 Cookie、无缓存），不跟随重定向，响应最多读取 256 KB；可选的 Authorization 头保存在钥匙串（服务名 `local.nexus.NEXUS`），不写入文件、导出或日志。
- ICMP 使用无特权数据报套接字；系统拒绝时报告“权限不足”。
- 检测失败时不会自动切换网络接口、路由或备用路径。

## 5. 终端连接

仅在你点击“在终端中连接”时执行。字段先经校验；无身份文件时打开 `ssh://user@host:port`，有身份文件时在临时目录写入一个权限 0700、执行后自删除的 `.command` 脚本，所有参数单引号转义。模拟模式只显示将要执行的命令。

## 6. 输入校验与注入防护

`InputValidator` 采用白名单：主机（RFC 1123 / IPv4 / IPv6，不能以 `-` 开头）、用户名（字母数字 `._-`，不能以 `-` 开头）、端口 1–65535、绝对路径（无控制字符、无 `..`）、URL。测试覆盖 `-oProxyCommand=…`、`;`、`$()`、反引号、换行、引号等注入样例。

## 7. 数据存储

- 位置：`~/Library/Application Support/NEXUS/`（开发时可用 `--data-dir`）。目录 0700，文件 0600；SQLite 数据库在打开前以 0600 创建，使 `-wal`/`-shm` 继承同样权限。
- JSON 原子写入，批量合并写入以减少磁盘写放大。
- 本机历史与工作区历史分离；模拟与正式运行工作区分离。
- 应用自身偏好只写两项：`NSQuitAlwaysKeepsWindows`、`AppleLanguages`。

## 8. 导出与导入

- 导出默认**排除**主机、用户名、密钥路径、检测目标与基准值、日志路径（替换为 `<redacted>`）；密钥类信息永远不导出。可在设置中显式选择包含连接信息。
- 导入的服务器监控与网络检测一律处于关闭状态，并重新校验每个字段。

## 9. 日志

使用 `os.Logger`（子系统 `local.nexus.NEXUS`），只记录静态描述与枚举值；不记录主机、名称、路径、URL 或任何配置值。

## 10. 数据来源与诚实性

- 无法通过受支持接口获取的读数（Apple silicon 的 SoC 温度、封装功耗）显示“不可用”并说明原因。
- 模拟数据在界面、事件与系统通知中都标注“模拟”。
- AI 剩余额度仅在额度与用量都以“官方”来源录入时显示；本地统计、估算或未知来源一律显示“剩余未知”。
- 网络路径只有在有独立证据（标记为路径证据的端到端检测通过且基准值一致）时才显示“已验证”。

## 11. 已知限制

- 应用未启用 App Sandbox：调用 `/usr/bin/ssh` 并让其访问你选择的密钥文件与沙盒模型冲突。上述限制由代码与测试保证。
- `StrictHostKeyChecking=accept-new` 是首次使用信任（TOFU）；首次连接前请自行核对主机指纹。
- SSH agent 模式下，OpenSSH 可能按其默认行为尝试 `~/.ssh` 中的默认身份（由 ssh 自身完成，NEXUS 不读取）。
- HTTP 检测无法强制 IPv4/IPv6，请用 TCP、ICMP 或 DNS 检测验证特定协议族。
