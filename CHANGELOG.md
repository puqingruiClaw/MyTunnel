# Changelog

All notable changes to this project will be documented in this file.
The format is based on [Keep a Changelog](https://keepachangelog.com/en/1.1.0/)
and this project adheres to [Semantic Versioning](https://semver.org/spec/v2.0.0.html).

## [Unreleased]

### Added
- **Sprint S2 T2.2 完成 (2026-07-30)**：SwiftData 持久化门面落地，`swift test --disable-sandbox` 47/47 passed（2 skipped，全 9 条新增 `SwiftDataStoreTests` 全绿）
  - [Sources/Domain/Persistence/SwiftDataStore.swift](Sources/Domain/Persistence/SwiftDataStore.swift)：`public actor SwiftDataStore` —— 用 actor 隔离所有写路径，天然串行化多个 `ConnectionSupervisor` / UI Task 的并发保存，防竞态
  - 全 `async` API：Tunnel（create/fetch by id/fetchAll/update/delete）、HostAlias（create/fetchAll/delete）、Tag（upsert 幂等/fetch/delete）、counts 聚合；`fetchTunnels()` 默认按 `updatedAt` 降序（列表"最近使用置顶"契约）
  - [StoreError](Sources/Domain/Persistence/SwiftDataStore.swift)：`.notFound(id:)` / `.invalidPath(URL, underlying:)` / `.persistenceFailed(operation:, underlying:)` 三态归一化，`LocalizedError.errorDescription` 中文化便于 UI 直接展示
  - `defaultStoreURL()` 严格对齐 [DESIGN §5.2](DESIGN.md)：`~/Library/Application Support/MyTunnel/store.sqlite`；`inMemory()` 静态工厂供测试与预览
  - **不暴露内部 `ModelContext`** —— 强制调用方走 actor 边界，否则外部代码可以绕过并发保护直接写
  - [Tests/MyTunnelTests/SwiftDataStoreTests.swift](Tests/MyTunnelTests/SwiftDataStoreTests.swift)：9 条测试覆盖 CRUD 生命周期 / notFound 分支 / updatedAt 排序 / update 自动刷时间戳 / Tag upsert 幂等 / deleteRule .nullify 联动 / counts 聚合 / **50 并发写入串行化** / bindings 编码往返

### Notes
- **实现位置偏离 DESIGN §4.2 目录建议**：DESIGN 里 `Persistence/SwiftDataStore.swift`，实际落到 [Sources/Domain/Persistence/](Sources/Domain/Persistence/)。原因：T2.1 把 `@Model` 实体（`Tunnel/HostAlias/Tag`）放在了 `MyTunnelDomain` target，而 `MyTunnelPersistence` target 不依赖 `MyTunnelDomain`；把 Store 提到 Domain 层，既保持了 [DESIGN §4.1 分层图](DESIGN.md)"Domain 拿 Store 门面"的语义，又避免了循环依赖。`MyTunnelPersistence` target 保留给 Keychain / FileLogger 等纯基础设施设施使用。

## [Previously]

### Added
- **Sprint S2 T2.1 完成 (2026-07-30)**：SwiftData 实体层落地，`swift test --disable-sandbox` 38/38 passed（2 skipped）
  - [Sources/Domain/Models/Tunnel.swift](Sources/Domain/Models/Tunnel.swift)：`@Model Tunnel`，字段与 [DESIGN §5.1](DESIGN.md) 一一对应；`kindRaw: String` + `kind: TunnelKind` 计算属性防 `RawRepresentable` 迁移坑；`bindingsData: Data` + `bindings: [ForwardBinding]` 计算属性（写路径自动刷 `updatedAt`）
  - [Sources/Domain/Models/HostAlias.swift](Sources/Domain/Models/HostAlias.swift) / [Tag.swift](Sources/Domain/Models/Tag.swift)：`@Model` 独立实体，配 `@Relationship(inverse:)` 反向 —— `HostAlias.tunnelsUsingAsHost` / `tunnelsUsingAsJump` / `Tag.tunnels`；删除规则统一 `.nullify`
  - [Sources/Domain/Models/TunnelValueTypes.swift](Sources/Domain/Models/TunnelValueTypes.swift)：`ForwardBinding` (Codable + Identifiable) + `TunnelKind` / `HostKeyPolicy` / `AuthMethod` 值枚举；`ForwardBindingCodec` 独立函数式编解码器 —— 空数组编码为 `[]`、损坏数据降级为空数组不 crash
  - [Sources/Domain/Models/TunnelSchema.swift](Sources/Domain/Models/TunnelSchema.swift)：`TunnelSchema.makeSchema()` 聚合三个 `@Model`，供 T2.2 `SwiftDataStore` 与测试双端一致引用
  - [Tests/MyTunnelTests/TunnelModelTests.swift](Tests/MyTunnelTests/TunnelModelTests.swift)：9 条测试覆盖 codec 往返 / 空数据 / 脏数据降级 / 插入-查询 / `updatedAt` 联动 / `@Attribute(.unique)` 唯一约束 / 反向关系自动填充 / `.nullify` 删除 / `jumpChain` 集合语义
  - **已知遗留**：`jumpChain: [HostAlias]` 顺序不稳定（SwiftData to-many 集合语义），修复方案（中间实体 or `jumpChainOrderData`）见 [Tunnel.jumpChain 注释](Sources/Domain/Models/Tunnel.swift)，转入 T2.3

### Changed
- **Package.swift platforms `.macOS(.v13)` → `.macOS(.v14)`**（T2.1 前置）— SwiftData 需要 macOS 14+；同步更新 [README.md](README.md)（"macOS 14 Sonoma 及以上"）、[DESIGN.md §1.3/§4.4](DESIGN.md)；CI runner 早在 `macos-14`，无需改动。PLAN §S2 风险栏"macOS 13 回落 Core Data"已解除。

## [Previously]

### Added
- **Sprint S1 T1.5 完成 (2026-07-30)**：补 4 条针对性单元测试，锁定 T1.1-T1.3 期间修的两个真 bug 与两个隐藏契约，`MYTUNNEL_RUN_LIVE_SSHD=1 swift test` 29/29 passed
  - [testEventStreamFinishesAfterFailedConnect](Tests/MyTunnelTests/LibSSH2EngineTests.swift)：连接失败后 `LibSSH2Engine.events` 必须 finish，避免消费方 `for-await` 永久挂起
  - [testLiveHandshakeAgainstDockerSSHD](Tests/MyTunnelTests/LibSSH2EngineTests.swift) 新增 ECDSA 回归断言：如果指纹回到 `SHA256:/Lzu9TX1HRwfCogIzj6RNfb2ng0dov4wAx2U6Vm0HOI` 说明 [libssh2_session_method_pref](Sources/SSH/LibSSH2Engine.swift) 被误删，测试给出明确的失败信号
  - [testBuildArgumentsWithoutForwardsProducesNoForwardFlags](Tests/MyTunnelTests/SystemSSHEngineTests.swift)：`forwards: []` 时不生成 `-L/-R/-D`，但 `-N -T -p -i -o IdentitiesOnly=yes` / `user@host` 完整；保护未来 keep-alive 探针连接场景
  - [testParseStderrLineHandlesCRLFAndLeadingWhitespace](Tests/MyTunnelTests/SystemSSHEngineTests.swift)：OpenSSH stderr 可能带 `\r`（pty/Windows sshd）或前导空白，解析器必须鲁棒

- **Sprint S1 T1.1 / T1.2 / T1.3 运行时验证全部通过 (2026-07-30)**
  - T1.1：`make sshd-up && make sshd-smoke` 返回 `hello-from-mytunnel-test`；容器 host key 指纹与 [Tests/Fixtures/known_hosts](Tests/Fixtures/known_hosts) 完全一致（ED25519 `SHA256:AuYmQJm1D3zoCA3Fjj0vC443xVSD+l6e/RHo4ExWHe0`、RSA `SHA256:d/AnyyvSwAy5IxcYQCUYNOK6dGESjRSJR1tRNwtk+fg`）
  - T1.2：`MYTUNNEL_RUN_LIVE_SSHD=1 swift test` 26/26 passed；`testLiveHandshakeAgainstDockerSSHD` 完成 libssh2 → handshake → 公钥认证 → direct-tcpip 全链路，实测指纹与 known_hosts ED25519 条目一致
  - T1.3：`testLiveDynamicForwardAgainstDockerSSHD` 起 SOCKS5 `-D 11080` 成功；**额外数据面验证**：`curl --socks5-hostname 127.0.0.1:11080 http://mytunnel-test-target/` 返回 `HTTP=200 size=615`（nginx 靶标不曾对宿主机暴露，证明流量真的经 SSH 隧道 direct-tcpip 转发）
- **[Sources/SSH/LibSSH2Engine.swift](Sources/SSH/LibSSH2Engine.swift) 指纹算法修正**：改用 `libssh2_session_hostkey` 拿 SSH wire-format blob + CryptoKit `SHA256.hash`，与 OpenSSH `ssh-keygen -lf` / `known_hosts` 完全一致（旧实现基于 `libssh2_hostkey_hash` 只对内部裸 key 摘要，与 OpenSSH 不匹配）；新增 `libssh2_session_method_pref(LIBSSH2_METHOD_HOSTKEY, "ssh-ed25519,ecdsa-sha2-nistp256,rsa-sha2-512,rsa-sha2-256")` 让协商优先落到 ED25519
- **[docker-compose.test.yml](docker-compose.test.yml) 打开 TCP 转发**：linuxserver/openssh-server 镜像默认 `AllowTcpForwarding no` 会拒绝所有 `-D/-L/-R`；新增 [Tests/Fixtures/custom-cont-init.d/10-enable-forwarding.sh](Tests/Fixtures/custom-cont-init.d/10-enable-forwarding.sh) 通过 s6-overlay 在 sshd 启动前改写 `/etc/ssh/sshd_config`
- **[Tests/MyTunnelTests/LibSSH2EngineTests.swift](Tests/MyTunnelTests/LibSSH2EngineTests.swift) 真连测试**：从密码认证改为 [Tests/Fixtures/ssh-keys/tester_ed25519](Tests/Fixtures/ssh-keys/tester_ed25519) 公钥认证以适配容器（`PASSWORD_ACCESS=false`），并断言指纹与 fixtures 完全一致；[Tests/MyTunnelTests/SystemSSHEngineTests.swift](Tests/MyTunnelTests/SystemSSHEngineTests.swift) 相对私钥路径改为绝对路径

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
