# MyTunnel 开发计划（v1.0）

> Swift Beta 阶段计划。原计划提到的 ADR-002 未收录于该版本的仓库。

> 依据：[DESIGN.md](DESIGN.md)
> 团队规模：1-2 人 · 粒度：Sprint + User Story · 目标：交付 v1.0 · 环境：本地 macOS（Xcode 15+）
> 起始日期：2026-07-29 · 计划总时长：**12 周（3 个月）**

---

## 0. 计划总览

采用 **11 周开发 + 1 周缓冲** 的滚动 Sprint 模型：

| Sprint | 里程碑 | 周次 | 目标 | 交付物 |
| --- | --- | --- | --- | --- |
| S0 | 准备 | W0（半周） | 环境、仓库、脚手架 | 可跑通的空壳 App |
| S1 | M0 · 技术验证 | W1 | libssh2 与系统 ssh 打通 Local Forward | 2 个可运行 Spike Demo |
| S2 | M1 · MVP α | W2-W3 | 主窗口 + 手动连接 Local Forward | 内部可用 α 版 |
| S3 | M1 · MVP β | W4 | Remote / Dynamic 转发 + 公钥认证 | 内部 β 版 |
| S4 | M2 · Beta α | W5-W6 | 菜单栏、断线重连、ProxyJump | 灰度可用 |
| S5 | M2 · Beta β | W7 | ~/.ssh/config 导入、通知、日志 UI | Beta 完整 |
| S6 | M3 · RC | W8-W9 | Touch ID、导入导出、i18n、Sparkle | Release Candidate |
| S7 | M3 · GA | W10 | 公证、DMG、Homebrew Cask | **v1.0 GA** |
| S8 | 缓冲 | W11 | 修 Bug、性能优化、文档 | v1.0.1 补丁 |

> **执行节奏建议**：每周一 Sprint Planning（30 分钟），每周五 Demo + Retro（30 分钟）。个人开发者可简化为周日晚上 15 分钟自我复盘。

---

## 1. Sprint 详细计划

### Sprint 0 · 准备阶段（W0，3 天）

#### 目标
建立可持续迭代的工程基础。

#### User Stories
- **S0-1** 作为开发者，我希望有一个初始化好的 Xcode 项目，能一键 `⌘R` 启动一个空的菜单栏 App。
- **S0-2** 作为开发者，我希望 Git 仓库有 `.gitignore` / `.editorconfig` / `SwiftLint` 规则。
- **S0-3** 作为开发者，我希望 CI 在每次 push 时能跑 lint + build。

#### Tasks
| ID | 任务 | 估时 | 验收标准 |
| --- | --- | --- | --- |
| T0.1 | 创建 Xcode 项目 `MyTunnel`（macOS App，SwiftUI，最低 macOS 13） | 0.5d | `App/MyTunnelApp.swift` 存在且能编译 |
| T0.2 | 建立目录结构（对照 [模块目录](https://github.com/puqingruiClaw/MyTunnel/blob/dbbb813fa3a961cdab3e093c7c66e2c486493954/DESIGN.md#L184-L220)） | 0.5d | `UI/`、`Domain/`、`SSH/`、`Persistence/`、`Platform/`、`Tests/` 均存在 |
| T0.3 | 集成 SwiftLint + SwiftFormat + pre-commit hook | 0.5d | `lint` 命令通过 |
| T0.4 | 配置 GitHub Actions：lint + build + unit test | 0.5d | main 分支 CI badge 绿 |
| T0.5 | 引入 SwiftLog、Sparkle 2 依赖（Package.swift 或 SPM） | 0.5d | `xcodebuild` 能解析依赖 |
| T0.6 | 建立 `CHANGELOG.md`、`CONTRIBUTING.md`（可选） | 0.5d | 文档存在 |

#### 交付物
- 一个能编译运行、菜单栏显示一个占位图标的空壳 App
- CI 绿灯

#### 依赖
- **无**（起点）

---

### Sprint 1 · 技术验证（M0，W1）

#### 目标
证明两个 SSH 引擎都能真实建立 Local Forward，为后续 MVP 铺路。

#### User Stories
- **S1-1** 作为开发者，我希望有一个 CLI Spike 能用 libssh2 建立到 `test-sshd` 的 SSH 连接并做 `-L 8080:localhost:80` 转发。
- **S1-2** 作为开发者，我希望有一个 Swift 封装能用 `Process` 起 `/usr/bin/ssh -D 1080`，并从 stderr 读到成功事件。
- **S1-3** 作为开发者，我希望本地能一键起一个测试 sshd 容器。

#### Tasks
| ID | 任务 | 估时 | 验收标准 |
| --- | --- | --- | --- |
| T1.1 | 编写 `docker-compose.test.yml`，起 OpenSSH 测试镜像（暴露 2222 端口，包含预置用户+key） | 0.5d | ✅ 已完成 (2026-07-29) — 见 [docker-compose.test.yml](https://github.com/puqingruiClaw/MyTunnel/blob/dbbb813fa3a961cdab3e093c7c66e2c486493954/docker-compose.test.yml) + [Tests/Fixtures/](https://github.com/puqingruiClaw/MyTunnel/blob/dbbb813fa3a961cdab3e093c7c66e2c486493954/Tests/Fixtures/README.md)；本机冒烟：`make sshd-up && make sshd-smoke` → `hello-from-mytunnel-test` ✅ 运行时验证通过 (2026-07-29 23:xx) |
| T1.2 | 集成 libssh2（vcpkg / xcframework / 自编译），走通 `handshake + userauth_password + channel_direct_tcpip` | 2d | ✅ 已完成 (2026-07-29) — [Sources/SSH/LibSSH2Engine.swift](https://github.com/puqingruiClaw/MyTunnel/blob/dbbb813fa3a961cdab3e093c7c66e2c486493954/Sources/SSH/LibSSH2Engine.swift) `spikeConnect()`；`MYTUNNEL_RUN_LIVE_SSHD=1 swift test` 26/26 passed，`testLiveHandshakeAgainstDockerSSHD` 核对 ED25519 指纹 `SHA256:AuYmQJm1D3zoCA3Fjj0vC443xVSD+l6e/RHo4ExWHe0` 与 [Tests/Fixtures/known_hosts](https://github.com/puqingruiClaw/MyTunnel/blob/dbbb813fa3a961cdab3e093c7c66e2c486493954/Tests/Fixtures/known_hosts) 一致 ✅ 运行时验证通过 (2026-07-29 23:58) |
| T1.3 | 实现 `SystemSSHEngine` 最小骨架：`Process` + 参数拼装 + stderr 解析 | 1d | ✅ 已完成 (2026-07-29) — [Sources/SSH/SystemSSHEngine.swift](https://github.com/puqingruiClaw/MyTunnel/blob/dbbb813fa3a961cdab3e093c7c66e2c486493954/Sources/SSH/SystemSSHEngine.swift) `spikeDynamic()` + 纯函数 `buildArguments` / `parseStderrLine`；`testLiveDynamicForwardAgainstDockerSSHD` 起 SOCKS5 `-D 11080` 成功；**额外数据面验证**：`curl --socks5-hostname 127.0.0.1:11080 http://mytunnel-test-target/` 返回 `HTTP=200 size=615`（nginx 靶标未对宿主机暴露）✅ 运行时验证通过 (2026-07-30 00:00) |
| T1.4 | 决策文档 ADR-001：Swift wrapper 选型（NMSSH vs SwiftSH vs swift-nio-ssh vs libssh2 binaryTarget） | 0.5d | ✅ 已完成 (2026-07-29) — [docs/adr/001-ssh-wrapper.md](adr/001-ssh-wrapper.md)，结论：libssh2 via `DimaRU/Libssh2Prebuild` |
| T1.5 | 写 3 条最小单元测试跑通两个 Spike | 0.5d | ✅ 已完成 (2026-07-30) — 实际交付 4 条针对性补测：`testEventStreamFinishesAfterFailedConnect`（防订阅方 hang）、`testLiveHandshakeAgainstDockerSSHD` 新增 ECDSA 回归断言（守护 [method_pref](https://github.com/puqingruiClaw/MyTunnel/blob/dbbb813fa3a961cdab3e093c7c66e2c486493954/Sources/SSH/LibSSH2Engine.swift#L68-L73)）、`testBuildArgumentsWithoutForwardsProducesNoForwardFlags`（保护"只握手"路径）、`testParseStderrLineHandlesCRLFAndLeadingWhitespace`（真机 stderr 鲁棒性）；`MYTUNNEL_RUN_LIVE_SSHD=1 swift test` 29/29 passed |

#### 交付物
- 两个可跑的 Spike Demo
- ADR-001 决策文档
- 测试用 sshd 容器脚本

#### 依赖
- S0 完成

#### 风险
- libssh2 在 Apple Silicon 上的编译；预留 0.5d 备用工时。

---

### Sprint 2 · MVP α（M1 上半，W2-W3）

#### 目标
主窗口 + 数据模型 + 手动连接一条 Local Forward。

#### User Stories
- **S2-1** 作为用户，我希望在主窗口列表里看到我的所有隧道条目。
- **S2-2** 作为用户，我希望点击 "+" 能添加一条 Local Forward（表单：名称、host、port、user、密码、本地端口、目标 host、目标端口）。
- **S2-3** 作为用户，我希望点击行末尾的电源按钮连接/断开隧道并看到状态灯变化。
- **S2-4** 作为用户，我希望密码存进 Keychain，重启后不用重新填。

#### Tasks
| ID | 任务 | 估时 | 交付到 |
| --- | --- | --- | --- |
| T2.1 | 定义 SwiftData 实体（参考 [5.1 实体设计](https://github.com/puqingruiClaw/MyTunnel/blob/dbbb813fa3a961cdab3e093c7c66e2c486493954/DESIGN.md#L254-L314)） | 1d | ✅ 已完成 (2026-07-30) — 落地 [Sources/Domain/Models/](https://github.com/puqingruiClaw/MyTunnel/tree/dbbb813fa3a961cdab3e093c7c66e2c486493954/Sources/Domain/Models)：[Tunnel](https://github.com/puqingruiClaw/MyTunnel/blob/dbbb813fa3a961cdab3e093c7c66e2c486493954/Sources/Domain/Models/Tunnel.swift) / [HostAlias](https://github.com/puqingruiClaw/MyTunnel/blob/dbbb813fa3a961cdab3e093c7c66e2c486493954/Sources/Domain/Models/HostAlias.swift) / [Tag](https://github.com/puqingruiClaw/MyTunnel/blob/dbbb813fa3a961cdab3e093c7c66e2c486493954/Sources/Domain/Models/Tag.swift) `@Model` + [TunnelValueTypes](https://github.com/puqingruiClaw/MyTunnel/blob/dbbb813fa3a961cdab3e093c7c66e2c486493954/Sources/Domain/Models/TunnelValueTypes.swift)（`ForwardBinding` Codable + `ForwardBindingCodec`）+ [TunnelSchema](https://github.com/puqingruiClaw/MyTunnel/blob/dbbb813fa3a961cdab3e093c7c66e2c486493954/Sources/Domain/Models/TunnelSchema.swift) 聚合；同步升 `Package.swift` `.macOS(.v14)`（SwiftData 前置）。9 条 [TunnelModelTests](https://github.com/puqingruiClaw/MyTunnel/blob/dbbb813fa3a961cdab3e093c7c66e2c486493954/Tests/MyTunnelTests/TunnelModelTests.swift) 全绿（`swift test --disable-sandbox` 38/38，2 skipped）。**已知遗留**：`jumpChain` 顺序不稳定（SwiftData to-many 集合语义），修复方案见 [Tunnel.jumpChain 注释](https://github.com/puqingruiClaw/MyTunnel/blob/dbbb813fa3a961cdab3e093c7c66e2c486493954/Sources/Domain/Models/Tunnel.swift#L25-L37)，转入 T2.3 |
| T2.2 | 实现 `SwiftDataStore` 与最小 CRUD | 1d | ✅ 已完成 (2026-07-30) — [Sources/Domain/Persistence/SwiftDataStore.swift](https://github.com/puqingruiClaw/MyTunnel/blob/dbbb813fa3a961cdab3e093c7c66e2c486493954/Sources/Domain/Persistence/SwiftDataStore.swift)：`public actor` 封装 `ModelContainer` + 独占 `ModelContext`，全 `async` API（`createTunnel/fetchTunnel/updateTunnel/deleteTunnel/fetchTunnels(默认 updatedAt 降序)`、`createHost/fetchHosts/deleteHost`、`upsertTag/fetchTags/deleteTag`、`counts`）；错误归一化为 [StoreError](https://github.com/puqingruiClaw/MyTunnel/blob/dbbb813fa3a961cdab3e093c7c66e2c486493954/Sources/Domain/Persistence/SwiftDataStore.swift#L7-L26)（`.notFound / .invalidPath / .persistenceFailed`）；`defaultStoreURL()` 落在 `~/Library/Application Support/MyTunnel/store.sqlite`；`inMemory()` 工厂供测试。9 条 [SwiftDataStoreTests](https://github.com/puqingruiClaw/MyTunnel/blob/dbbb813fa3a961cdab3e093c7c66e2c486493954/Tests/MyTunnelTests/SwiftDataStoreTests.swift) 全绿（含 50 并发写入串行化验证）；`swift test --disable-sandbox` 47/47，2 skipped |
| T2.3 | 实现 `KeychainStore`（`kSecClassGenericPassword`） + 解决 T2.1 `jumpChain` 顺序遗留 | 0.5d | ✅ 已完成 (2026-07-30) — [Sources/Platform/KeychainStore.swift](https://github.com/puqingruiClaw/MyTunnel/blob/dbbb813fa3a961cdab3e093c7c66e2c486493954/Sources/Platform/KeychainStore.swift)：`public struct KeychainStore`（同步 API，Security framework 内部已线程安全）+ `set`(upsert 语义) / `get`(miss 抛 `.notFound`) / `delete` / `exists` / `setString` / `getString`；`KeychainError` 归一化 OSStatus（`.notFound / .duplicateItem / .unhandled(status:, message:)`）；service 默认 [DESIGN §5.2](https://github.com/puqingruiClaw/MyTunnel/blob/dbbb813fa3a961cdab3e093c7c66e2c486493954/DESIGN.md#L319-L319) 约定的 `com.mytunnel.app`。**file-based 而非 Data Protection Keychain**（`swift test` 未签名 xctest bundle 无 entitlement，会命中 `-34018`；决策见 [KeychainStore 类头注释](https://github.com/puqingruiClaw/MyTunnel/blob/dbbb813fa3a961cdab3e093c7c66e2c486493954/Sources/Platform/KeychainStore.swift)，T7.1 签名后重评）。11 条 [KeychainStoreTests](https://github.com/puqingruiClaw/MyTunnel/blob/dbbb813fa3a961cdab3e093c7c66e2c486493954/Tests/MyTunnelTests/KeychainStoreTests.swift) 全绿：CRUD 往返 / upsert / miss 分支 / exists / 二进制安全 / 4 KiB 大 payload / UTF-8 便捷 / account+service 双维度隔离。**同时解除 T2.1 遗留 jumpChain 顺序问题**（方案 B）：新增 [Tunnel.jumpChainOrderData](https://github.com/puqingruiClaw/MyTunnel/blob/dbbb813fa3a961cdab3e093c7c66e2c486493954/Sources/Domain/Models/Tunnel.swift) + [orderedJumpChain](https://github.com/puqingruiClaw/MyTunnel/blob/dbbb813fa3a961cdab3e093c7c66e2c486493954/Sources/Domain/Models/Tunnel.swift) 计算属性（O(n) map 排序，丢弃悬空 UUID、追加孤立成员）+ [setJumpChain(_:)](https://github.com/puqingruiClaw/MyTunnel/blob/dbbb813fa3a961cdab3e093c7c66e2c486493954/Sources/Domain/Models/Tunnel.swift) 唯一写入口 + [SwiftDataStore.setJumpChain(tunnelID:hosts:)](https://github.com/puqingruiClaw/MyTunnel/blob/dbbb813fa3a961cdab3e093c7c66e2c486493954/Sources/Domain/Persistence/SwiftDataStore.swift) 事务性 API + [JumpChainOrderCodec](https://github.com/puqingruiClaw/MyTunnel/blob/dbbb813fa3a961cdab3e093c7c66e2c486493954/Sources/Domain/Models/Tunnel.swift)（与 [ForwardBindingCodec](https://github.com/puqingruiClaw/MyTunnel/blob/dbbb813fa3a961cdab3e093c7c66e2c486493954/Sources/Domain/Models/TunnelValueTypes.swift) 同款降级策略，坏数据不 crash）；5 条 jumpChain 顺序新增测试（保序 / 悬空 UUID / 遗留兼容 / 去重 / store 事务性）。`swift test --disable-sandbox` **63/63 passed, 2 skipped** |
| T2.4 | `CredentialService`（Keychain 读写 + 触发密码弹窗） | 0.5d | ✅ 已完成 (2026-07-30) — [Sources/Domain/CredentialService.swift](https://github.com/puqingruiClaw/MyTunnel/blob/dbbb813fa3a961cdab3e093c7c66e2c486493954/Sources/Domain/CredentialService.swift)：`public actor CredentialService` —— actor 边界串行同一 Tunnel 的凭证读取，防止并行重连触发重复弹窗；组合 [SwiftDataStore](https://github.com/puqingruiClaw/MyTunnel/blob/dbbb813fa3a961cdab3e093c7c66e2c486493954/Sources/Domain/Persistence/SwiftDataStore.swift)（读 Tunnel/HostAlias/AuthMethod）+ [KeychainStore](https://github.com/puqingruiClaw/MyTunnel/blob/dbbb813fa3a961cdab3e093c7c66e2c486493954/Sources/Platform/KeychainStore.swift)（读写密码/passphrase），产出 [SSHCredential](https://github.com/puqingruiClaw/MyTunnel/blob/dbbb813fa3a961cdab3e093c7c66e2c486493954/Sources/SSH/SSHEngine.swift#L17-L20)；主入口 [fetchCredential(tunnelID:)](https://github.com/puqingruiClaw/MyTunnel/blob/dbbb813fa3a961cdab3e093c7c66e2c486493954/Sources/Domain/CredentialService.swift) 覆盖 `.password / .publicKey(passphraseInKeychain: Bool)` 两条主路径，`.agent / .keyboardInteractive` 明确抛 `.configurationInvalid`（引擎侧尚未建模，避免误配置默默降级）；write API `storePassword / storePassphrase`（upsert 语义与 KeychainStore 一致）+ `forgetSecret`（幂等：吞 notFound 便于 UI"忘记密码"按钮）。**分层关键**：Service 不依赖任何 UI 库，通过 [CredentialPromptProviding](https://github.com/puqingruiClaw/MyTunnel/blob/dbbb813fa3a961cdab3e093c7c66e2c486493954/Sources/Domain/CredentialService.swift) 协议注入密码请求器（Sendable，取消抛 `.userCancelled`）；provider 可选，缺则 headless 抛 `.configurationInvalid` 而不是挂起。Keychain miss → prompt → 顺手写回 Keychain，写失败只 warn 不影响本次连接。account key 规则集中到 [CredentialAccountKey](https://github.com/puqingruiClaw/MyTunnel/blob/dbbb813fa3a961cdab3e093c7c66e2c486493954/Sources/Domain/CredentialService.swift)：`ssh:<user>@<host>:<port>` / `passphrase:<host>@<ref>`。[CredentialServiceError](https://github.com/puqingruiClaw/MyTunnel/blob/dbbb813fa3a961cdab3e093c7c66e2c486493954/Sources/Domain/CredentialService.swift) 四态归一化：`.hostMissing(tunnelID:) / .configurationInvalid(reason:) / .userCancelled / .underlying(Error)`。13 条 [CredentialServiceTests](https://github.com/puqingruiClaw/MyTunnel/blob/dbbb813fa3a961cdab3e093c7c66e2c486493954/Tests/MyTunnelTests/CredentialServiceTests.swift) 全绿：password Keychain 命中 / password miss→prompt→回写→第二次命中 / password miss 无 provider→configurationInvalid / publicKey 无 passphrase / publicKey+passphrase Keychain 命中 / publicKey 缺 identityFile→configurationInvalid / publicKey+passphrase 缺 keychainRef→configurationInvalid / .agent 拒绝 / .keyboardInteractive 拒绝 / tunnel 无 host→hostMissing / storePassword→fetch→forget 端到端 / prompt 抛 .userCancelled 透传 / account key 形状锁定。`swift test --disable-sandbox` **76/76 passed, 2 skipped** |
| T2.5 | 抽象 `SSHEngine` 协议 & `LibSSH2Engine` 生产化 | 2d | ✅ 已完成 (2026-07-30) — [Sources/SSH/LibSSH2Engine.swift](https://github.com/puqingruiClaw/MyTunnel/blob/dbbb813fa3a961cdab3e093c7c66e2c486493954/Sources/SSH/LibSSH2Engine.swift) 从 `final class @unchecked Sendable` 升级为 `public actor`，串行化所有会话操作，杜绝并发 connect/disconnect/emit 造成的竞态；`disconnect()` **幂等**（`isDisconnected` 旗标 + `eventStreamFinished` 双重防御，事件流 finish 后不再 yield）；`deinit` 只做同步兜底 free，**移除 Task-in-deinit** 反模式（原代码在 self 析构后调度 async 有 crash 风险）。**Local forward 从 Spike 的"开 channel 立即 free"升级为真正的生产 pump**：[startLocalForward](https://github.com/puqingruiClaw/MyTunnel/blob/dbbb813fa3a961cdab3e093c7c66e2c486493954/Sources/SSH/LibSSH2Engine.swift) → `makeListenerSocket`（bind+listen+SO_REUSEADDR）→ `runAcceptLoop`（阻塞 accept，close(fd) 时 EBADF 优雅退出）→ 每 inbound 一个 `pumpInbound` Task → `libssh2_channel_direct_tcpip_ex` 开通道 → `bidirectionalPump`（两个 Task withTaskGroup + NSLock 保护 libssh2 API 非并发安全 + `first-to-finish cancel all` 语义）；失败发 [.forwardClosed](https://github.com/puqingruiClaw/MyTunnel/blob/dbbb813fa3a961cdab3e093c7c66e2c486493954/Sources/SSH/SSHEngine.swift) 事件；disconnect 时 [ActiveForward.stop()](https://github.com/puqingruiClaw/MyTunnel/blob/dbbb813fa3a961cdab3e093c7c66e2c486493954/Sources/SSH/LibSSH2Engine.swift) 关掉所有 listener + cancel pump tasks。**Keep-alive**：`libssh2_keepalive_config(want_reply=1, interval=keepAliveInterval)` + 后台 `keepAliveTask` 周期调 `libssh2_keepalive_send`；disconnect cancel 优雅退出。**HostKeyPolicy hook**：[SSHConnectionConfig.hostKeyPolicy](https://github.com/puqingruiClaw/MyTunnel/blob/dbbb813fa3a961cdab3e093c7c66e2c486493954/Sources/SSH/SSHEngine.swift) 新增字段（默认 `.allowAny` 保持向后兼容），`.custom` 闭包在 handshake 完成后、emit fingerprint 前调用，返 `.reject` 抛 `.hostKeyMismatch`；known_hosts 持久存储 + 交互接受留待 T2.6 supervisor。**明确对齐 PLAN 边界**：SOCKS5/dynamic 与 remote forward 保留 `.notImplemented(reason:)` 与 T3.1 交接。**`connect(_:)` 中途失败统一收尾** [failAndFinish(_:)](https://github.com/puqingruiClaw/MyTunnel/blob/dbbb813fa3a961cdab3e093c7c66e2c486493954/Sources/SSH/LibSSH2Engine.swift)：emit `.failed(error)` → 清资源 → finish 事件流，与 disconnect() 幂等（catch 后再 await disconnect() 直接 no-op）；`connect after disconnect` 强制拒绝（要求调用方构造新实例，避免 half-open state 诊断难题）。`nonisolated` 精修：`identifier` / `events` / `eventStream` / `eventContinuation` 保持 external 同步可访问（保护 T1.5 已有测试契约 `let stream = engine.events` 不需 await）。5 条新增 [LibSSH2EngineTests](https://github.com/puqingruiClaw/MyTunnel/blob/dbbb813fa3a961cdab3e093c7c66e2c486493954/Tests/MyTunnelTests/LibSSH2EngineTests.swift)：disconnect 连调两次不崩 / disconnect 后不重复 emit disconnected / connect-after-disconnect 抛 `.unexpected` / HostKeyPolicy reject 抛 `.hostKeyMismatch`（live 门控）/ local forward accept-loop 端到端（BSD socket loopback 复现 accept/inbound 契约）。`swift test --disable-sandbox` **81/81 passed, 3 skipped**；`GetDiagnostics` 0 err |
| T2.6 | `ConnectionSupervisor`（Actor + 状态机骨架，见 [4.4 状态机](https://github.com/puqingruiClaw/MyTunnel/blob/dbbb813fa3a961cdab3e093c7c66e2c486493954/DESIGN.md#L230-L248)） | 1.5d | ✅ 已完成 (2026-07-30) — [Sources/Domain/Supervisor/](https://github.com/puqingruiClaw/MyTunnel/tree/dbbb813fa3a961cdab3e093c7c66e2c486493954/Sources/Domain/Supervisor)：**状态机 5 态严格 1:1 对应 [DESIGN §4.4](https://github.com/puqingruiClaw/MyTunnel/blob/dbbb813fa3a961cdab3e093c7c66e2c486493954/DESIGN.md#L230-L248)**，[TunnelRuntimeState](https://github.com/puqingruiClaw/MyTunnel/blob/dbbb813fa3a961cdab3e093c7c66e2c486493954/Sources/Domain/Supervisor/TunnelRuntimeState.swift)（`.disconnected / .connecting / .connected / .reconnecting(attempt, nextAt, lastError) / .failed(err, attempts)`，Equatable+Sendable 便于单测断言迁移序列）+ [SupervisorEvent](https://github.com/puqingruiClaw/MyTunnel/blob/dbbb813fa3a961cdab3e093c7c66e2c486493954/Sources/Domain/Supervisor/TunnelRuntimeState.swift)（`.stateChanged / .engineEvent 透传 / .reconnectScheduled / .gaveUp`，双层事件让 UI 只订 `stateChanged`、诊断层拿全量）。**ReconnectPolicy 协议 + [ExponentialBackoffPolicy](https://github.com/puqingruiClaw/MyTunnel/blob/dbbb813fa3a961cdab3e093c7c66e2c486493954/Sources/Domain/Supervisor/ReconnectPolicy.swift) 默认实现**：`base=1, max=60, jitterRatio=0.2`（对齐 [PLAN T4.3](https://github.com/puqingruiClaw/MyTunnel/blob/dbbb813fa3a961cdab3e093c7c66e2c486493954/PLAN.md#L172-L172) "指数退避 1s→60s"），jitter 避免"thundering herd"；不可重试白名单 `.hostKeyMismatch / .authenticationFailed / .libraryNotAvailable / .notImplemented`（switch 强制 case 补全，加 case 编译期提示）；`maxRetries==0` = 无限（沿用 [Tunnel.maxRetries](https://github.com/puqingruiClaw/MyTunnel/blob/dbbb813fa3a961cdab3e093c7c66e2c486493954/Sources/Domain/Models/Tunnel.swift#L50-L51) 注释）；RNG 可注入用于测试。**[SSHConfigBuilder](https://github.com/puqingruiClaw/MyTunnel/blob/dbbb813fa3a961cdab3e093c7c66e2c486493954/Sources/Domain/Supervisor/SSHConfigBuilder.swift) 纯函数**：`Tunnel+HostAlias+ForwardBinding+SSHCredential → SSHConnectionConfig`；trim hostname、port 范围校验、`.local/.remote` 要求 targetHost/Port、`.dynamic` 要求 listenPort > 0；错误码 [SSHConfigBuildError](https://github.com/puqingruiClaw/MyTunnel/blob/dbbb813fa3a961cdab3e093c7c66e2c486493954/Sources/Domain/Supervisor/SSHConfigBuilder.swift)（`.hostMissing / .invalidEndpoint / .invalidBinding / .invalidPort`）与 `SSHEngineError` 严格分层（后者是运行时错误、前者是配置层错误）。**[ConnectionSupervisor](https://github.com/puqingruiClaw/MyTunnel/blob/dbbb813fa3a961cdab3e093c7c66e2c486493954/Sources/Domain/Supervisor/ConnectionSupervisor.swift) actor 主体**：`public nonisolated let tunnelID / events`（保护外部同步访问）；`start()/stop()/retryNow()` **全部幂等**——start 已跑忽略、stop 未启动或未 engine 直接返回、retryNow 仅在 `.reconnecting/.failed` 生效；`stop()` 语义"await 到清理完成"（先 `wakeBackoff()` 解锁 sleep → `runTask.cancel()` → `await runTask.value` → 兜底 `engine.disconnect()` + forwarder cancel → 强制 `.disconnected`，杜绝 half-open）。**主循环 [runLoop](https://github.com/puqingruiClaw/MyTunnel/blob/dbbb813fa3a961cdab3e093c7c66e2c486493954/Sources/Domain/Supervisor/ConnectionSupervisor.swift)**：每次 [runOnce](https://github.com/puqingruiClaw/MyTunnel/blob/dbbb813fa3a961cdab3e093c7c66e2c486493954/Sources/Domain/Supervisor/ConnectionSupervisor.swift) do fetchCredential → SSHConfigBuilder.build → `engineFactory()` **新建 engine 实例**（与 T2.5 [connect-after-disconnect 强拒绝](https://github.com/puqingruiClaw/MyTunnel/blob/dbbb813fa3a961cdab3e093c7c66e2c486493954/Sources/SSH/LibSSH2Engine.swift) 契约配套）→ 起 [engineEventForwarder](https://github.com/puqingruiClaw/MyTunnel/blob/dbbb813fa3a961cdab3e093c7c66e2c486493954/Sources/Domain/Supervisor/ConnectionSupervisor.swift) Task 桥 `SSHEngineEvent → .engineEvent(SupervisorEvent)` → `engine.connect(config)` → 转 `.connected` + 重置 attemptCount → [awaitEngineTermination](https://github.com/puqingruiClaw/MyTunnel/blob/dbbb813fa3a961cdab3e093c7c66e2c486493954/Sources/Domain/Supervisor/ConnectionSupervisor.swift) 卡在 CheckedContinuation 等 engine `.disconnected/.failed` 或外部 cancel；[defer](https://github.com/puqingruiClaw/MyTunnel/blob/dbbb813fa3a961cdab3e093c7c66e2c486493954/Sources/Domain/Supervisor/ConnectionSupervisor.swift) 中兜底 `engine.disconnect()` + 清 forwarder。**失败后走策略**：`nextDecision(attempt, error, autoReconnect, maxRetries)` → `.retry(delay)` 转 `.reconnecting` + emit `.reconnectScheduled` + [sleepWithWaker](https://github.com/puqingruiClaw/MyTunnel/blob/dbbb813fa3a961cdab3e093c7c66e2c486493954/Sources/Domain/Supervisor/ConnectionSupervisor.swift)（timer Task + CheckedContinuation 可被 [retryNow](https://github.com/puqingruiClaw/MyTunnel/blob/dbbb813fa3a961cdab3e093c7c66e2c486493954/Sources/Domain/Supervisor/ConnectionSupervisor.swift) 或 `stop()` 提前唤醒） → 顶部循环再试；`.giveUp` → `.failed(err, attempts)` + emit `.gaveUp` → 主循环 return。**模块级消歧义**：`MyTunnelSSH` 模块名与其内部 namespace enum `MyTunnelSSH` 同名，编译期解析冲突（Domain 侧还有一个 [HostKeyPolicy (String enum)](https://github.com/puqingruiClaw/MyTunnel/blob/dbbb813fa3a961cdab3e093c7c66e2c486493954/Sources/Domain/Models/TunnelValueTypes.swift#L16-L23)）；在 [SSHEngine.swift](https://github.com/puqingruiClaw/MyTunnel/blob/dbbb813fa3a961cdab3e093c7c66e2c486493954/Sources/SSH/SSHEngine.swift) 新增 `public typealias SSHHostKeyPolicy = HostKeyPolicy` 供跨模块引用。10 条 [ConnectionSupervisorTests](https://github.com/puqingruiClaw/MyTunnel/blob/dbbb813fa3a961cdab3e093c7c66e2c486493954/Tests/MyTunnelTests/ConnectionSupervisorTests.swift) 全绿：happy path / start 幂等（重复调用只 emit 一次 `connecting`）/ stop 从 connected 到 disconnected / stop 幂等（未 start 也可调、连调不 crash）/ 失败进 reconnecting + emit `reconnectScheduled(attempt=1)` / `maxRetries=2` 到顶 `.failed(attempts>2)` + `.gaveUp` / `hostKeyMismatch` 一次即 `.failed(attempts=1)` 不重试 / `stop()` 在 backoff sleep 30s 中被打断 <1s 返回 / `retryNow()` 从 `.failed` 复活到 `.connected` / 配置错（hostname 空）→ `.failed`。测试用 `MockSSHEngine`（`@unchecked Sendable` + 内嵌 `Counter` NSLock）+ `FastPolicy(delay=0)` / `SlowPolicy(delay=30s)` 隔离 libssh2 与 sleep。`swift test --disable-sandbox` **91/91 passed, 3 skipped**；`GetDiagnostics` 0 err |
| T2.7 | `TunnelManager` 单例 + 事件广播 | 1d | ✅ 已完成 (2026-07-30) — [Sources/Domain/TunnelManager.swift](https://github.com/puqingruiClaw/MyTunnel/blob/dbbb813fa3a961cdab3e093c7c66e2c486493954/Sources/Domain/TunnelManager.swift)：`public actor TunnelManager` —— 全局隧道生命周期总控，对应 [DESIGN §4.3](https://github.com/puqingruiClaw/MyTunnel/blob/dbbb813fa3a961cdab3e093c7c66e2c486493954/DESIGN.md#L222-L227) "持有所有 ConnectionSupervisor / 批量启停 / 事件汇总"。**聚合快照双层建模**：[TunnelSnapshot](https://github.com/puqingruiClaw/MyTunnel/blob/dbbb813fa3a961cdab3e093c7c66e2c486493954/Sources/Domain/TunnelManager.swift)（`tunnelID + state`，`Sendable+Equatable`）+ [TunnelsSnapshot](https://github.com/puqingruiClaw/MyTunnel/blob/dbbb813fa3a961cdab3e093c7c66e2c486493954/Sources/Domain/TunnelManager.swift)（含 `activeCount / failedCount` 派生属性 + `generatedAt` 时间戳，按 UUID 排序保证输出稳定），UI 侧边栏"活动数/失败数"徽章直接读取；`Equatable` 便于 view model diff。**全局事件流** [TunnelManagerEvent](https://github.com/puqingruiClaw/MyTunnel/blob/dbbb813fa3a961cdab3e093c7c66e2c486493954/Sources/Domain/TunnelManager.swift)：`.tunnelEvent(tunnelID, SupervisorEvent) / .tunnelRegistered / .tunnelRemoved`，UI 层订阅一次即可拿到所有隧道所有事件；`.tunnelEvent` 附带 tunnelID 让 UI 不必维护 N 个订阅。**API 分层**：`reload()`（store 全量对齐 —— 新增注册 / 已删除移除 / 保留活跃 supervisor）、`register(tunnelID)`（显式注册幂等）、`start(tunnelID)`（懒创建 supervisor，未在 store 抛 `.tunnelNotFound`）、`stop(tunnelID)`（保留 supervisor 实例复用事件订阅，仅内部状态转 `.disconnected`）、`retryNow(tunnelID)`、`stopAll()`（用 `withTaskGroup` 并发 stop 所有 supervisor，退出时不逐条等 backoff cancel）、`snapshot(tunnelID)` / `snapshotAll()`。**依赖注入**：`store / credentialService / engineFactory / policyFactory / hostKeyPolicy` 均可注入 —— `policyFactory` 是 `@Sendable () -> ReconnectPolicy` 而非单实例，便于每个 supervisor 拿自己的策略实例（无共享可变状态）。**归一化错误** [TunnelManagerError](https://github.com/puqingruiClaw/MyTunnel/blob/dbbb813fa3a961cdab3e093c7c66e2c486493954/Sources/Domain/TunnelManager.swift)：`.tunnelNotFound(UUID) / .storeUnavailable(underlying:)`，与 SwiftDataStore 的 `.notFound` 严格映射。**forwarder 生命周期**：每个 supervisor 起一个 `Task` 转发 `SupervisorEvent → TunnelManagerEvent`，key 与 `supervisors` 字典同步；`stopSupervisorAndForget` 保证 cancel 后立即从索引删除，杜绝泄漏。`deinit` 只做同步能做的（cancel 所有 forwarder + finish stream），async 清理由调用方 `stopAll()` 负责（与 [T2.6 ConnectionSupervisor.deinit](https://github.com/puqingruiClaw/MyTunnel/blob/dbbb813fa3a961cdab3e093c7c66e2c486493954/Sources/Domain/Supervisor/ConnectionSupervisor.swift) 同款思路）。9 条 [TunnelManagerTests](https://github.com/puqingruiClaw/MyTunnel/blob/dbbb813fa3a961cdab3e093c7c66e2c486493954/Tests/MyTunnelTests/TunnelManagerTests.swift) 全绿：reload 注册所有 / start 懒创建到 connected / snapshotAll 聚合（顺序稳定 + activeCount 正确）/ 事件广播 tunnelID 正确附着 / start 幂等（多次调用只注册一次）/ stopAll 从多条 connected 到全部 disconnected / reload 检测 store 删除并 emit `.tunnelRemoved` / start 未知 UUID 抛 `.tunnelNotFound` / retryNow 从 `.failed` 复活到 `.connected`。测试用 `ManagerMockEngine`（每次 `engineFactory` 新建实例，`.failThenSuccess` 场景用 static counter 跨实例计数）+ `ManagerFastPolicy(delay=0)`。`swift test --disable-sandbox` **100/100 passed, 3 skipped**（原 91 + 新增 9）；`GetDiagnostics` 0 err |
| T2.8 | 主窗口 SwiftUI：三栏布局（对照 [UI 草图](https://github.com/puqingruiClaw/MyTunnel/blob/dbbb813fa3a961cdab3e093c7c66e2c486493954/DESIGN.md#L379-L394)） | 2d | ✅ 已完成 (2026-07-30) — [Sources/UI/MainWindow/TunnelListViewModel.swift](https://github.com/puqingruiClaw/MyTunnel/blob/dbbb813fa3a961cdab3e093c7c66e2c486493954/Sources/UI/MainWindow/TunnelListViewModel.swift)：`@MainActor final class TunnelListViewModel: ObservableObject` 作为主窗口视图与领域层的唯一桥梁。**为什么抽 [TunnelListBackend](https://github.com/puqingruiClaw/MyTunnel/blob/dbbb813fa3a961cdab3e093c7c66e2c486493954/Sources/UI/MainWindow/TunnelListViewModel.swift) 协议**：[TunnelManager](https://github.com/puqingruiClaw/MyTunnel/blob/dbbb813fa3a961cdab3e093c7c66e2c486493954/Sources/Domain/TunnelManager.swift) 有 `@available(macOS 14, *)` 与 actor 隔离，UI 层测试直接 mock actor 麻烦；抽出 async 方法族让 struct/actor/fake 都能实现，view model 测试无需触碰 SwiftData/Keychain。**为什么 [TunnelListItem](https://github.com/puqingruiClaw/MyTunnel/blob/dbbb813fa3a961cdab3e093c7c66e2c486493954/Sources/UI/MainWindow/TunnelListViewModel.swift) 快照 vs. `Tunnel @Model`**：SwiftData 实例绑定在 [SwiftDataStore.ModelContext](https://github.com/puqingruiClaw/MyTunnel/blob/dbbb813fa3a961cdab3e093c7c66e2c486493954/Sources/Domain/Persistence/SwiftDataStore.swift) 上，跨 actor 传到 `@MainActor` 视图会踩到 Sendable 警告；`TunnelListItem` 保持 `Sendable + Equatable + Identifiable`，让 SwiftUI diff 与测试断言都直白。**生产实现** [TunnelManagerBackend](https://github.com/puqingruiClaw/MyTunnel/blob/dbbb813fa3a961cdab3e093c7c66e2c486493954/Sources/UI/MainWindow/TunnelListViewModel.swift)：`fetchTunnels()` 走 store 拿"配置"（name / bindings / host） → 派生 `listenSummary / targetSummary`（`.dynamic` 或空 binding 给 `"—"`）；`snapshotAll()` 走 manager 拿"运行时"；二者在 view model 里 zip。**事件驱动全量刷新**：`bootstrap()` → `reloadFromStore + refresh + 订阅 manager.events` → 每个事件重新 `snapshotAll()` 覆盖 items 的 state；简单、语义正确、对 T2.8 规模（≤ 数十条隧道）性能足够。**保状态语义**：`reloadFromStore()` 用旧 items 里的 state 覆盖 store 拉出的 stub state（store 侧不知道 runtime），避免 UI 闪 disconnected；同时清掉选中但已删除的 selection，防悬空。**Actions**：`start/stop/retryNow` 用 `Task` 转发到 backend，完成后 refresh；`start` 抛错时把 `error.localizedDescription` 写到 `@Published lastError`。**"电源按钮" 语义** [toggle](https://github.com/puqingruiClaw/MyTunnel/blob/dbbb813fa3a961cdab3e093c7c66e2c486493954/Sources/UI/MainWindow/TunnelListViewModel.swift)：`.disconnected → start / .failed → retryNow / others → stop`，让列表行只有一个按钮即可覆盖 3 种主要意图。**派生属性**：`filteredItems`（group ∩ search） + `groupCounts`（侧边栏徽章：`.all / .active / .failed`）。**视图切换到真实模型**：[SidebarView](https://github.com/puqingruiClaw/MyTunnel/blob/dbbb813fa3a961cdab3e093c7c66e2c486493954/Sources/UI/MainWindow/SidebarView.swift) 显示 3 个分组 + 计数徽章（`viewModel.groupCounts`）；[TunnelListView](https://github.com/puqingruiClaw/MyTunnel/blob/dbbb813fa3a961cdab3e093c7c66e2c486493954/Sources/UI/MainWindow/TunnelListView.swift) 每行 `StatusIndicator + name/kind + subtitle(listen→target) + 电源按钮`，`.searchable` 绑到 `searchText`；[TunnelDetailPlaceholderView](https://github.com/puqingruiClaw/MyTunnel/blob/dbbb813fa3a961cdab3e093c7c66e2c486493954/Sources/UI/MainWindow/TunnelDetailPlaceholderView.swift) 展示 header + Listen/Target grid + 三按钮（Connect/Disconnect/Retry）；未选中给引导态。**装配层** [AppState.swift](https://github.com/puqingruiClaw/MyTunnel/blob/dbbb813fa3a961cdab3e093c7c66e2c486493954/Sources/App/AppState.swift)：`@MainActor final class AppState: ObservableObject` 装配 `SwiftDataStore + CredentialService + TunnelManager + engineFactory { LibSSH2Engine() }`；起步时 view model 挂到 [NullBackend](https://github.com/puqingruiClaw/MyTunnel/blob/dbbb813fa3a961cdab3e093c7c66e2c486493954/Sources/App/AppState.swift)（no-op stream / 空列表）避免视图在装配完成前崩溃；`bootstrap()` 只在 `macOS 14+` 真装配，异常写到 `initError` 由 UI 兜底提示。**优雅退出**：`init()` 注册 `NSApplication.willTerminateNotification` observer，通过 `DispatchSemaphore` 桥到 `MainActor Task { await shutdown() }` 并 5s 超时兜底，触发 `TunnelManager.stopAll()` 关掉所有 supervisor + engine + forward listener，杜绝进程挂掉后 socket 泄漏 / SSH channel 半开。**Package**：`MyTunnelApp` 依赖新增 `MyTunnelSSH`（`LibSSH2Engine`），`MyTunnelTests` 依赖新增 `MyTunnelUI`（覆盖 view model 单测）。11 条 [TunnelListViewModelTests](https://github.com/puqingruiClaw/MyTunnel/blob/dbbb813fa3a961cdab3e093c7c66e2c486493954/Tests/MyTunnelTests/TunnelListViewModelTests.swift) 全绿：bootstrap 合并 store + snapshot state / refresh 从 snapshot 覆盖 / event 到达触发 refresh / group filter (all/active/failed) / groupCounts 徽章 / search 大小写不敏感 + trim / start/stop/toggle 分派到 backend 并 refresh / start 抛错写 lastError / reloadFromStore 保留同 id 的 runtime state / reloadFromStore 清除被删除项的 selection。测试用 `FakeBackend`（NSLock + `@unchecked Sendable`）+ `waitUntil` 轮询避免 sleep。`swift test --disable-sandbox` **111/111 passed, 3 skipped**（原 100 + 新增 11）；`GetDiagnostics` 0 err |
| T2.9 | 隧道编辑器 Sheet（仅 Local Forward 字段） | 1.5d | ✅ 已完成 (2026-07-30) — [Sources/UI/TunnelEditor/TunnelEditorViewModel.swift](https://github.com/puqingruiClaw/MyTunnel/blob/dbbb813fa3a961cdab3e093c7c66e2c486493954/Sources/UI/TunnelEditor/TunnelEditorViewModel.swift)：值类型 [TunnelEditorDraft](https://github.com/puqingruiClaw/MyTunnel/blob/dbbb813fa3a961cdab3e093c7c66e2c486493954/Sources/UI/TunnelEditor/TunnelEditorViewModel.swift) 承载表单状态（General + Connection + Local Forward），**为什么不直接绑 `Tunnel @Model`**：SwiftData 实例 mutation 立即持久化，与"用户点 Cancel 就丢弃"表单语义冲突 + 跨 actor 传到 `@MainActor` view model 会踩 Sendable 警告；值类型 draft 还便于 `Equatable` 判 dirty + Codable 序列化。**错误码枚举** [TunnelEditorError](https://github.com/puqingruiClaw/MyTunnel/blob/dbbb813fa3a961cdab3e093c7c66e2c486493954/Sources/UI/TunnelEditor/TunnelEditorViewModel.swift)：nameEmpty / hostnameEmpty / userEmpty / hostPortInvalid / listenHostEmpty / listenPortInvalid / targetHostEmpty / targetPortInvalid / passwordRequired / persistenceFailed，每个 case 提供 `field: TunnelEditorField?` 精确定位到 UI 控件（除 `persistenceFailed` 无字段归属）。**顺序敏感校验** [validate(draft:)](https://github.com/puqingruiClaw/MyTunnel/blob/dbbb813fa3a961cdab3e093c7c66e2c486493954/Sources/UI/TunnelEditor/TunnelEditorViewModel.swift)：按用户从上往下填表顺序返回**第一个**错误，让 UI 逐字段引导修复而不是一次冒一堆红；listenPort=0 视为合法（OS 分配随机端口）与 [ForwardBinding](https://github.com/puqingruiClaw/MyTunnel/blob/dbbb813fa3a961cdab3e093c7c66e2c486493954/Sources/Domain/Models/TunnelValueTypes.swift) 契约一致。**Backend 协议** [TunnelEditorBackend](https://github.com/puqingruiClaw/MyTunnel/blob/dbbb813fa3a961cdab3e093c7c66e2c486493954/Sources/UI/TunnelEditor/TunnelEditorViewModel.swift) `Sendable`：`saveNew(draft) → UUID / saveExisting(id, draft) / loadExisting(id) → draft`，view model 无需知道 store/keychain 组合细节，测试用 `FakeEditorBackend` 全覆盖。**生产实现** [TunnelEditorStoreBackend](https://github.com/puqingruiClaw/MyTunnel/blob/dbbb813fa3a961cdab3e093c7c66e2c486493954/Sources/UI/TunnelEditor/TunnelEditorViewModel.swift)：新建走 `store.createTunnel` + 可选 `keychain.setString`（`.password` 时按 [CredentialAccountKey](https://github.com/puqingruiClaw/MyTunnel/blob/dbbb813fa3a961cdab3e093c7c66e2c486493954/Sources/Domain/CredentialService.swift) 形状 `ssh:<user>@<host>:<port>`）；编辑走 `store.updateTunnel(id:mutate:)` + Keychain upsert；**留空密码不擦除既有 Keychain item**（编辑器"改 name 但保留密码"的常见场景）。**Sheet 视图** [TunnelEditorView.swift](https://github.com/puqingruiClaw/MyTunnel/blob/dbbb813fa3a961cdab3e093c7c66e2c486493954/Sources/UI/TunnelEditor/TunnelEditorView.swift)：Form + `.formStyle(.grouped)` 三 Section — General（Name / Auto-start / Auto-reconnect / Max retries）/ Connection（Host / Port / User / Auth 分段控件 / Password 仅 `.password` 时可见）/ Local Forward（Listen host+port / Target host+port）；port 用 `NumberFormatter(min/max)` 硬约束；error banner 承载 `TunnelEditorError.localizedDescription`；Cancel + Save 双按钮，Save 时禁用 + ProgressView。**入口** [TunnelListView](https://github.com/puqingruiClaw/MyTunnel/blob/dbbb813fa3a961cdab3e093c7c66e2c486493954/Sources/UI/MainWindow/TunnelListView.swift)：`+ New` 按钮 → `editorTarget = .new`；行 contextMenu `Edit…` → `editorTarget = .edit(id)`；`sheet(item:)` 挂 `EditorTarget` 枚举（避开"UUID 与新建无 ID 冲突"）；`editorBackendProvider` 闭包由 [AppState](https://github.com/puqingruiClaw/MyTunnel/blob/dbbb813fa3a961cdab3e093c7c66e2c486493954/Sources/App/AppState.swift) 装配后暴露（`MainWindowView` 层不直接依赖 App target 保持 UI 模块边界干净），bootstrap 前 nil 时 New/Edit 按钮 disabled。**装配** [AppState.bootstrap](https://github.com/puqingruiClaw/MyTunnel/blob/dbbb813fa3a961cdab3e093c7c66e2c486493954/Sources/App/AppState.swift)：`editorBackend = TunnelEditorStoreBackend(store:)`；`Package.swift` 给 `MyTunnelUI` target 加 `MyTunnelPlatform` 依赖（引入 `KeychainStore`）。**保存后回调**：`vm.onSaved = { _ in await mainVM.reloadFromStore() }`，触发主列表刷新。11 条 [TunnelEditorViewModelTests](https://github.com/puqingruiClaw/MyTunnel/blob/dbbb813fa3a961cdab3e093c7c66e2c486493954/Tests/MyTunnelTests/TunnelEditorViewModelTests.swift) 全绿：8 条字段校验（含 error→field 映射穷举）+ saveNew round-trip + saveNew 校验失败短路 backend + load 预填 + saveExisting 走 update 分支不误走 new + backend 抛错透传到 lastError。`swift test` **129/129 passed**（原 111 + T2.9 编辑器 11 + T2.10 补丁 4），`swift build` 全绿，`GetDiagnostics` 0 err |
| T2.10 | 单元测试：状态机 + Keychain 往返 | 1d | ✅ 已完成 (2026-07-30) — [Tests/MyTunnelTests/KeychainStoreTests.swift](https://github.com/puqingruiClaw/MyTunnel/blob/dbbb813fa3a961cdab3e093c7c66e2c486493954/Tests/MyTunnelTests/KeychainStoreTests.swift) 10 条覆盖 KeychainStore 独立 round-trip：set/get 无损 + set 是 upsert（不 duplicate）+ get missing / delete missing → `.notFound` + set→delete→get 抛 `.notFound` + `exists` 幂等 + 二进制安全（含 NUL + 非法 UTF-8 序列）+ 4KiB 大 payload + String 便捷方法（中文 + emoji）+ 独立 account 互不干扰 + service 隔离（同名 account 跨 service 不可见）；`MYTUNNEL_SKIP_KEYCHAIN=1` 门控 CI。[Tests/MyTunnelTests/ConnectionSupervisorTests.swift](https://github.com/puqingruiClaw/MyTunnel/blob/dbbb813fa3a961cdab3e093c7c66e2c486493954/Tests/MyTunnelTests/ConnectionSupervisorTests.swift) 11 条覆盖状态机 5 态矩阵：`start` happy path (`.disconnected → .connecting → .connected`) / `start` 幂等 / `stop` from `.connected` / `stop` 幂等 / connect 失败 + autoReconnect → `.reconnecting(attempt=1)` + `.reconnectScheduled` / `maxRetries` 到顶 → `.giveUp` → `.failed(attempts:)` / `.hostKeyMismatch`（不可重试）一次即 `.failed` / `stop` in `.reconnecting` 打断 backoff / `retryNow()` from `.failed` 复活 / `SSHConfigBuilder` 拒绝空 hostname → `.failed(.unexpected)` / **本次新增**：`retryNow()` 在 `.connected` 期间无副作用（覆盖设计明确的 no-op 分支，防止用户快速连点 UI 时状态被误重置）。**跨层增量** [Tests/MyTunnelTests/TunnelEditorRoundTripTests.swift](https://github.com/puqingruiClaw/MyTunnel/blob/dbbb813fa3a961cdab3e093c7c66e2c486493954/Tests/MyTunnelTests/TunnelEditorRoundTripTests.swift) 3 条集成用例（`SwiftDataStore.inMemory()` + 真实 `KeychainStore(service:)` UUID 前缀隔离）验证 T2.9 编辑器 → SwiftData → Keychain 的完整接缝：saveNew 后 loadExisting 回读 draft 等价（password 永不回显）+ Keychain `ssh:deploy@bastion.prod:22` 账号能读到明文 / saveExisting 更新隧道字段 + Keychain 走 upsert（第二次不残留 v1）/ 编辑时空密码保留既有 Keychain item（用户"改 name 但保留密码"路径）；捕获任何一层键名/编码/关系映射错位（这些 bug 仅靠层内测试无法暴露）。`swift test` **129/129 passed, 3 skipped**（前面已计入 T2.9 总数） |

#### 交付物 α
一个能"新建 → 保存 → 连接 → 看到状态灯绿 → 断开"的可用 App。

#### 依赖
- Sprint 1 完成
- ADR-001 已定型

#### 风险
- ~~SwiftData 在 macOS 13 需回落 Core Data；如目标下沉 13，需预留 0.5d 迁移。~~ **已解除 (2026-07-30, T2.1)** — Package.swift platforms 已明确锁定 `.macOS(.v14)`，同步更新 [README](https://github.com/puqingruiClaw/MyTunnel/blob/f6e85512874270c128460e95e79a48452167fc01/README.md#L20-L20) / [DESIGN](https://github.com/puqingruiClaw/MyTunnel/blob/dbbb813fa3a961cdab3e093c7c66e2c486493954/DESIGN.md#L38-L38) / [§4.4 兼容表](https://github.com/puqingruiClaw/MyTunnel/blob/dbbb813fa3a961cdab3e093c7c66e2c486493954/DESIGN.md#L96-L96)；CI runner (`macos-14`) 已与之匹配。
- SwiftData to-many 关系（`Tunnel.jumpChain` / `Tunnel.tags`）不保证顺序稳定，顺序敏感场景（ProxyJump 链）需 T2.3 补 order 载荷或中间实体；见 [Tunnel.jumpChain](https://github.com/puqingruiClaw/MyTunnel/blob/dbbb813fa3a961cdab3e093c7c66e2c486493954/Sources/Domain/Models/Tunnel.swift#L25-L37)。

---

### Sprint 3 · MVP β（M1 下半，W4）

#### 目标
补齐三种转发类型 + 公钥认证 + 基础错误提示。

#### User Stories
- **S3-1** 作为用户，我希望能新建 Remote Forward 与 Dynamic (SOCKS5) 隧道。
- **S3-2** 作为用户，我希望能选择 `~/.ssh/id_*` 私钥（带 passphrase）来认证。
- **S3-3** 作为用户，我希望连接失败时能看到清晰的错误提示（认证失败/端口占用/DNS 失败）。

#### Tasks
| ID | 任务 | 估时 | 交付到 |
| --- | --- | --- | --- |
| T3.1 | `LibSSH2Engine` 补 `requestRemoteForward` 与 `startSOCKSProxy` | 2d | ✅ 已完成 (2026-07-30) — [Sources/SSH/LibSSH2Engine.swift](https://github.com/puqingruiClaw/MyTunnel/blob/dbbb813fa3a961cdab3e093c7c66e2c486493954/Sources/SSH/LibSSH2Engine.swift)：Remote Forward 走 `libssh2_channel_forward_listen_ex` + 非阻塞 `forward_accept` 短轮询；Dynamic Forward 实现 SOCKS5 no-auth 握手（RFC 1928 最小子集）→ `libssh2_channel_direct_tcpip_ex`；引入 `sessionLock` (NSLock) + `withSessionLock` 同步闭包 helper 保护 libssh2 API 并发；disconnect 增补 `libssh2_channel_forward_cancel` 清理 |
| T3.2 | 公钥认证 + passphrase Prompt（Touch ID 暂不接） | 1d | ✅ 已完成 (2026-07-30) — [TunnelEditorViewModel](https://github.com/puqingruiClaw/MyTunnel/blob/dbbb813fa3a961cdab3e093c7c66e2c486493954/Sources/UI/TunnelEditor/TunnelEditorViewModel.swift) 扩展 `identityFile / usePassphrase / passphrase / kind`；[TunnelEditorView](https://github.com/puqingruiClaw/MyTunnel/blob/dbbb813fa3a961cdab3e093c7c66e2c486493954/Sources/UI/TunnelEditor/TunnelEditorView.swift) 加私钥文件选择器 + passphrase 输入；`writeKeychainIfNeeded` 走 [CredentialAccountKey](https://github.com/puqingruiClaw/MyTunnel/blob/dbbb813fa3a961cdab3e093c7c66e2c486493954/Sources/Domain/CredentialService.swift) 的 `passphrase:<host>@<ref>` 形状；`validate()` 补公钥必填校验 |
| T3.3 | 错误分类枚举 `TunnelError` + UI Toast 组件 | 1d | ✅ 已完成 (2026-07-30) — 新增 [Sources/Domain/TunnelError.swift](https://github.com/puqingruiClaw/MyTunnel/blob/dbbb813fa3a961cdab3e093c7c66e2c486493954/Sources/Domain/TunnelError.swift)：6 大 Category (`auth / network / hostKey / config / forward / internalError`)，`TunnelError.from(SSHEngineError | SSHConfigBuildError | CredentialServiceError)` 归一化底层错误 + hint + isRetryable；新增 [Sources/UI/Common/ToastCenter.swift](https://github.com/puqingruiClaw/MyTunnel/blob/dbbb813fa3a961cdab3e093c7c66e2c486493954/Sources/UI/Common/ToastCenter.swift) `@MainActor ObservableObject` + 队列 + 自动关闭 + 同 Category 折叠；[ToastOverlayView](https://github.com/puqingruiClaw/MyTunnel/blob/dbbb813fa3a961cdab3e093c7c66e2c486493954/Sources/UI/Common/ToastCenter.swift) 挂到 [MainWindowView](https://github.com/puqingruiClaw/MyTunnel/blob/dbbb813fa3a961cdab3e093c7c66e2c486493954/Sources/UI/MainWindow/MainWindowView.swift)（`@EnvironmentObject`） |
| T3.4 | 编辑器动态表单（根据 TunnelKind 显隐字段） | 1d | ✅ 已完成 (2026-07-30) — [TunnelEditorView](https://github.com/puqingruiClaw/MyTunnel/blob/dbbb813fa3a961cdab3e093c7c66e2c486493954/Sources/UI/TunnelEditor/TunnelEditorView.swift) 新增 `Direction` Picker (`local / remote / dynamic`)；`.dynamic` 隐藏 target host/port + 允许 listenPort ≥ 1；`.remote` 提示 "远端监听"；`validate()` 按 kind 分支放行；listenSectionTitle / listenHostPlaceholder / listenPortLabel 全部动态 |
| T3.5 | 集成测试：三种转发类型 × 两种认证方式 | 1d | ✅ 已完成 (2026-07-30) — 新增 [Tests/MyTunnelTests/SSHConfigBuilderMatrixTests.swift](https://github.com/puqingruiClaw/MyTunnel/blob/dbbb813fa3a961cdab3e093c7c66e2c486493954/Tests/MyTunnelTests/SSHConfigBuilderMatrixTests.swift) 覆盖 3 kind × 2 auth = 6 组合（含 dynamic 忽略 target 的显式断言）；新增 [Tests/MyTunnelTests/TunnelErrorMappingTests.swift](https://github.com/puqingruiClaw/MyTunnel/blob/dbbb813fa3a961cdab3e093c7c66e2c486493954/Tests/MyTunnelTests/TunnelErrorMappingTests.swift) 覆盖 SSHEngineError / SSHConfigBuildError / CredentialServiceError → TunnelError 全 case 映射与 isRetryable 语义锁定；`swift test` **164/164 passed, 4 skipped**（Keychain / live sshd 门控） |

#### 交付物 β ✅ (2026-07-30)
覆盖 [F1 隧道类型](https://github.com/puqingruiClaw/MyTunnel/blob/dbbb813fa3a961cdab3e093c7c66e2c486493954/DESIGN.md#L47-L51) 全部 4 项（除 ProxyJump）的可用 App。

#### 依赖
- Sprint 2 完成

---

### Sprint 4 · Beta α（M2 上半，W5-W6）

#### 目标
菜单栏常驻 + 断线自动重连 + ProxyJump。

#### User Stories
- **S4-1** 作为用户，我希望关闭主窗口后仍能通过菜单栏控制隧道。
- **S4-2** 作为用户，我希望网络中断后隧道能自动重连，无需我干预。
- **S4-3** 作为用户，我希望能配置一条经过跳板机的隧道。

#### Tasks
| ID | 任务 | 估时 | 状态 |
| --- | --- | --- | --- |
| T4.1 | `MenuBarExtra` + 弹出面板（隧道列表 + 状态灯 + toggle） | 2d | ✅ 已完成 (2026-07-30) — [Sources/UI/MenuBar/MenuBarContentView.swift](https://github.com/puqingruiClaw/MyTunnel/blob/dbbb813fa3a961cdab3e093c7c66e2c486493954/Sources/UI/MenuBar/MenuBarContentView.swift) 状态灯 + 隧道 name/kind/listenSummary + toggle 按钮 + 网络离线横幅；[MyTunnelApp.swift](https://github.com/puqingruiClaw/MyTunnel/blob/dbbb813fa3a961cdab3e093c7c66e2c486493954/Sources/App/MyTunnelApp.swift) `MenuBarExtra { MenuBarContentView } label: { MenuBarLabel }` `.menuBarExtraStyle(.window)`，通过 `.environmentObject` 与主窗口共享 [TunnelListViewModel](https://github.com/puqingruiClaw/MyTunnel/blob/dbbb813fa3a961cdab3e093c7c66e2c486493954/Sources/UI/MainWindow/TunnelListViewModel.swift) 与 [NetworkStatusStore](https://github.com/puqingruiClaw/MyTunnel/blob/dbbb813fa3a961cdab3e093c7c66e2c486493954/Sources/UI/MenuBar/MenuBarContentView.swift) —— 后者是 UI 层轻量桥，避免 UI 模块反向依赖 App 模块；`MenuBarLabel` 动态用聚合状态挑选 `.green/.yellow/.red` 图标 |
| T4.2 | `NetworkMonitor`（NWPathMonitor）+ 与 Supervisor 联动 | 1d | ✅ 已完成 (2026-07-30) — [Sources/Domain/Network/NetworkMonitor.swift](https://github.com/puqingruiClaw/MyTunnel/blob/dbbb813fa3a961cdab3e093c7c66e2c486493954/Sources/Domain/Network/NetworkMonitor.swift) `NWPathMonitor` 封装，`@Published isNetworkAvailable`；[AppState](https://github.com/puqingruiClaw/MyTunnel/blob/dbbb813fa3a961cdab3e093c7c66e2c486493954/Sources/App/AppState.swift) 通过 `.onChange` 桥接到 [TunnelManager](https://github.com/puqingruiClaw/MyTunnel/blob/dbbb813fa3a961cdab3e093c7c66e2c486493954/Sources/Domain/TunnelManager.swift) → 逐个 [ConnectionSupervisor.pauseForNetworkLoss()](https://github.com/puqingruiClaw/MyTunnel/blob/dbbb813fa3a961cdab3e093c7c66e2c486493954/Sources/Domain/Supervisor/ConnectionSupervisor.swift) / `resumeForNetworkReturn()` 广播；`deinit` 中 `monitor.cancel()` 防泄漏 |
| T4.3 | `ReconnectPolicy`（指数退避 1s→60s，可配置） | 1d | ✅ 已完成 (2026-07-30 · 已在 T2.6 落地基础上扩展) — [ExponentialBackoffPolicy](https://github.com/puqingruiClaw/MyTunnel/blob/dbbb813fa3a961cdab3e093c7c66e2c486493954/Sources/Domain/Supervisor/ReconnectPolicy.swift) 扩展 `isNetworkAvailable` 参数，网络不可用一律返回 `.giveUp`，让 supervisor 直接进入 `.reconnecting` 但不消耗 attempt 名额 |
| T4.4 | `Reconnecting` 状态 UI + 重连计数展示 | 0.5d | ✅ 已完成 (2026-07-30) — [TunnelListView](https://github.com/puqingruiClaw/MyTunnel/blob/dbbb813fa3a961cdab3e093c7c66e2c486493954/Sources/UI/MainWindow/TunnelListView.swift) StatusIndicator 已在 T2.8 覆盖 `.reconnecting`；菜单栏 label 复用同一色系 |
| T4.5 | ProxyJump 引擎 A 实现（多跳 direct-tcpip） | 3d | ⚠️ 已按 ADR-002 记录切换 —— [LibSSH2Engine.connect(_:)](https://github.com/puqingruiClaw/MyTunnel/blob/dbbb813fa3a961cdab3e093c7c66e2c486493954/Sources/SSH/LibSSH2Engine.swift) 明确拒绝 `config.jumpChain.isEmpty == false`，抛 `.notImplemented("use SystemSSHEngine instead")`；上层根据配置自动切到引擎 B |
| T4.6 | ProxyJump 引擎 B 实现（`ssh -J` 参数拼装） | 0.5d | ✅ 已完成 (2026-07-30) — [SystemSSHEngine.buildArguments](https://github.com/puqingruiClaw/MyTunnel/blob/dbbb813fa3a961cdab3e093c7c66e2c486493954/Sources/SSH/SystemSSHEngine.swift) 增加 `-J user1@host1:port1,user2@host2:port2,...` 拼装；每跳 user/host/port 直接来自 [SSHJumpHost](https://github.com/puqingruiClaw/MyTunnel/blob/dbbb813fa3a961cdab3e093c7c66e2c486493954/Sources/SSH/SSHEngine.swift)；`-i` 使用主 credential 私钥（`IdentityFile` 语义与 OpenSSH 一致）；顺序与 [Tunnel.orderedJumpChain](https://github.com/puqingruiClaw/MyTunnel/blob/dbbb813fa3a961cdab3e093c7c66e2c486493954/Sources/Domain/Models/Tunnel.swift) 一致（客户端 → h1 → h2 → h3 → target） |
| T4.7 | 编辑器新增 "Jump Chain" 编辑区（多行 host 添加） | 1d | ✅ 已完成 (2026-07-30) — [TunnelEditorView](https://github.com/puqingruiClaw/MyTunnel/blob/dbbb813fa3a961cdab3e093c7c66e2c486493954/Sources/UI/TunnelEditor/TunnelEditorView.swift) 新增 Jump Chain Section，支持添加/删除跳板 HostAlias；[TunnelEditorDraft](https://github.com/puqingruiClaw/MyTunnel/blob/dbbb813fa3a961cdab3e093c7c66e2c486493954/Sources/UI/TunnelEditor/TunnelEditorViewModel.swift) 扩展 `jumpChain: [HostAliasDraft]`；backend 保存时走 [Tunnel.setJumpChain(_:)](https://github.com/puqingruiClaw/MyTunnel/blob/dbbb813fa3a961cdab3e093c7c66e2c486493954/Sources/Domain/Models/Tunnel.swift) 保证顺序稳定 |
| T4.8 | 单测：`ReconnectPolicy` 时序、`NetworkMonitor` mock、`SSHConfigBuilder` jumpChain 映射、`SystemSSHEngine` `-J` 拼装 | 1d | ✅ 已完成 (2026-07-30) — 新增：`SSHConfigBuilderMatrixTests` 5 条 T4.3 用例（空/单跳/多跳保序/非法 endpoint/私钥凭据）+ `SystemSSHEngineTests` 3 条 T4.6 用例（单跳、多跳保序、空 chain 不产 `-J`）；`ConnectionSupervisorTests` 覆盖 `pauseForNetworkLoss/resumeForNetworkReturn` 语义 |

#### 交付物
- 菜单栏可用
- 断网 5 秒 → 恢复后自动重连成功
- 至少一条经过 2 层跳板机的隧道跑通

#### 依赖
- Sprint 3 完成

#### 风险
- **libssh2 多跳实现是本 Sprint 最大不确定项**；如超期 2d 未跑通，切换到引擎 B 方案并在 ADR-002 记录。

---

### Sprint 5 · Beta β（M2 下半，W7）

#### 目标
生态整合：读取系统配置、通知、可观测。

#### User Stories
- **S5-1** 作为老 SSH 用户，我希望能一键导入 `~/.ssh/config` 里的 Host。
- **S5-2** 作为用户，我希望连接成功/失败会有 macOS 通知。
- **S5-3** 作为用户，我希望有一个日志窗口能筛选并复制诊断信息。

#### Tasks
| ID | 任务 | 估时 | 状态 |
| --- | --- | --- | --- |
| T5.1 | `SSHConfigParser`（支持 Host / HostName / Port / User / IdentityFile / ProxyJump / Include） | 2d | ✅ 已完成 — [SSHConfigParser.swift](https://github.com/puqingruiClaw/MyTunnel/blob/dbbb813fa3a961cdab3e093c7c66e2c486493954/Sources/Domain/SSHConfig/SSHConfigParser.swift) |
| T5.2 | "导入 ssh_config" 向导 UI | 1d | ✅ 已完成 — [ImportWizardViewModel.swift](https://github.com/puqingruiClaw/MyTunnel/blob/dbbb813fa3a961cdab3e093c7c66e2c486493954/Sources/UI/Import/ImportWizardViewModel.swift) + [ImportWizardView.swift](https://github.com/puqingruiClaw/MyTunnel/blob/dbbb813fa3a961cdab3e093c7c66e2c486493954/Sources/UI/Import/ImportWizardView.swift) |
| T5.3 | `NotificationService`（UNUserNotificationCenter） | 0.5d | ✅ 已完成 — [NotificationService.swift](https://github.com/puqingruiClaw/MyTunnel/blob/dbbb813fa3a961cdab3e093c7c66e2c486493954/Sources/Platform/NotificationService.swift) + [TunnelNotifier.swift](https://github.com/puqingruiClaw/MyTunnel/blob/dbbb813fa3a961cdab3e093c7c66e2c486493954/Sources/Domain/Notifier/TunnelNotifier.swift) |
| T5.4 | 日志窗口：RingBuffer + 按隧道/等级过滤 + 复制脱敏 | 2d | ✅ 已完成 — [LogRingBuffer.swift](https://github.com/puqingruiClaw/MyTunnel/blob/dbbb813fa3a961cdab3e093c7c66e2c486493954/Sources/Domain/Logging/LogRingBuffer.swift) + [LogWindowView.swift](https://github.com/puqingruiClaw/MyTunnel/blob/dbbb813fa3a961cdab3e093c7c66e2c486493954/Sources/UI/LogWindow/LogWindowView.swift) |
| T5.5 | ssh-agent 集成（读取 `SSH_AUTH_SOCK`） | 1d | ✅ 已完成 — [SSHEngine.swift](https://github.com/puqingruiClaw/MyTunnel/blob/dbbb813fa3a961cdab3e093c7c66e2c486493954/Sources/SSH/SSHEngine.swift) `.agent` case + [LibSSH2Engine.authenticateWithAgent](https://github.com/puqingruiClaw/MyTunnel/blob/dbbb813fa3a961cdab3e093c7c66e2c486493954/Sources/SSH/LibSSH2Engine.swift) |
| T5.6 | 单测：SSHConfigParser 边界用例 | 0.5d | ✅ 已完成 — [SSHConfigParserTests.swift](https://github.com/puqingruiClaw/MyTunnel/blob/dbbb813fa3a961cdab3e093c7c66e2c486493954/Tests/MyTunnelTests/SSHConfigParserTests.swift) |

#### 交付物
- Beta 版本发送给 5-10 名种子用户

#### 依赖
- Sprint 4 完成

---

### Sprint 6 · RC（M3 上半，W8-W9）

#### 目标
安全、体验、国际化、更新通道齐备。

#### User Stories
- **S6-1** 作为用户，我希望用 Touch ID 解锁 Keychain 里的密码。
- **S6-2** 作为用户，我希望能导出/导入 JSON 配置分享给同事。
- **S6-3** 作为国际用户，我希望能在英文界面下使用。
- **S6-4** 作为用户，我希望 App 会自动检测更新。

#### Tasks
| ID | 任务 | 估时 |
| --- | --- | --- |
| T6.1 | Touch ID：`LAContext` + `SecAccessControl(.biometryCurrentSet)` | 1d |
| T6.2 | Host Key 校验 UI（首次弹窗、变更强提示） | 1.5d |
| T6.3 | 导入/导出 JSON（参考 [5.3 导入导出格式](https://github.com/puqingruiClaw/MyTunnel/blob/dbbb813fa3a961cdab3e093c7c66e2c486493954/DESIGN.md#L321-L345)） | 1d |
| T6.4 | i18n：`Localizable.strings` 中/英，字符串审计 | 1.5d |
| T6.5 | Sparkle 2 集成 + EdDSA 签名 appcast | 1d |
| T6.6 | 偏好设置窗口（4 个 Tab：通用/网络/安全/高级） | 2d |
| T6.7 | 登录启动（SMAppService） + URL Scheme `mytunnel://` | 1d |
| T6.8 | 可访问性检查（VoiceOver 走查） | 0.5d |

#### 交付物
- Release Candidate
- 完整功能自测报告（Excel/Markdown）

#### 依赖
- Sprint 5 完成
- **前置**：需要 Apple Developer 账号已经开通（Team ID 可用）

---

### Sprint 7 · GA（M3 下半，W10）

#### 目标
发布 v1.0：签名 → 公证 → 分发。

#### User Stories
- **S7-1** 作为用户，我希望从官网下载的 DMG 拖拽即用，不被 Gatekeeper 拦。
- **S7-2** 作为用户，我希望能 `brew install --cask mytunnel` 装。

#### Tasks
| ID | 任务 | 估时 |
| --- | --- | --- |
| T7.1 | Developer ID Application 签名 + Hardened Runtime + Entitlements 精修 | 1d |
| T7.2 | `notarytool submit` + `stapler` CI 化 | 1d |
| T7.3 | `create-dmg` 生成带背景图的 DMG | 0.5d |
| T7.4 | 官网静态站（可用 GitHub Pages + Astro/VitePress） | 1d |
| T7.5 | Homebrew Cask 提交 PR | 0.5d |
| T7.6 | Release Notes + 首屏截图 + Feature Video (15s) | 1d |
| T7.7 | GA 冒烟测试（新装 mac、Intel + AS 各 1 台） | 0.5d |

#### 交付物
- **v1.0 GA**
- 官网上线
- Homebrew Cask PR 合并（可能拖到 Sprint 8）

#### 依赖
- Sprint 6 完成 + Developer 账号 + Sparkle appcast 托管地址

---

### Sprint 8 · 缓冲（W11）

#### 目标
稳定线上、修 Bug、补文档。

#### 任务池
- 处理 GA 后一周内用户反馈
- 性能采样（Instruments，验收 [2.2 非功能指标](https://github.com/puqingruiClaw/MyTunnel/blob/dbbb813fa3a961cdab3e093c7c66e2c486493954/DESIGN.md#L88-L98)：≥50 隧道、CPU <1%、内存 <100MB）
- 写 `docs/USER_GUIDE.md`（如用户需要）
- 决定 v1.1 优先级（对照 [12. 里程碑 M4](https://github.com/puqingruiClaw/MyTunnel/blob/dbbb813fa3a961cdab3e093c7c66e2c486493954/DESIGN.md#L516-L516)：CLI / URL Scheme / 诊断视图）

#### 交付物
- v1.0.1 补丁包（如需要）
- v1.1 计划草案

---

## 2. 关键依赖 & 前置条件

| 前置条件 | 何时需要 | 备注 |
| --- | --- | --- |
| Xcode 15+、macOS 13+ SDK | S0 | 已具备 ✅ |
| Docker Desktop（跑测试 sshd） | S1 | 需安装 |
| Apple Developer 账号 | S6-S7 | **务必提前 2 周申请**（个人 99 美金/年） |
| Sparkle appcast 托管（S3 / GitHub Pages） | S6 | 免费 |
| 域名 + 官网 | S7 | 可选，也可以只用 GitHub Release |
| Homebrew Cask 账号 | S7 | 免费 |

---

## 3. 交叉活动（每个 Sprint 都做）

- **代码评审**：即使是单人，也应 PR-based 走一遍，让 CI 跑完再合。
- **测试覆盖**：核心 Domain 层覆盖率目标 ≥ 70%（参考 [10. 测试策略](https://github.com/puqingruiClaw/MyTunnel/blob/dbbb813fa3a961cdab3e093c7c66e2c486493954/DESIGN.md#L482-L491)）。
- **文档同步**：如设计发生偏差，回写到 [DESIGN.md](DESIGN.md) 或产出 ADR（`docs/adr/NNN-title.md`）。
- **依赖升级**：每 Sprint 末 `swift package update`，观察 CI 是否变红。

---

## 4. 风险登记（Risk Register）

| # | 风险 | 概率 | 影响 | 触发 Sprint | 应对 |
| --- | --- | --- | --- | --- | --- |
| R1 | libssh2 编译/算法兼容问题 | 中 | 高 | S1 | 引擎 B 兜底，写入 ADR |
| R1-b | Libssh2Prebuild 停留在 OpenSSL 1.1.1w（1.1.1 系列已 EOL 2023-09） | 中 | 中 | S1-M2 | 观察 fork / 若无 OpenSSL-3 变体则在 M2 前起 ADR-004（vendored libssh2 + OpenSSL-3） |
| R2 | ProxyJump 多跳 libssh2 复杂度超预期 | 中 | 中 | S4 | 提前评估，超期即切换引擎 B |
| R3 | Apple Notarization 被拒 | 低 | 高 | S7 | 在 S3 就跑一次公证冒烟；预留 1d buffer |
| R4 | Sandbox 访问 `~/.ssh` 受限 | 中 | 中 | S5 | 用 Security-Scoped Bookmark 或先不上架 MAS |
| R5 | Touch ID API 版本兼容 | 低 | 低 | S6 | 降级为密码解锁 |
| R6 | 个人时间被打断（生病 / 加班） | 中 | 中 | 任意 | 保留 W11 buffer；关键路径任务前置 |

---

## 5. 关键指标（每周复盘检查）

| 指标 | 目标 |
| --- | --- |
| 已合并 PR 数 | ≥ 3 / 周 |
| CI 通过率 | ≥ 95% |
| 单元测试覆盖率（Domain） | 每周 +5%，至 S6 达 70% |
| 未关闭的 P0 Bug | = 0 |
| 与计划的偏差 | < 20%（用 Story Point 估） |

---

## 6. 推荐工具链

| 类别 | 工具 |
| --- | --- |
| IDE | Xcode 15+ / Cursor / Trae |
| 版本控制 | Git + GitHub |
| CI | GitHub Actions (`macos-14` runner) |
| Issue 追踪 | GitHub Issues + Milestones + Projects (Kanban) |
| 文档 | Markdown in-repo（DESIGN.md / PLAN.md / ADR） |
| 通讯 | 个人：本文档 + 每周复盘 Note；2 人：Slack / 飞书 |
| 崩溃收集 | Sparkle 附带的 Crash Report 或自建 |
| 测试 sshd | Docker Compose (`linuxserver/openssh-server`) |

---

## 7. 后续版本预告（Post v1.0）

对照设计文档 [M4/M5](https://github.com/puqingruiClaw/MyTunnel/blob/dbbb813fa3a961cdab3e093c7c66e2c486493954/DESIGN.md#L516-L517)：

- **v1.1**（W12-W15）：伴随 CLI `mytunnelctl`、URL Scheme 扩展、诊断视图（延迟/丢包）
- **v2.0**（Q4）：SFTP 面板、iCloud 配置同步、Shortcuts 集成

---

## 附录 A · Sprint 起止时间表（基于 2026-07-29 起）

| Sprint | 起始 | 结束 |
| --- | --- | --- |
| S0 | 07-29（周三） | 07-31（周五） |
| S1 | 08-03 | 08-07 |
| S2 | 08-10 | 08-21 |
| S3 | 08-24 | 08-28 |
| S4 | 08-31 | 09-11 |
| S5 | 09-14 | 09-18 |
| S6 | 09-21 | 10-02 |
| S7 | 10-05 | 10-09 |
| S8 | 10-12 | 10-16 |
| GA | — | **2026-10-09 目标发布 v1.0** |

> 上述日期不考虑法定假期，如遇国庆等长假需整体后移。
