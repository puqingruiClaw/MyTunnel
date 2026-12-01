# MyTunnel

MyTunnel 是用 Rust 和 AppKit 编写的 macOS 原生 SSH 隧道管理器。它调用系统 OpenSSH，可以沿用终端里配好的主机别名、私钥和跳板，并在菜单栏管理多条隧道。

![MyTunnel 主窗口：按名称、主机或标签查找隧道，查看转发规则并启停连接](docs/guides/rust-main-window.png)

## 快速开始

从源码构建需要 macOS 14 或更高版本、Xcode 命令行工具，以及 Rust 1.89 或更高版本。在仓库根目录执行以下命令，即可用发布配置构建并打开应用。

```sh
make app-open
```

已有 `MyTunnel.app` 的用户可以直接打开应用。若要生成可拖入「应用程序」的安装镜像，运行 `make dmg`，产物位于 `dist/rust/`。本地构建默认使用 ad-hoc 签名，尚未经 Apple 公证。

在「MyTunnel → 语言 / Language」可随时切换简体中文或英文。首次启动按 macOS 的首选语言选择，之后记住你的选择。You can switch to English from **MyTunnel → 语言 / Language → English**.

## 连接第一条隧道

1. 在「文件 → 导入 SSH 配置」中选择可信的 SSH 配置文件，例如 `~/.ssh/config`。MyTunnel 保留别名和文件路径，连接时由 OpenSSH 读取 `Include`、`ProxyJump` 和身份配置。
2. 已有 `LocalForward`、`RemoteForward` 或 `DynamicForward` 的主机可直接连接。若只有主机别名，点击「编辑 → 添加规则」，选择「本地」，监听地址填 `15432`，目标地址填 `db.internal:5432`。
3. 点击「连接」。对于上述示例，数据库客户端连接 `127.0.0.1:15432` 即可。关闭主窗口后，仍可从菜单栏查看状态、停止或重连。

手工新建时，在「SSH 地址」填 `用户@主机` 或 SSH 别名，再填写转发规则即可保存。名称留空时使用主机名，端口、跳板、私钥和自动重连等设置在「高级」中。[新建与编辑隧道](docs/guides/rust-app.md#建立第一条隧道)

迁移已有脚本时，可在隧道详情中查看并复制等效 SSH 命令，对照 OpenSSH 已确认的转发规则，并从会话记录检查连接过程。[核对 SSH 命令和转发](docs/guides/rust-app.md#核对-ssh-命令和转发)

新配置默认要求主机密钥已登记。第一次连接新主机时，应先核对指纹。密码和私钥口令保存在 macOS 登录钥匙串。详细操作见[使用指南](docs/guides/rust-app.md)。

## 从旧版或 Core Tunnel 迁移

旧版 MyTunnel 用户可先退出 Swift 版，再从「文件 → 导入旧版 MyTunnel 配置」选择 `store.sqlite`。新版只读导入已配置的隧道，数据单独保存。[旧版迁移说明](docs/guides/rust-app.md#从旧版-mytunnel-迁移)

从 Core Tunnel 切换时，可复用已有的 OpenSSH 配置，或手工创建本地、远程和 SOCKS 转发。当前版本尚不支持 `.coretunnel` 专有备份、云同步和 AppleScript 自动化。

## 开发与验证

| 命令 | 用途 |
| --- | --- |
| `cargo run --locked` | 运行开发版 |
| `make test` | 运行 Rust 单元测试 |
| `make lint` | 检查 rustfmt 与 Clippy |
| `python3 scripts/test-rust-ssh.py` | 启动隔离的本机测试服务，验证真实 SSH 数据传输和认证。测试用 Python 环境需要 `asyncssh` 和 `bcrypt`。 |

[项目进度与验证](ROADMAP.md) · [开发约定](AGENTS.md)
