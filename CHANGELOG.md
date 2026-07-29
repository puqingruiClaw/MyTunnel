# Changelog

All notable changes to this project will be documented in this file.
The format is based on [Keep a Changelog](https://keepachangelog.com/en/1.1.0/)
and this project adheres to [Semantic Versioning](https://semver.org/spec/v2.0.0.html).

## [Unreleased]

### Added
- Sprint S0 完成：初始化 SwiftPM 工程骨架
  - App / UI / Domain / SSH / Persistence / Platform / Tests 六大模块目录
  - `MyTunnelApp` 主入口 + `MenuBarExtra` 菜单栏 + `AppDelegate`
  - 主窗口三栏布局占位（Sidebar / TunnelList / Detail）
  - `TunnelStub` 领域占位模型 + 示例数据
  - GitHub Actions CI（build + test + swiftlint）
  - SwiftLint / SwiftFormat 规则、`.gitignore`
  - swift-log 依赖接入
- 设计文档 `DESIGN.md`
- 开发计划 `PLAN.md`
- **Sprint S1 T1.4** 完成：ADR-001 SSH wrapper 选型
  - 新建 `docs/adr/000-index.md` 与 `docs/adr/001-ssh-wrapper.md`
  - 评估 NMSSH / SwiftSH / swift-nio-ssh / libssh2-binary 四候选，加权评分 62/59/93/106
  - 决策：采用 **libssh2 1.11.x via `DimaRU/Libssh2Prebuild` (SwiftPM binaryTarget)**
  - 关键理由：swift-nio-ssh 不支持 ssh-rsa / rsa-sha2-*；NMSSH/SwiftSH 维护停滞且面临 CocoaPods EOL (2026-12-02)
- **Sprint S1 T1.3** 代码集成完成：系统 `/usr/bin/ssh` 引擎 Spike
  - 新增 `Sources/SSH/SystemSSHEngine.swift`：`SSHEngine` 协议实现，用 `Process` 拉起 `/usr/bin/ssh`，`-N -T -o BatchMode=yes -o ExitOnForwardFailure=yes -o ServerAliveInterval=30 -o StrictHostKeyChecking=accept-new` 作为默认安全底座；`spikeDynamic()` 用于 T1.3 SOCKS 验收
  - 拆分**纯函数**便于单测：`SystemSSHEngine.buildArguments(config:options:)` 生成 argv，`SystemSSHEngine.parseStderrLine(_:pendingForwards:)` 将 OpenSSH stderr 常见提示（`Authenticated to` / `Warning: Permanently added` / `Permission denied` / `Host key verification failed` / `Connection refused` / `bind: Address already in use` 等）映射为 `SSHEngineEvent`
  - `SSHEngineError` 新增 `.processFailed(exitCode:tail:)`，用于捕获子进程早失败
  - `MyTunnelSSH` 工厂新增 `makeSystemSSHEngine(options:)`；`Options` 支持自定义 `sshBinaryURL` / `strictHostKeyChecking` / `extraOptions`
  - 新增 `Tests/MyTunnelTests/SystemSSHEngineTests.swift`：13 条纯函数/负面路径测试（参数拼装 4、stderr 解析 7、password 拒绝 1、`/usr/bin/ssh` fail-fast 1）+ 1 条 `MYTUNNEL_RUN_LIVE_SSHD=1` 门控的真连 SOCKS 测试
  - Verified：`swift build --disable-sandbox` ✅ / `swift test --disable-sandbox` ✅ 24/26 passed, 2 skipped（含真跑 `/usr/bin/ssh` 打向保留端口 1 在 54ms 内被判定为 `.processFailed`）
  - Pending：装完 Docker 后 `make sshd-up && MYTUNNEL_RUN_LIVE_SSHD=1 swift test` 完成 T1.3 SOCKS 运行时验证
- **Sprint S1 T1.2** 代码集成完成：libssh2 引擎 Spike
  - 新增 `Sources/SSH/SSHEngine.swift`：抽象协议 + 共同模型（`SSHEndpoint` / `SSHCredential` / `SSHForwardSpec` / `SSHConnectionConfig` / `SSHEngineEvent` / `SSHEngineError`），为双引擎架构提供统一接口
  - 新增 `Sources/SSH/LibSSH2Engine.swift`：桥接 `libssh2_session_init_ex` → `libssh2_session_handshake` → `libssh2_userauth_password_ex` / `libssh2_userauth_publickey_fromfile_ex` → `libssh2_channel_direct_tcpip_ex`，通过 `spikeConnect()` 一次性验收 handshake+auth+forward 打开
  - `Sources/SSH/MyTunnelSSH.swift`（原 `SSHModulePlaceholder`）暴露 `makeLibSSH2Engine()` 工厂
  - `Package.swift`：将 `MyTunnelSSH` 加入测试 target 依赖，允许对引擎做单元测试
  - 新增 `Tests/MyTunnelTests/LibSSH2EngineTests.swift`：8 条静态测试（工厂、事件流、值类型不变量、错误路径）+ 1 条真连测试 `testLiveHandshakeAgainstDockerSSHD`（默认 skip，`MYTUNNEL_RUN_LIVE_SSHD=1` 触发）
  - Verified：`swift build --disable-sandbox` ✅ / `swift test --disable-sandbox` ✅ 11/11 passed, 1 skipped
  - Pending：装完 Docker 后 `make sshd-up && MYTUNNEL_RUN_LIVE_SSHD=1 swift test` 完成 T1.2 运行时验证
- **Sprint S1 T1.1** 完成：测试用 sshd 容器基础设施
  - 新增 `docker-compose.test.yml`：`linuxserver/openssh-server:9.7_p1-r4-ls171` 靶机（暴露 127.0.0.1:2222，仅公钥登录）+ `nginx:1.27-alpine` 作为 Local Forward 靶标（不暴露宿主端口，强制走隧道）
  - 新增 `Tests/Fixtures/` 静态密钥：`tester_ed25519` 客户端密钥对、`ssh_host_ed25519_key` / `ssh_host_rsa_key`（RSA 用于后续 T1.2 验证 libssh2 对 rsa-sha2-* 的支持）、预生成 `known_hosts`
  - 新增 `scripts/test-sshd.sh` 与顶层 `Makefile`：`make sshd-up / sshd-down / sshd-logs / sshd-smoke / sshd-status` 一键管理
  - 明确边界：Docker 仅用于开发者本机与将来 Linux CI job，**不进入 App bundle**
  - Verified：`swift build` + `swift test` 无回归（仍 3/3 passed）
  - Static-verified (无 Docker 环境)：客户端/host key 指纹与 `known_hosts` 完全一致（ed25519 `AuYmQJm1…WHe0` + rsa `d/AnyyvS…k+fg`）；`docker-compose.test.yml` YAML 语法有效；`scripts/test-sshd.sh` `bash -n` 通过
  - Pending (需装 Docker Desktop 后本地跑)：`make sshd-up && make sshd-smoke` — 期望 stdout 含 `hello-from-mytunnel-test`

### Verified (2026-07-29)
在本机 Xcode 26.6 (Build 17F113) / Swift 6.3.3 / arm64 macOS 26 环境下：

| 验证项 | 命令 | 结果 |
| --- | --- | --- |
| 冷启动全量编译 | `swift build --disable-sandbox` | ✅ Build complete! (9.99s) |
| 单元测试 | `swift test --disable-sandbox` | ✅ 3/3 tests passed (0.002s) |
| App 启动 | `swift run --disable-sandbox MyTunnel` | ✅ AppDelegate 日志 "MyTunnel launched" |
| 运行时资源 | `ps` 观测 | CPU 0.0% / RSS 85 MB（达到设计文档非功能指标） |


[Unreleased]: https://github.com/your-org/MyTunnel/compare/main...HEAD
