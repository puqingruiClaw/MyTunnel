# ADR-001 · Choosing a Swift integration for SSH engine A

- **Status**: Accepted for the historical Swift Beta. The current Rust app uses system OpenSSH.
- **Date**: 2026-07-29
- **Deciders**: MyTunnel Core (@puqingruiClaw)
- **Related**:
  - [DESIGN.md §3 Technology choices](../DESIGN.md)
  - [DESIGN.md §4 System architecture and the two SSH engines](../DESIGN.md)
  - [PLAN.md T1.4](../PLAN.md)
- **Tags**: `ssh`, `swiftpm`, `xcframework`, `libssh2`, `swift-nio-ssh`

---

## 1. Context

[DESIGN.md §4.1](../DESIGN.md) describes two SSH engines:

- **Engine A** runs in-process in Swift. It targets 90% of use cases with low latency, stable connections, and low resource usage.
- **Engine B** runs `Process(/usr/bin/ssh)` for complex `ssh_config` files, GSSAPI, FIDO hardware keys, and other cases that require the system client.

This decision selects an implementation for engine A. Engine B already uses the system `/usr/bin/ssh`.

The minimum feature set derives from [DESIGN.md §2.1, requirement F1](../DESIGN.md).

| ID | Feature | Use |
| --- | --- | --- |
| A1 | SSH2 handshake and `password` or `publickey` authentication | All authentication flows |
| A2 | `direct-tcpip` channel | Local Forward (-L) |
| A3 | `tcpip-forward` global request + `forwarded-tcpip` channel | Remote Forward (-R) |
| A4 | Successive `direct-tcpip` channels for SOCKS5 connections | Dynamic Forward (-D) |
| A5 | `keepalive_send()` or equivalent | Detect lost connections |
| A6 | Host-key verification with SHA-256 fingerprints and known_hosts | Trust on first use |
| A7 | Modern algorithms (Ed25519, ECDSA, AES-GCM, chacha20-poly1305) and common RSA variants (ssh-rsa, rsa-sha2-256/512) | Compatibility with production sshd installations |

## 2. Decision drivers

The drivers were listed in priority order.

- **DD-1 · macOS sandbox compatibility.** Outbound connections must work inside App Sandbox.
- **DD-2 · Long-term maintenance.** The project was expected to run for at least three years with limited maintainer time. Dependencies must be actively maintained.
- **DD-3 · Coverage.** Support local, remote, and dynamic forwards, with a path to ProxyJump.
- **DD-4 · Distribution and CocoaPods EOL.** The CocoaPods announcement scheduled Trunk to become read-only across platforms on **2026-12-02**. The team considered CocoaPods-only distribution a long-term risk and required a reliable SwiftPM path.
- **DD-5 · Binary dependency control.** Identify whether dependencies ship as source, an xcframework, or a system library, and keep builds reproducible.
- **DD-6 · License compatibility.** MIT, BSD, and Apache-2.0 meet the project's requirements. The project ruled out GPL dependencies because of their implications for distributing the app.
- **DD-7 · Spike effort.** Demonstrate local forwarding within the **two days** budgeted in [PLAN.md S1 T1.2](../PLAN.md).

## 3. Options considered

### Option A · `NMSSH` (via CocoaPods / Carthage)

- The last commit in the official `NMSSH/NMSSH` repository was **April 2017**, almost nine years before the review.
- The main fork, `stuartcarnie/NMSSH`, last changed in July 2020.
- Bundled OpenSSL and libssh2 binaries with an Objective-C API.
- Distributed through CocoaPods and Carthage only, with **no SwiftPM support**.
- License: MIT

### Option B · `Frugghi/SwiftSH` (via CocoaPods / Carthage)

- Swift wrapper for libssh2.
- At review time the repository had 36 commits, 198 stars, and 25 open issues, with no substantial update in almost three years.
- Distributed through CocoaPods and Carthage only.
- Builds libssh2 with bundled iSSH2 scripts and outdated bitcode settings.
- License: MIT

### Option C · `apple/swift-nio-ssh` with optional `orlandos-nl/Citadel`

- Apple's pure Swift SSH implementation built on SwiftNIO.
- Actively maintained at review time, with 23 tags, Swift 6 support, and a latest commit dated 2026-06-24 (#238).
- Native `directTCPIP` and `forwardedTCPIP` channels cover A2 and A3.
- Citadel adds a higher-level API and an SFTP client.
- Algorithm support was limited to modern options such as Ed25519, ECDSA on NIST curves, AES-GCM, and x25519. The evaluation found no support for ssh-rsa, rsa-sha2-*, 3DES, or chacha20-poly1305.
- Native SwiftPM distribution.
- License: Apache-2.0

### Option D · `libssh2` via `DimaRU/Libssh2Prebuild` (SwiftPM binaryTarget xcframework)

- The initial evaluation described libssh2 1.11.1 (June 2025) with a Terrapin CVE-2023-48795 fix, chacha20-poly1305, and rsa-sha2 certificate authentication. See the version correction below.
- The initial evaluation listed an OpenSSL 3.5 backend and macOS x86_64 and arm64 support.
- `DimaRU/Libssh2Prebuild` provides a SwiftPM-compatible `Package.swift` `binaryTarget`. The [migueldeicaza fork](https://github.com/migueldeicaza/Libssh2Prebuild) was last updated on 2026-04-20 at the time of review.
- Implement Swift wrappers (`LibSSH2Session`, `LibSSH2Channel`, and `LibSSH2ForwardListener`) in [Sources/SSH](https://github.com/puqingruiClaw/MyTunnel/tree/dbbb813fa3a961cdab3e093c7c66e2c486493954/Sources/SSH).
- Compatible licenses: BSD-3 for libssh2 and Apache-2.0 for OpenSSL.

## 4. Scoring

Scores range from **1 (poor) to 5 (excellent)**. Weights reflect the decision drivers.

| Driver | Weight | A NMSSH | B SwiftSH | C swift-nio-ssh | D libssh2 xcframework |
| --- | :-: | :-: | :-: | :-: | :-: |
| DD-1 Sandbox compatibility | 3 | 5 | 5 | 5 | 5 |
| DD-2 Long-term maintenance | 5 | **1** | **2** | 5 | 4 |
| DD-3 Coverage (Local/Remote/Dynamic/ProxyJump) | 5 | 4 | 3 | 3 (no ssh-rsa) | **5** |
| DD-4 SwiftPM and independence from CocoaPods | 4 | **1** | **1** | 5 | 5 |
| DD-5 Control over binary delivery | 3 | 3 | 3 | 5 | 4 |
| DD-6 License | 2 | 5 | 5 | 5 | 5 |
| DD-7 Spike effort (2 days) | 3 | 3 | 3 | 3 | 4 |
| **Weighted total** | — | **62** | **59** | **93** | **106** |

## 5. Decision

**Adopt option D.** Integrate libssh2 1.11.x through the `DimaRU/Libssh2Prebuild` SwiftPM binary target and implement engine A as a thin Swift wrapper in [Sources/SSH](https://github.com/puqingruiClaw/MyTunnel/tree/dbbb813fa3a961cdab3e093c7c66e2c486493954/Sources/SSH).

The team also agreed to the following:

1. Keep swift-nio-ssh as a candidate for ADR-003. Reconsider migration or a second backend if Apple adds ssh-rsa/rsa-sha2 support or the project drops legacy algorithms.
2. Exclude NMSSH and SwiftSH because of stalled maintenance and the approaching end of CocoaPods publishing.
3. Have the Swift wrapper implement the `SSHEngine` protocol from [DESIGN.md §4.2](../DESIGN.md) so a future swift-nio-ssh backend can plug in.

### Version pins

| Component | Version policy |
| --- | --- |
| `DimaRU/Libssh2Prebuild` | `.exact("1.11.0-OpenSSL-1-1-1w")` |
| Upstream libssh2 | 1.11.0, the baseline for Libssh2Prebuild 1.11.0-OpenSSL-1-1-1w |
| OpenSSL backend | 1.1.1w, bundled by Libssh2Prebuild |

> **Upstream version correction recorded during T1.2 integration on 2026-07-29.**
> The initial claim of “libssh2 1.11.1 + OpenSSL 3.5” had not been verified.
> The latest `DimaRU/Libssh2Prebuild` release found during integration was [`1.11.0-OpenSSL-1-1-1w`](https://github.com/DimaRU/Libssh2Prebuild/releases/tag/1.11.0-OpenSSL-1-1-1w), dated 2024-01-10, with libssh2 1.11.0 and OpenSSL 1.1.1w. The choice of libssh2 stood. The team recorded these implications and follow-up actions:
>
> 1. **Terrapin (CVE-2023-48795).** The original ADR assessed the risk as resolved in libssh2 1.11.0, citing the [libssh2 1.11.0 release notes](https://libssh2.org/changes.html#1.11.0) dated 2023-05-30.
> 2. **OpenSSL 1.1.1w lifecycle.** OpenSSL 1.1.1 reached end of life on **2023-09-11**. Version 1.1.1w, released that day, was its final public upstream patch. The team identified a medium-term risk that the bundled version would receive no updates for future CVEs and set out these actions:
>    - a. Use the existing tag for M0–M1 so the spike can proceed.
>    - b. Before S1 ends, check whether the [migueldeicaza fork](https://github.com/migueldeicaza/Libssh2Prebuild) or another maintainer ships an OpenSSL 3.x variant.
>    - c. If none is available by M2, open ADR-004 on integrating vendored libssh2 and OpenSSL 3 from source, and prepare option D-2 under [§7 Rollback](#7-rollback).
>    - d. The risk register in [PLAN.md §12](../PLAN.md) includes R1-b, “OpenSSL 1.1.1 EOL.”

### Why the team declined swift-nio-ssh

The implementation had active maintenance and a straightforward distribution path, but lacked `ssh-rsa` and `rsa-sha2-256/512` host-key support ([apple/swift-nio-ssh#41](https://github.com/apple/swift-nio-ssh/issues/41) and related issues). Many intended users still had RSA-2048 host keys, especially on private clouds and older CentOS/RHEL servers. Failing the first connection to those systems conflicted with the [target user requirements](../DESIGN.md), so the team prioritized compatibility and chose libssh2.

## 6. Consequences

### Benefits

- The team expected a high first-connection success rate because the supported algorithms largely overlapped with OpenSSH.
- SwiftPM distribution fits the existing [Package.swift](https://github.com/puqingruiClaw/MyTunnel/blob/dbbb813fa3a961cdab3e093c7c66e2c486493954/Package.swift) dependency model and requires no CocoaPods installation.
- The original assessment considered libssh2 1.11.0 to meet its Terrapin security baseline. It separately flagged OpenSSL 1.1.1 EOL in the version correction above.
- The `SSHEngine` abstraction permits engine B, swift-nio-ssh, or another backend to coexist with or replace the chosen implementation.

### Costs and follow-up work

- **C API bridge.** Swift must handle `OpaquePointer` values, byte buffers, and error codes. Concentrate this code in [Sources/SSH/LibSSH2Bridge.swift](https://github.com/puqingruiClaw/MyTunnel/tree/dbbb813fa3a961cdab3e093c7c66e2c486493954/Sources/SSH) and target at least 80% test coverage.
- **Binary verification.** Libssh2Prebuild distributes a ZIP and checksum through GitHub Releases. Pin the URL and checksum for the [Package.swift](https://github.com/puqingruiClaw/MyTunnel/blob/dbbb813fa3a961cdab3e093c7c66e2c486493954/Package.swift) dependency in the lockfile. Fork a recovery mirror at `puqingruiClaw/Libssh2Prebuild-mirror` before S1 ends.
- **App size.** The initial estimate for OpenSSL 3.5 was about 4–5 MB. The team accepted this within the v1.0 target of less than 15 MB total.
- **App Sandbox and static OpenSSL.** Declare `com.apple.security.network.client` in `.entitlements`. The binary target is a static .a library, so additional dylib checks do not apply.

### Other implications

- The team accepted an estimated 800–1,200 lines of Swift wrapper code, primarily in [Sources/SSH](https://github.com/puqingruiClaw/MyTunnel/tree/dbbb813fa3a961cdab3e093c7c66e2c486493954/Sources/SSH).
- Reopen the decision in a new ADR if libssh2 development stalls for more than 12 months with a CVE unresolved.

## 7. Rollback

If the [PLAN.md S1 T1.2](../PLAN.md) libssh2 spike cannot demonstrate local forwarding in **two days plus half a day of buffer**:

1. Activate the `[R1]` contingency in [PLAN.md §12 R1](../PLAN.md).
2. Switch to **option D-2**. Vendor libssh2 source in `Sources/CLibssh2` and build it with SwiftPM `SystemLibrary` and `cSetting(.headerSearchPath)`.
3. If that also fails, switch to **option C, swift-nio-ssh**, temporarily accept the ssh-rsa gap, and record it in ADR-003.
4. Engine B (system `ssh`) remains available for MVP scenarios so users can keep working.

## 8. Implementation checklist for T1.2 and T1.4

- [ ] Add this dependency to [Package.swift](https://github.com/puqingruiClaw/MyTunnel/blob/dbbb813fa3a961cdab3e093c7c66e2c486493954/Package.swift):
      `.package(url: "https://github.com/DimaRU/Libssh2Prebuild.git", .upToNextMinor(from: "1.11.0"))`
- [ ] Add the `CSSH` product to the [MyTunnelSSH target](https://github.com/puqingruiClaw/MyTunnel/blob/dbbb813fa3a961cdab3e093c7c66e2c486493954/Package.swift).
- [ ] Create [Sources/SSH/LibSSH2Session.swift](https://github.com/puqingruiClaw/MyTunnel/tree/dbbb813fa3a961cdab3e093c7c66e2c486493954/Sources/SSH) with a minimal `spikeConnect(host:port:user:password:)` and local forwarding.
- [ ] Define the engine protocol in [Sources/SSH/SSHEngine.swift](https://github.com/puqingruiClaw/MyTunnel/tree/dbbb813fa3a961cdab3e093c7c66e2c486493954/Sources/SSH).
- [ ] Add three spike tests in [Tests/MyTunnelTests](https://github.com/puqingruiClaw/MyTunnel/tree/dbbb813fa3a961cdab3e093c7c66e2c486493954/Tests/MyTunnelTests) for connection, local forwarding, and reconnecting after failure.
- [ ] Fork `DimaRU/Libssh2Prebuild` into a project-owned account as a recovery mirror.
- [ ] Add the `network.client` permission to the [entitlements](https://github.com/puqingruiClaw/MyTunnel/tree/dbbb813fa3a961cdab3e093c7c66e2c486493954/Sources/App).

## 9. References

- [DimaRU/Libssh2Prebuild README](https://github.com/DimaRU/Libssh2Prebuild)
- [libssh2 1.11.1 Release Notes (2025-06)](https://www.libssh2.org/)
- [apple/swift-nio-ssh](https://github.com/apple/swift-nio-ssh)
- [Frugghi/SwiftSH](https://github.com/Frugghi/SwiftSH)
- [NMSSH/NMSSH](https://github.com/NMSSH/NMSSH)
- [CocoaPods end-of-life announcement](https://blog.cocoapods.org/CocoaPods-Support-Plans/)
- [CVE-2023-48795 Terrapin Attack](https://terrapin-attack.com/)
