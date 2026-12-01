# MyTunnel 用户指南（Swift Beta）

本页记录旧版操作。使用当前 Rust 应用请参阅 [MyTunnel 使用指南](../../guides/rust-app.md)。

MyTunnel 是一款 macOS 原生 SSH 端口转发工具，可管理 Local、Remote 和 Dynamic（SOCKS5）隧道。本指南面向直接安装 `.dmg` 的用户，不需要 Xcode、Swift 或 Docker。

> **当前版本为 Beta。** 分发包使用 ad-hoc 签名且未经 Apple 公证；SSH 主机密钥指纹校验尚未完成，当前连接会接受服务端提供的主机密钥。请只从可信来源获取安装包，并仅连接你信任的 SSH 服务器与网络。高安全性或生产环境请等待正式签名、公证和主机密钥校验完成后再使用。

## 系统要求

- Apple Silicon Mac（M1 或更新芯片）
- macOS 14 Sonoma 或更新版本
- 一个可访问的 SSH 服务器，以及有效的用户名和密码或私钥
- 使用 Remote Forward 时，SSH 服务端需允许 TCP 转发

当前预构建安装包不支持 Intel Mac，也不支持 macOS 13 或更早版本。

## 安装与首次启动

1. 从可信来源取得 `MyTunnel-<version>.dmg`。
2. 双击 DMG，将 `MyTunnel` 拖到 `Applications`。
3. 在 Finder 中打开“应用程序”，找到 `MyTunnel`。
4. 首次启动时，右键 `MyTunnel`，选择“打开”，再在系统对话框中确认“打开”。
5. 如果系统没有显示“打开”按钮，请前往“系统设置 → 隐私与安全性”，确认安装包来源可信后选择“仍要打开”。
6. 根据需要允许通知。拒绝通知不会影响隧道连接。
7. 安装完成后可推出并删除 DMG；应用应从 `/Applications` 中启动。

由于当前安装包未经公证，直接双击时 macOS 可能显示“Apple 无法验证此 App”。不要关闭 Gatekeeper，也不要对来源不明的安装包绕过此保护。

## 界面概览

- **主窗口左侧**：按 `All`、`Active` 和 `Failed` 筛选隧道。
- **主窗口中间**：搜索、新建、导入，以及每条隧道的状态和快速启停按钮。
- **主窗口右侧**：所选隧道的连接状态、监听地址、目标地址和主要操作。
- **菜单栏图标**：关闭主窗口后仍可快速启动、停止或重试隧道，也可重新打开主窗口或退出应用。
- **日志窗口**：从 macOS 菜单栏选择“Window → MyTunnel 日志”。

关闭主窗口不会退出 MyTunnel，菜单栏中的隧道会继续运行。要停止所有隧道并完全退出，请在菜单栏面板中选择 `Quit`，或按 `Command-Q`。

## 创建第一条 Local Tunnel

Local Tunnel 最常见：你的 Mac 监听一个本地端口，流量经 SSH 服务器转发到其可访问的目标服务。

例如，通过 `bastion.example.com` 访问内网数据库 `db.internal:3306`：

1. 点击 `+ New`。
2. 在 **General** 中填写：
   - `Name`：例如 `Internal MySQL`
   - `Auto-reconnect on failure`：建议保持开启
   - `Max retries`：`0` 表示无限重试；其他值表示最大重试次数
3. 在 **Connection** 中填写：
   - `Hostname`：`bastion.example.com`
   - `Port`：通常为 `22`
   - `User`：SSH 用户名
   - `Auth`：选择 `Password` 或 `Public key`
4. 使用密码认证时输入 SSH 密码。使用公钥认证时点击 `Choose…` 选择私钥；如果私钥有 passphrase，勾选 `Passphrase-protected` 并输入 passphrase。
5. 在 **Local Forward (-L)** 中填写：
   - `Listen host`：`127.0.0.1`
   - `Listen port`：例如 `13306`
   - `Target host`：`db.internal`
   - `Target port`：`3306`
6. 点击 `Save`。
7. 选中该隧道并点击 `Connect`，等待状态变为 `Connected`。
8. 将数据库客户端连接到 `127.0.0.1:13306`。

`Target host` 是从 SSH 服务器一侧访问的地址，因此它可以是你的 Mac 无法直接解析或访问的内网主机名。

密码和私钥 passphrase 会写入 macOS 登录钥匙串，不会写入 MyTunnel 的配置数据库。编辑已有隧道时，密码或 passphrase 留空表示保留原值。私钥文件本身不会被复制；移动或删除原文件后需要重新选择。

## 选择转发类型

| 类型 | 数据流向 | 常见用途 | 注意事项 |
| --- | --- | --- | --- |
| `Local (-L)` | Mac 监听地址 → SSH → 远端可访问的目标 | 访问内网数据库、Web 服务或管理端口 | 通常使用 `127.0.0.1`，避免把服务暴露给局域网 |
| `Remote (-R)` | SSH 服务器监听地址 → SSH → Mac 可访问的目标 | 临时把本机开发服务提供给远端 | 服务端必须允许 TCP 转发；非回环监听还可能需要 `GatewayPorts` |
| `Dynamic (-D)` | Mac 上的 SOCKS5 代理 → SSH → 动态目标 | 浏览器或命令行工具临时走 SSH 代理 | 必须使用固定的非零监听端口；客户端需配置为 SOCKS5 |

### Local Forward

- 推荐把 `Listen host` 设为 `127.0.0.1`。
- `0.0.0.0` 会监听所有网络接口，同一网络中的其他设备可能访问该端口；除非明确需要，否则不要使用。
- Local 和 Remote 模式允许把端口设为 `0` 交给系统随机分配，但当前 UI 不会醒目显示实际端口，日常使用建议填写固定端口。

### Remote Forward

例如，让 SSH 服务器的 `127.0.0.1:18080` 转发到你的 Mac 可访问的 `127.0.0.1:8080`：

- `Listen host`：`127.0.0.1`
- `Listen port`：`18080`
- `Target host`：`127.0.0.1`
- `Target port`：`8080`

如果远端其他机器也需要访问该端口，可能需要监听 `0.0.0.0` 并在 SSH 服务端启用 `GatewayPorts`。这样会扩大暴露范围，使用前请同时检查服务端防火墙和访问控制。

### Dynamic Forward

例如创建本机 SOCKS5 代理：

- `Listen host`：`127.0.0.1`
- `Listen port`：`1080`
- `Target host` 和 `Target port`：Dynamic 模式下不使用

随后把支持 SOCKS5 的应用配置为连接 `127.0.0.1:1080`。如果客户端提供“通过代理解析 DNS”或 `socks5h` 选项，启用它可减少本地 DNS 泄漏。

## 启动、停止与重连

状态灯和操作按钮含义如下：

| 状态 | 含义 | 可用操作 |
| --- | --- | --- |
| `Disconnected` | 已停止 | `Connect` |
| `Connecting` | 正在连接 | 取消连接 |
| `Connected` | 已连接 | `Disconnect` |
| `Reconnecting` | 连接中断，正在自动重试 | 停止重连 |
| `Failed` | 连接失败或重试已耗尽 | `Retry` |

- 在列表行、右侧详情或菜单栏面板中均可启停隧道。
- 右键隧道并选择 `Edit…` 可修改配置。
- 网络离线时，自动重连会暂停；网络恢复后会继续尝试。
- `Max retries = 0` 表示无限重试。若不希望后台持续重试，请关闭 `Auto-reconnect on failure` 或设置有限次数。
- `Auto-start on launch` 当前只保存设置，Beta 版本尚未在启动时自动连接；启动应用后仍需手动连接。

## 导入 SSH Config

1. 点击主窗口中的“导入…”。
2. 选择“使用 `~/.ssh/config`”，或手动选择其他配置文件。
3. 检查预览结果，取消不需要的条目，然后点击“导入”。

解析器可识别 `Host`、`HostName`、`Port`、`User`、`IdentityFile` 和 `ProxyJump`，并会提示被忽略的未知关键字。通配符 Host 段不会导入。

当前 Beta 中，导入仅保存主机记录：

- 不会自动创建端口转发隧道；
- `ProxyJump` 只会出现在预览中，尚不会保存为可运行的跳板链；
- `New Tunnel` 表单尚未提供完整的已导入主机选择流程，连接和转发字段仍需手动填写。

导入前请以预览为准，不要假设 OpenSSH 配置中的所有行为都会被复制。

## 通知与日志

MyTunnel 可在隧道连接成功、开始重连或最终失败时发送系统通知。可在“系统设置 → 通知 → MyTunnel”中修改权限。通过 `.app` 启动时通知可用；直接运行开发用裸二进制时通知会被禁用。

排查问题时：

1. 打开“Window → MyTunnel 日志”。
2. 将等级设为 `Warning` 或 `Error`，也可按主机名或错误关键字搜索。
3. 选择相关记录并点击“复制所选”。

日志只保留当前进程内最近约 2,000 条记录，退出应用后不会作为日志文件长期保存。常见密码、token 和 API key 形式会被脱敏，但无法保证识别所有敏感内容；把日志发给他人前仍应人工检查。

## 常见问题

| 现象 | 建议处理 |
| --- | --- |
| macOS 阻止首次启动 | 确认 DMG 来源可信，然后在 Finder 中右键应用并选择“打开”，或在“隐私与安全性”中选择“仍要打开” |
| 一直显示 `Connecting` 或超时 | 确认主机名、SSH 端口、网络/VPN 和防火墙；可先在终端用 `ssh -p <port> <user>@<host>` 验证基本连通性 |
| `Authentication failed` | 检查用户名和认证方式；编辑隧道并重新输入密码或 passphrase；确认公钥已安装到服务端 |
| 找不到或无法读取私钥 | 重新选择私钥文件，确认文件仍在原路径且当前 macOS 用户有读取权限 |
| `Address already in use` | 更换监听端口，或先停止占用该端口的其他程序 |
| Local Tunnel 已连接但目标不可达 | `Target host` 必须能从 SSH 服务器一侧访问；检查目标服务、防火墙和端口 |
| Remote Forward 失败 | 请服务端管理员检查 `AllowTcpForwarding`；非回环监听还需检查 `GatewayPorts` 和防火墙 |
| Dynamic Tunnel 已连接但应用未走代理 | 确认应用使用 SOCKS5 而不是 HTTP 代理，并指向正确的监听地址和端口 |
| 没有系统通知 | 在系统设置中检查 MyTunnel 通知权限，并确保从 `/Applications/MyTunnel.app` 启动 |
| 主窗口关闭后找不到应用 | 点击 macOS 菜单栏中的网络图标，再选择 `Open MyTunnel` |

## 数据与安全

- 隧道和主机配置保存在 `~/Library/Application Support/MyTunnel/store.sqlite`。
- 密码和私钥 passphrase 保存在 macOS 登录钥匙串，service 名为 `com.mytunnel.app`。
- 默认使用 `127.0.0.1` 监听可减少意外暴露；使用 `0.0.0.0` 前应明确评估局域网访问风险。
- 当前 Beta 尚未强制校验 SSH 主机密钥指纹，无法防御不可信网络中的中间人攻击。
- 安装包的 ad-hoc 签名只提供基础的代码完整性校验，任何人都可以重新签名；它不能证明发布者身份，也不等同于 Apple 公证。

## 卸载

1. 停止所有隧道并退出 MyTunnel。
2. 将 `/Applications/MyTunnel.app` 移到废纸篓。
3. 如果还要删除所有配置，在 Finder 中选择“前往 → 前往文件夹…”，打开 `~/Library/Application Support/MyTunnel/`，确认不再需要后删除该文件夹。
4. 如果还要删除保存的凭据，打开“钥匙串访问”，查找 service `com.mytunnel.app`，核对账号后删除对应的通用密码项目。

只删除应用不会删除配置或钥匙串凭据，之后重新安装仍可能继续使用原有数据。
