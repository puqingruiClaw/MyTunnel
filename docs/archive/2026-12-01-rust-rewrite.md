# MyTunnel Rust 重构验收方案

状态：Rust 版已交付，方案归档。当前验收结果见[项目进度](../../ROADMAP.md)。

## 重构前的 Swift 版本

MyTunnel 的 macOS 主窗口和菜单栏已有多隧道管理入口。SwiftData 保存主机与转发配置，密码和私钥口令由 Keychain 保存。现有连接入口在 [AppState.swift](https://github.com/puqingruiClaw/MyTunnel/blob/dbbb813fa3a961cdab3e093c7c66e2c486493954/Sources/App/AppState.swift)，其引擎协议要求连接成功返回时认证和转发均已就绪。[引擎协议](https://github.com/puqingruiClaw/MyTunnel/blob/dbbb813fa3a961cdab3e093c7c66e2c486493954/Sources/SSH/SSHEngine.swift)

当前实现有两个直接影响切换的缺口。SSH 配置导入能预览跳板，但保存时只写入主机记录。应用默认使用的 libssh2 引擎遇到跳板链会返回错误。[导入实现](https://github.com/puqingruiClaw/MyTunnel/blob/dbbb813fa3a961cdab3e093c7c66e2c486493954/Sources/UI/Import/ImportWizardViewModel.swift) · [引擎实现](https://github.com/puqingruiClaw/MyTunnel/blob/dbbb813fa3a961cdab3e093c7c66e2c486493954/Sources/SSH/LibSSH2Engine.swift)

## 已选定的重构范围

主窗口、菜单栏、存储、钥匙串集成与隧道运行时采用 Rust。系统 OpenSSH 负责协议、用户配置和跳板。旧 SwiftData 配置通过只读导入进入新版独立存储。

[Core Tunnel 官网](https://codinn.com/tunnel/)还列有标签、主机级高级选项、导入导出、同步与 AppleScript 自动化。首版是否需要这些功能，按实际切换需求确定。

## 验收顺序

| 场景 | 通过条件 |
| --- | --- |
| 现有配置与凭据 | 用测试配置覆盖密码、加密私钥和 agent。升级后能从应用连接原有隧道，配置文件、日志和子进程参数均不含密码或口令。 |
| 三种转发 | 在隔离的 sshd 环境中分别发起本地、远程和 SOCKS5 转发，各自从对应入口取得目标服务的已知响应。端口占用或服务端拒绝转发时，界面显示失败。 |
| SSH 配置与跳板 | 从应用选择含主机别名和 ProxyJump 的配置，连接只能经跳板访问的目标，取得预期响应。已记录的主机密钥发生变化时，连接失败并停止重试。 |
| 多隧道与重连 | 同时连接两条隧道。停止其中一条后另一条仍能传输。断网和睡眠恢复后能重新连接，重连期间手动停止后不再拉起子进程。 |
| 桌面交付 | 从打包的应用完成创建、连接、关闭主窗口、菜单栏启停与退出，核对真实界面和流量，并确认退出后监听端口已释放。 |

## 重构前基线

2026-12-01，现有 Swift 配置构建测试通过 17 项。系统 OpenSSH 能解析三类转发参数。这些检查记录重构前的配置生成行为。Rust 版本的回环 SSH 验收使用独立测试服务。
