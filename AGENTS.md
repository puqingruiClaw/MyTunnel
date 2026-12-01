# MyTunnel 项目规范

MyTunnel 是面向 macOS 14 及以上的 SSH 端口转发管理器。现行应用使用 Cargo 构建，Rust 通过 AppKit 绘制主窗口和菜单栏，通过系统 OpenSSH 建立连接。

## 工程入口

| 目录 | 职责 |
| --- | --- |
| `rust/` | 应用入口、原生界面、配置存储、SSH 生命周期、登录钥匙串及会话记录。模块依赖见 [Cargo.toml](Cargo.toml)。 |
| `scripts/` | 应用与 DMG 打包、SSH 集成测试。 |
| `Tests/Fixtures/` | 本地 Docker SSH 测试服务使用的固定密钥和配置，供 `make sshd-smoke` 验证。 |
| `docs/` | 现行使用指南位于 `guides/`，旧设计、版本说明和已落地方案位于 `archive/`。 |

## 工程约定

- OpenSSH 确认转发已建立后才报告已连接。停止、重试和退出都需要回收当前连接的子进程及其跳板。
- SSH 配置导入只枚举主机别名，实际连接交给系统 OpenSSH 解析选定的可信源文件。改动配置处理时同时覆盖导入后连接和手工创建的规则。
- 密码与私钥口令只存入登录钥匙串。配置只含引用；askpass 只向当前连接启动的受验进程提供凭据。
- 使用 `MYTUNNEL_DATA_DIR` 将测试配置与用户数据隔离。旧 SwiftData 库通过显式只读导入，新配置以防冲突的原子写入保存。

## 常用验证

`cargo run --locked` 启动，`make app` 打包。局部改动通过 `cargo test --locked model::` 等模块过滤器验证。跨模块改动运行 `make test` 和 `make lint`。

连接、凭据或生命周期发生变化时，在装有 `asyncssh` 和 `bcrypt` 的 Python 环境中运行 `python3 scripts/test-rust-ssh.py`。此测试动态生成 SSH 身份，只监听回环地址。菜单栏和退出清理需从实际 macOS 应用验收。

## 文档入口

[使用指南](docs/guides/rust-app.md) · [从旧版迁移](docs/guides/rust-app.md#从旧版-mytunnel-迁移) · [项目进度与验证](ROADMAP.md) · [Swift Beta 设计归档](docs/archive/swift-beta/DESIGN.md)
