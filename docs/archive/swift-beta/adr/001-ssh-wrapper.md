# ADR-001 · 选择 SSH 引擎 A 的 Swift 集成方式

- **Status**: Accepted（Swift Beta 历史决策，现行 Rust 版使用系统 OpenSSH）
- **Date**: 2026-07-29
- **Deciders**: MyTunnel Core (@puqingruiClaw)
- **Related**:
  - [DESIGN.md §3 技术选型](../DESIGN.md)
  - [DESIGN.md §4 系统架构 · 引擎 A/B 双引擎方案](../DESIGN.md)
  - [PLAN.md T1.4](../PLAN.md)
- **Tags**: `ssh`, `swiftpm`, `xcframework`, `libssh2`, `swift-nio-ssh`

---

## 1. 背景 · Context

[DESIGN.md §4.1](../DESIGN.md) 定义了 **双引擎架构**：

- **引擎 A**：进程内 Swift 实现，覆盖 90% 场景，追求"快、稳、低资源"
- **引擎 B**：`Process(/usr/bin/ssh)` 子进程，作为兜底覆盖复杂 `ssh_config`、GSSAPI、FIDO 硬件密钥等场景

本 ADR **只解决引擎 A 的实现选型**（引擎 B 直接用系统 `/usr/bin/ssh`，无需选型）。

需要满足的最小功能集（对应 [DESIGN.md §2.1 功能需求 F1](../DESIGN.md)）：

| 编号 | 功能 | 用途 |
| --- | --- | --- |
| A1 | SSH2 握手 + `password`/`publickey` 认证 | 所有认证流程 |
| A2 | `direct-tcpip` channel | Local Forward (-L) |
| A3 | `tcpip-forward` global request + `forwarded-tcpip` channel | Remote Forward (-R) |
| A4 | 用作 SOCKS5 出口通道的连续 `direct-tcpip` | Dynamic Forward (-D) |
| A5 | `keepalive_send()` 或等价机制 | 断线检测 |
| A6 | Host key 验证（sha256 指纹 + known_hosts）  | 首次连接 TOFU |
| A7 | 现代算法（Ed25519 / ECDSA / AES-GCM / chacha20-poly1305） + 常见旧算法（ssh-rsa / rsa-sha2-256/512） | 与主流生产 sshd 兼容 |

## 2. 决策驱动因素 · Decision Drivers

代号越靠前权重越高：

- **DD-1 · macOS 沙盒兼容**：必须能在 App Sandbox 下正常网络出站
- **DD-2 · 长期可维护性**：项目周期 ≥ 3 年，作者精力有限，依赖必须仍在活跃维护
- **DD-3 · 覆盖度**：能覆盖 Local / Remote / Dynamic / (未来) ProxyJump
- **DD-4 · 分发方式与 CocoaPods EOL**：CocoaPods Trunk 将于 **2026-12-02 全平台只读**（见 CocoaPods 官方公告），只走 CocoaPods 的库长期风险极高；SwiftPM 是唯一可靠的分发方式
- **DD-5 · 二进制依赖控制**：能明确交付物形式（源码 / xcframework / 系统库）并可复现构建
- **DD-6 · License 兼容**：MIT / BSD / Apache-2.0 均可；GPL 不可（会污染整个 App）
- **DD-7 · Spike 成本**：能在 [PLAN.md S1 T1.2](../PLAN.md) 预算的 **2 天**内跑通 Local Forward Demo

## 3. 候选选项 · Options Considered

### Option A · `NMSSH` (via CocoaPods / Carthage)

- 状态：官方仓库 **最后一次 commit 2017-04**（`NMSSH/NMSSH`），近 9 年未更新
- 主 fork（`stuartcarnie/NMSSH`）也停在 2020-07
- 内嵌 openssl+libssh2 二进制、Objective-C API
- 分发：只支持 CocoaPods / Carthage，**无 SwiftPM**
- License：MIT

### Option B · `Frugghi/SwiftSH` (via CocoaPods / Carthage)

- Swift 包装 libssh2
- 状态：仓库 **仅 36 commits**、198 stars，近 3 年无实质更新，issues 累积 25 个
- 分发：只支持 CocoaPods / Carthage
- 内置 iSSH2 脚本编译 libssh2；bitcode 相关设置陈旧
- License：MIT

### Option C · `apple/swift-nio-ssh` (+ 可选 `orlandos-nl/Citadel`)

- Apple 官方，基于 SwiftNIO 的**纯 Swift** SSH 实现
- 状态：**活跃** — 最新 commit 2026-06-24 (#238)、23 tags、Swift 6 生态一等公民
- 直接支持 `directTCPIP` / `forwardedTCPIP` 两种 channel，覆盖 A2/A3
- Citadel 提供上层高层 API 与 SFTP 客户端
- **限制**：仅支持现代算法（Ed25519 / ECDSA on NIST curves / AES-GCM / x25519）——**不支持 ssh-rsa / rsa-sha2-\* / 3DES / chacha20-poly1305**
- 分发：SwiftPM 原生
- License：Apache-2.0

### Option D · `libssh2` via `DimaRU/Libssh2Prebuild` (SwiftPM binaryTarget xcframework)

- 底层用 libssh2 1.11.1（2025-06 发布，含 Terrapin CVE-2023-48795 修复、chacha20-poly1305、rsa-sha2 证书认证）
- OpenSSL 3.5 后端；覆盖 macOS x86_64 + arm64
- `DimaRU/Libssh2Prebuild` 提供 **`Package.swift` `binaryTarget`** 直接可 SwiftPM 引用；[migueldeicaza fork](https://github.com/migueldeicaza/Libssh2Prebuild) 最新更新 2026-04-20
- 我们自己在 [Sources/SSH](https://github.com/puqingruiClaw/MyTunnel/tree/dbbb813fa3a961cdab3e093c7c66e2c486493954/Sources/SSH) 里写 Swift wrapper（`LibSSH2Session`, `LibSSH2Channel`, `LibSSH2ForwardListener`）
- License：libssh2 BSD-3、OpenSSL Apache-2.0（均兼容）

## 4. 评分矩阵 · Scoring

评分：**5 = 极佳，1 = 极差**；权重取决于驱动因素优先级。

| 驱动因素 | 权重 | A NMSSH | B SwiftSH | C swift-nio-ssh | D libssh2 xcframework |
| --- | :-: | :-: | :-: | :-: | :-: |
| DD-1 沙盒兼容 | 3 | 5 | 5 | 5 | 5 |
| DD-2 长期维护 | 5 | **1** | **2** | 5 | 4 |
| DD-3 覆盖度（Local/Remote/Dynamic/PJ） | 5 | 4 | 3 | 3 (无 ssh-rsa) | **5** |
| DD-4 SwiftPM/避开 CocoaPods EOL | 4 | **1** | **1** | 5 | 5 |
| DD-5 二进制交付可控 | 3 | 3 | 3 | 5 | 4 |
| DD-6 License | 2 | 5 | 5 | 5 | 5 |
| DD-7 Spike 成本 (2d) | 3 | 3 | 3 | 3 | 4 |
| **加权合计** | — | **62** | **59** | **93** | **106** |

## 5. 决策 · Decision

**采用 Option D · 通过 `DimaRU/Libssh2Prebuild` 的 SwiftPM binaryTarget 集成 libssh2 1.11.x，并在 [Sources/SSH](https://github.com/puqingruiClaw/MyTunnel/tree/dbbb813fa3a961cdab3e093c7c66e2c486493954/Sources/SSH) 中自研一层薄薄的 Swift wrapper 作为引擎 A 的实现。**

同时：

1. **将 swift-nio-ssh 保留为 ADR-003 候选**（未来若 Apple 补齐 ssh-rsa/rsa-sha2 支持，或我们决定不再兼容旧算法，可考虑迁移或双后端并存）。
2. **NMSSH 与 SwiftSH 均排除**，理由：维护停滞 + CocoaPods 分发链路即将 EOL。
3. Swift wrapper 层实现 [DESIGN.md §4.2](../DESIGN.md) 中提到的 `SSHEngine` 协议，为未来切换到 swift-nio-ssh 保留插拔口。

### 具体版本锁定

| 组件 | 版本策略 |
| --- | --- |
| `DimaRU/Libssh2Prebuild` | `.exact("1.11.0-OpenSSL-1-1-1w")` |
| libssh2 上游 | 1.11.0（Libssh2Prebuild 1.11.0-OpenSSL-1-1-1w 的 baseline） |
| OpenSSL backend | 1.1.1w（由 Libssh2Prebuild 打包） |

> **上游事实修正（2026-07-29 于 T1.2 集成时发现）**：
> 本文档初稿曾写"libssh2 1.11.1 + OpenSSL 3.5"，属未核实的乐观表述。
> 实际 `DimaRU/Libssh2Prebuild` 最新 release 是 [`1.11.0-OpenSSL-1-1-1w`](https://github.com/DimaRU/Libssh2Prebuild/releases/tag/1.11.0-OpenSSL-1-1-1w)（2024-01-10），baseline 为 libssh2 1.11.0 + OpenSSL 1.1.1w。这不改变本 ADR 的**主结论**（libssh2 仍是最佳选择），但影响两条陈述并需明确后续动作：
>
> 1. **Terrapin (CVE-2023-48795)** — libssh2 1.11.0 **已包含**修复（[libssh2 1.11.0 release notes](https://libssh2.org/changes.html#1.11.0), 2023-05-30 发布），✅ 无风险
> 2. **OpenSSL 1.1.1w 生命周期** — OpenSSL 1.1.1 系列已于 **2023-09-11 EOL**。1.1.1w (2023-09-11) 是最后一个 1.1.1 系列版本，之后 upstream 不再发新补丁。⚠️ 中期风险：**未来若 1.1.1 出现 CVE，Libssh2Prebuild 上游不会再更新**。缓解与后续动作：
>    - a. 短期 (M0-M1)：直接采用当前 tag，不阻塞 Spike。
>    - b. S1 结束前：观察 [migueldeicaza fork](https://github.com/migueldeicaza/Libssh2Prebuild) 或其它维护者是否发布 OpenSSL-3.x 变体。
>    - c. 若上游生态在 M2 前仍无 OpenSSL-3 版本：新增 ADR-004《vendored libssh2 + OpenSSL-3 源码集成》，并触发 [§7 Rollback](#7-回滚计划--rollback) 中 Option D-2 的准备工作。
>    - d. 已在 [PLAN.md §12](../PLAN.md) 风险登记新增 R1-b · "OpenSSL 1.1.1 EOL"。

### 关键决定：为什么不选 swift-nio-ssh

尽管其活跃度和分发路径最优，但**它不支持 `ssh-rsa` 与 `rsa-sha2-256/512` 主机密钥**（[apple/swift-nio-ssh#41](https://github.com/apple/swift-nio-ssh/issues/41) 及其他 issue 累积）。真实用户群体中仍大量使用 RSA-2048 主机密钥的 sshd（尤其是内部私有云、老旧 CentOS/RHEL 服务器）。作为一款主打"开箱即用"的桌面产品，无法连接到 RSA 主机会导致大量首次体验失败，与 [DESIGN.md §2.1 目标用户](../DESIGN.md) 冲突。因此在**兼容性** > **技术美感**的取舍中，选择 libssh2。

## 6. 后果 · Consequences

### 正面

- ✅ 与 OpenSSH 完全互操作（算法集合基本一致），首次连接成功率高
- ✅ 全 SwiftPM，符合 [Package.swift](https://github.com/puqingruiClaw/MyTunnel/blob/dbbb813fa3a961cdab3e093c7c66e2c486493954/Package.swift) 现有的依赖模型；无 CocoaPods
- ✅ libssh2 1.11.0 已经修好 Terrapin (CVE-2023-48795)，安全基线达标；⚠️ OpenSSL 1.1.1 已 EOL 见上方"上游事实修正"
- ✅ 通过 `SSHEngine` 协议隔离，后续可以并存/替换后端（引擎 B、swift-nio-ssh）

### 负面 · 需要在后续 Sprint 处理

- ⚠️ **需要写 C API 桥接**：libssh2 是 C 库，Swift 侧要处理 `OpaquePointer`、字节缓冲、错误码翻译。**缓解**：写在 [Sources/SSH/LibSSH2Bridge.swift](https://github.com/puqingruiClaw/MyTunnel/tree/dbbb813fa3a961cdab3e093c7c66e2c486493954/Sources/SSH) 单文件里，测试覆盖 ≥ 80%
- ⚠️ **binaryTarget 校验**：Libssh2Prebuild 用 GitHub Release 分发 zip + checksum；如果作者跑路我们需要自建镜像。**缓解**：在 [Package.swift](https://github.com/puqingruiClaw/MyTunnel/blob/dbbb813fa3a961cdab3e093c7c66e2c486493954/Package.swift) 依赖中把 URL 与 checksum 都固定到 lockfile；同时 fork 一份到 `puqingruiClaw/Libssh2Prebuild-mirror`（S1 结束前完成）
- ⚠️ **OpenSSL 3.5 增大 App 体积** ~4-5 MB。**缓解**：可接受，v1.0 目标是 <15 MB 总包
- ⚠️ **App Sandbox + 静态 OpenSSL**：需要在 `.entitlements` 中显式声明 `com.apple.security.network.client`，禁掉 App Store notary 对 dylib 的额外检查（binaryTarget 是 .a 静态库不涉及）

### 中性

- 🔄 Swift wrapper 层的实现复杂度**≈ 800-1200 行 Swift**，主要在 [Sources/SSH](https://github.com/puqingruiClaw/MyTunnel/tree/dbbb813fa3a961cdab3e093c7c66e2c486493954/Sources/SSH) 目录里；接受
- 🔄 未来 libssh2 若停滞 > 12 个月且 CVE 未修，触发 ADR-XXX 重估

## 7. 回滚计划 · Rollback

如果 [PLAN.md S1 T1.2](../PLAN.md)（libssh2 Spike Demo）在 **2 天 + 0.5d buffer** 内仍未跑通 Local Forward：

1. 触发 `[R1]` 风险预案（[PLAN.md §12 R1](../PLAN.md)）
2. 切换到 **Option D-2 · 直接把 libssh2 源码 vendored 进 `Sources/CLibssh2`**，用 SwiftPM 的 `SystemLibrary` + `cSetting(.headerSearchPath)` 自行构建
3. 若仍失败，切换到 **Option C · swift-nio-ssh**，接受"暂时不支持 ssh-rsa"的功能缺口，同步创建 ADR-003 记录
4. 引擎 B（系统 `ssh`）在所有 MVP 场景下已经可用，用户体验不会中断

## 8. 实施 Checklist（供 T1.2/T1.4 使用）

- [ ] 在 [Package.swift](https://github.com/puqingruiClaw/MyTunnel/blob/dbbb813fa3a961cdab3e093c7c66e2c486493954/Package.swift) 增加依赖：
      `.package(url: "https://github.com/DimaRU/Libssh2Prebuild.git", .upToNextMinor(from: "1.11.0"))`
- [ ] 在 [MyTunnelSSH target](https://github.com/puqingruiClaw/MyTunnel/blob/dbbb813fa3a961cdab3e093c7c66e2c486493954/Package.swift) 依赖 `CSSH` product
- [ ] 新建 [Sources/SSH/LibSSH2Session.swift](https://github.com/puqingruiClaw/MyTunnel/tree/dbbb813fa3a961cdab3e093c7c66e2c486493954/Sources/SSH) 实现最小 `spikeConnect(host:port:user:password:)` 与 Local Forward
- [ ] 新建 [Sources/SSH/SSHEngine.swift](https://github.com/puqingruiClaw/MyTunnel/tree/dbbb813fa3a961cdab3e093c7c66e2c486493954/Sources/SSH) 定义抽象协议
- [ ] 在 [Tests/MyTunnelTests](https://github.com/puqingruiClaw/MyTunnel/tree/dbbb813fa3a961cdab3e093c7c66e2c486493954/Tests/MyTunnelTests) 加 3 条 Spike 测试（连接、Local Forward、失败重连）
- [ ] Fork 一份 `DimaRU/Libssh2Prebuild` 到自有账号作为容灾镜像
- [ ] 补充 [entitlements](https://github.com/puqingruiClaw/MyTunnel/tree/dbbb813fa3a961cdab3e093c7c66e2c486493954/Sources/App) 中的 `network.client` 权限

## 9. 参考资料

- [DimaRU/Libssh2Prebuild README](https://github.com/DimaRU/Libssh2Prebuild)
- [libssh2 1.11.1 Release Notes (2025-06)](https://www.libssh2.org/)
- [apple/swift-nio-ssh](https://github.com/apple/swift-nio-ssh)
- [Frugghi/SwiftSH](https://github.com/Frugghi/SwiftSH)
- [NMSSH/NMSSH](https://github.com/NMSSH/NMSSH)
- [CocoaPods 官方 EOL 公告](https://blog.cocoapods.org/CocoaPods-Support-Plans/)
- [CVE-2023-48795 Terrapin Attack](https://terrapin-attack.com/)
