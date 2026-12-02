# MyTunnel development plan (v1.0)

> This plan dates from the Swift Beta. ADR-002 is referenced in the plan but was absent from that version of the repository.

> Design reference: [DESIGN.md](DESIGN.md)
> Team: 1–2 people. Planning units: sprints and user stories. Target: v1.0. Development environment: local macOS with Xcode 15+.
> Start date: 2026-07-29. Planned duration: **12 weeks (three months)**.

---

## 0. Overview

The rolling sprint plan allocates **11 weeks to development and one week as a buffer**.

| Sprint | Milestone | Week | Goal | Deliverable |
| --- | --- | --- | --- | --- |
| S0 | Preparation | W0 (half week) | Environment, repository, scaffolding | Runnable app shell |
| S1 | M0 · Technical validation | W1 | Validate forwarding with libssh2 and system ssh | Two working prototypes |
| S2 | M1 · MVP α | W2–W3 | Main window and manual local forwarding | Internal alpha |
| S3 | M1 · MVP β | W4 | Remote and dynamic forwarding, public-key authentication | Internal beta |
| S4 | M2 · Beta α | W5–W6 | Menu bar, reconnection, ProxyJump | Limited rollout |
| S5 | M2 · Beta β | W7 | ~/.ssh/config import, notifications, log UI | Feature-complete beta |
| S6 | M3 · RC | W8–W9 | Touch ID, import/export, localization, Sparkle | Release candidate |
| S7 | M3 · GA | W10 | Notarization, DMG, Homebrew Cask | **v1.0 GA** |
| S8 | Buffer | W11 | Fixes, performance, documentation | v1.0.1 patch |

> Suggested cadence: 30 minutes for planning on Mondays and 30 minutes for a demo and retrospective on Fridays. A solo developer can use a 15-minute Sunday evening review.

---

## 1. Sprint plan

### Sprint 0 · Preparation (W0, 3 days)

#### Goal
Establish a project that can be built, tested, and extended incrementally.

#### User Stories
- **S0-1** As a developer, I can launch an empty menu bar app from the initialized Xcode project with `⌘R`.
- **S0-2** As a developer, I have `.gitignore`, `.editorconfig`, and `SwiftLint` rules in the repository.
- **S0-3** As a developer, I get a CI lint and build result on every push.

#### Tasks
| ID | Task | Estimate | Acceptance criteria |
| --- | --- | --- | --- |
| T0.1 | Create the `MyTunnel` Xcode project (SwiftUI macOS app, originally targeting macOS 13). | 0.5d | `App/MyTunnelApp.swift` exists and compiles. |
| T0.2 | Create the [module layout](https://github.com/puqingruiClaw/MyTunnel/blob/dbbb813fa3a961cdab3e093c7c66e2c486493954/DESIGN.md#L184-L220). | 0.5d | `UI/`, `Domain/`, `SSH/`, `Persistence/`, `Platform/`, and `Tests/` exist. |
| T0.3 | Integrate SwiftLint, SwiftFormat, and a pre-commit hook. | 0.5d | The `lint` command passes. |
| T0.4 | Configure GitHub Actions for lint, build, and unit tests. | 0.5d | The main branch has a green CI badge. |
| T0.5 | Add SwiftLog and Sparkle 2 through Package.swift or SPM. | 0.5d | `xcodebuild` resolves dependencies. |
| T0.6 | Create `CHANGELOG.md` and optionally `CONTRIBUTING.md`. | 0.5d | The documents exist. |

#### Deliverables
- A runnable app shell with a placeholder menu bar icon.
- Passing CI.

#### Dependencies
- None. This sprint starts the project.

---

### Sprint 1 · Technical validation (M0, W1)

#### Goal
Demonstrate that the two engines can establish real SSH forwarding before building the MVP.

#### User Stories
- **S1-1** As a developer, I can connect to `test-sshd` with a libssh2 CLI prototype and forward `-L 8080:localhost:80`.
- **S1-2** As a developer, I can launch `/usr/bin/ssh -D 1080` with a Swift `Process` wrapper and observe success on stderr.
- **S1-3** As a developer, I can start a local sshd test container with one command.

#### Tasks
| ID | Task | Estimate | Acceptance criteria |
| --- | --- | --- | --- |
| T1.1 | Write `docker-compose.test.yml` for a test OpenSSH container on port 2222 with a preconfigured user and key. | 0.5d | Completed 2026-07-29. See [docker-compose.test.yml](https://github.com/puqingruiClaw/MyTunnel/blob/dbbb813fa3a961cdab3e093c7c66e2c486493954/docker-compose.test.yml) and [Tests/Fixtures/](https://github.com/puqingruiClaw/MyTunnel/blob/dbbb813fa3a961cdab3e093c7c66e2c486493954/Tests/Fixtures/README.md). The local smoke command `make sshd-up && make sshd-smoke` returned `hello-from-mytunnel-test` (2026-07-29, 23:xx). |
| T1.2 | Integrate libssh2 using vcpkg, an xcframework, or a source build and exercise `handshake + userauth_password + channel_direct_tcpip`. | 2d | Completed 2026-07-29. [Sources/SSH/LibSSH2Engine.swift](https://github.com/puqingruiClaw/MyTunnel/blob/dbbb813fa3a961cdab3e093c7c66e2c486493954/Sources/SSH/LibSSH2Engine.swift) implements `spikeConnect()`. `MYTUNNEL_RUN_LIVE_SSHD=1 swift test` passed 26/26. `testLiveHandshakeAgainstDockerSSHD` checked that the ED25519 fingerprint `SHA256:AuYmQJm1D3zoCA3Fjj0vC443xVSD+l6e/RHo4ExWHe0` matched [Tests/Fixtures/known_hosts](https://github.com/puqingruiClaw/MyTunnel/blob/dbbb813fa3a961cdab3e093c7c66e2c486493954/Tests/Fixtures/known_hosts) (2026-07-29 23:58). |
| T1.3 | Build a minimal `SystemSSHEngine` using `Process`, argument construction, and stderr parsing. | 1d | Completed 2026-07-29. [Sources/SSH/SystemSSHEngine.swift](https://github.com/puqingruiClaw/MyTunnel/blob/dbbb813fa3a961cdab3e093c7c66e2c486493954/Sources/SSH/SystemSSHEngine.swift) implements `spikeDynamic()` and pure functions `buildArguments` and `parseStderrLine`. `testLiveDynamicForwardAgainstDockerSSHD` started SOCKS5 with `-D 11080`. The nginx target had no host port, and `curl --socks5-hostname 127.0.0.1:11080 http://mytunnel-test-target/` returned `HTTP=200 size=615` (2026-07-30 00:00). |
| T1.4 | Record the Swift wrapper choice (NMSSH, SwiftSH, swift-nio-ssh, or a libssh2 binary target) in ADR-001. | 0.5d | Completed 2026-07-29. [docs/adr/001-ssh-wrapper.md](adr/001-ssh-wrapper.md) selects libssh2 via `DimaRU/Libssh2Prebuild`. |
| T1.5 | Write three minimal unit tests for the two prototypes. | 0.5d | Completed 2026-07-30 with four targeted additions. `testEventStreamFinishesAfterFailedConnect` checks for hanging subscribers. `testLiveHandshakeAgainstDockerSSHD` adds an ECDSA regression assertion for [method_pref](https://github.com/puqingruiClaw/MyTunnel/blob/dbbb813fa3a961cdab3e093c7c66e2c486493954/Sources/SSH/LibSSH2Engine.swift#L68-L73). `testBuildArgumentsWithoutForwardsProducesNoForwardFlags` protects handshake-only operation. `testParseStderrLineHandlesCRLFAndLeadingWhitespace` covers actual stderr formatting. `MYTUNNEL_RUN_LIVE_SSHD=1 swift test` passed 29/29. |

#### Deliverables
- Two runnable prototypes.
- ADR-001.
- Scripts for the sshd test container.

#### Dependencies
- S0 complete.

#### Risks
- Building libssh2 on Apple Silicon may take longer. Reserve half a day.

---

### Sprint 2 · MVP α (first half of M1, W2–W3)

#### Goal
Build the main window and data model and manually connect one local forward.

#### User Stories
- **S2-1** As a user, I can see all my tunnels in the main window list.
- **S2-2** As a user, I can click “+” to add a local forward with a name, host, port, user, password, local port, destination host, and destination port.
- **S2-3** As a user, I can toggle a tunnel with the power button at the end of its row and see the status indicator change.
- **S2-4** As a user, I can store my password in Keychain and reuse it after restarting.

#### Tasks
| ID | Task | Estimate | Delivery |
| --- | --- | --- | --- |
| T2.1 | Define SwiftData entities (see [entity design](https://github.com/puqingruiClaw/MyTunnel/blob/dbbb813fa3a961cdab3e093c7c66e2c486493954/DESIGN.md#L254-L314)). | 1d | Completed 2026-07-30. Added [Sources/Domain/Models/](https://github.com/puqingruiClaw/MyTunnel/tree/dbbb813fa3a961cdab3e093c7c66e2c486493954/Sources/Domain/Models) with [Tunnel](https://github.com/puqingruiClaw/MyTunnel/blob/dbbb813fa3a961cdab3e093c7c66e2c486493954/Sources/Domain/Models/Tunnel.swift), [HostAlias](https://github.com/puqingruiClaw/MyTunnel/blob/dbbb813fa3a961cdab3e093c7c66e2c486493954/Sources/Domain/Models/HostAlias.swift), and [Tag](https://github.com/puqingruiClaw/MyTunnel/blob/dbbb813fa3a961cdab3e093c7c66e2c486493954/Sources/Domain/Models/Tag.swift) as `@Model` entities, [TunnelValueTypes](https://github.com/puqingruiClaw/MyTunnel/blob/dbbb813fa3a961cdab3e093c7c66e2c486493954/Sources/Domain/Models/TunnelValueTypes.swift) with Codable `ForwardBinding` and `ForwardBindingCodec`, and aggregate [TunnelSchema](https://github.com/puqingruiClaw/MyTunnel/blob/dbbb813fa3a961cdab3e093c7c66e2c486493954/Sources/Domain/Models/TunnelSchema.swift). Updated `Package.swift` to `.macOS(.v14)` for SwiftData. All nine [TunnelModelTests](https://github.com/puqingruiClaw/MyTunnel/blob/dbbb813fa3a961cdab3e093c7c66e2c486493954/Tests/MyTunnelTests/TunnelModelTests.swift) passed (`swift test --disable-sandbox`: 38/38, two skipped). SwiftData to-many relationships leave `jumpChain` unordered. See the [jump-chain note](https://github.com/puqingruiClaw/MyTunnel/blob/dbbb813fa3a961cdab3e093c7c66e2c486493954/Sources/Domain/Models/Tunnel.swift#L25-L37) and T2.3. |
| T2.2 | Implement `SwiftDataStore` and basic CRUD. | 1d | Completed 2026-07-30. [Sources/Domain/Persistence/SwiftDataStore.swift](https://github.com/puqingruiClaw/MyTunnel/blob/dbbb813fa3a961cdab3e093c7c66e2c486493954/Sources/Domain/Persistence/SwiftDataStore.swift) uses a `public actor` with `ModelContainer` and an exclusive `ModelContext`. Its `async` APIs create, fetch, update, delete, and list tunnels (newest updatedAt first), plus `createHost/fetchHosts/deleteHost`, `upsertTag/fetchTags/deleteTag`, and `counts`. [StoreError](https://github.com/puqingruiClaw/MyTunnel/blob/dbbb813fa3a961cdab3e093c7c66e2c486493954/Sources/Domain/Persistence/SwiftDataStore.swift#L7-L26) maps errors to `.notFound / .invalidPath / .persistenceFailed`. `defaultStoreURL()` resolves to `~/Library/Application Support/MyTunnel/store.sqlite`, and `inMemory()` creates test stores. All nine [SwiftDataStoreTests](https://github.com/puqingruiClaw/MyTunnel/blob/dbbb813fa3a961cdab3e093c7c66e2c486493954/Tests/MyTunnelTests/SwiftDataStoreTests.swift) passed, including serialization of 50 concurrent writes. `swift test --disable-sandbox`: 47/47 passed, two skipped. |
| T2.3 | Implement `KeychainStore` with `kSecClassGenericPassword` and resolve T2.1 `jumpChain` ordering. | 0.5d | Completed 2026-07-30. [Sources/Platform/KeychainStore.swift](https://github.com/puqingruiClaw/MyTunnel/blob/dbbb813fa3a961cdab3e093c7c66e2c486493954/Sources/Platform/KeychainStore.swift) exposes `public struct KeychainStore` synchronously using Security's thread-safe APIs: `set` upserts, `get` throws `.notFound` on a miss, plus `delete`, `exists`, `setString`, and `getString`. `KeychainError` maps OSStatus to `.notFound / .duplicateItem / .unhandled(status:, message:)`. The default service from [DESIGN §5.2](https://github.com/puqingruiClaw/MyTunnel/blob/dbbb813fa3a961cdab3e093c7c66e2c486493954/DESIGN.md#L319-L319) is `com.mytunnel.app`. The file-based keychain works for unsigned `swift test` bundles without entitlements, where Data Protection Keychain returns `-34018`. See the [class note](https://github.com/puqingruiClaw/MyTunnel/blob/dbbb813fa3a961cdab3e093c7c66e2c486493954/Sources/Platform/KeychainStore.swift), to be revisited after T7.1 signing. Eleven [KeychainStoreTests](https://github.com/puqingruiClaw/MyTunnel/blob/dbbb813fa3a961cdab3e093c7c66e2c486493954/Tests/MyTunnelTests/KeychainStoreTests.swift) cover CRUD, upserts, misses, existence, binary data, 4 KiB payloads, UTF-8, and account/service isolation. Option B adds [Tunnel.jumpChainOrderData](https://github.com/puqingruiClaw/MyTunnel/blob/dbbb813fa3a961cdab3e093c7c66e2c486493954/Sources/Domain/Models/Tunnel.swift) and computed [orderedJumpChain](https://github.com/puqingruiClaw/MyTunnel/blob/dbbb813fa3a961cdab3e093c7c66e2c486493954/Sources/Domain/Models/Tunnel.swift) with O(n) lookup, dropping dangling UUIDs and appending unlisted members. [setJumpChain(_:)](https://github.com/puqingruiClaw/MyTunnel/blob/dbbb813fa3a961cdab3e093c7c66e2c486493954/Sources/Domain/Models/Tunnel.swift) is the sole setter, [SwiftDataStore.setJumpChain(tunnelID:hosts:)](https://github.com/puqingruiClaw/MyTunnel/blob/dbbb813fa3a961cdab3e093c7c66e2c486493954/Sources/Domain/Persistence/SwiftDataStore.swift) updates transactionally, and [JumpChainOrderCodec](https://github.com/puqingruiClaw/MyTunnel/blob/dbbb813fa3a961cdab3e093c7c66e2c486493954/Sources/Domain/Models/Tunnel.swift) handles corrupt data like [ForwardBindingCodec](https://github.com/puqingruiClaw/MyTunnel/blob/dbbb813fa3a961cdab3e093c7c66e2c486493954/Sources/Domain/Models/TunnelValueTypes.swift). Five more tests cover ordering, dangling UUIDs, legacy records, deduplication, and transactions. `swift test --disable-sandbox`: **63/63 passed, two skipped**. |
| T2.4 | `CredentialService` for keychain access and password prompts. | 0.5d | Completed 2026-07-30. In [Sources/Domain/CredentialService.swift](https://github.com/puqingruiClaw/MyTunnel/blob/dbbb813fa3a961cdab3e093c7c66e2c486493954/Sources/Domain/CredentialService.swift), `public actor CredentialService` serializes credential reads for a tunnel to avoid repeated prompts on concurrent reconnects. [SwiftDataStore](https://github.com/puqingruiClaw/MyTunnel/blob/dbbb813fa3a961cdab3e093c7c66e2c486493954/Sources/Domain/Persistence/SwiftDataStore.swift) supplies tunnel, host, and auth metadata, [KeychainStore](https://github.com/puqingruiClaw/MyTunnel/blob/dbbb813fa3a961cdab3e093c7c66e2c486493954/Sources/Platform/KeychainStore.swift) supplies secrets, and the result is [SSHCredential](https://github.com/puqingruiClaw/MyTunnel/blob/dbbb813fa3a961cdab3e093c7c66e2c486493954/Sources/SSH/SSHEngine.swift#L17-L20). [fetchCredential(tunnelID:)](https://github.com/puqingruiClaw/MyTunnel/blob/dbbb813fa3a961cdab3e093c7c66e2c486493954/Sources/Domain/CredentialService.swift) supports `.password / .publicKey(passphraseInKeychain: Bool)`. At this stage `.agent / .keyboardInteractive` throws `.configurationInvalid`. `storePassword / storePassphrase` upserts, and `forgetSecret` ignores a missing item. Inject a Sendable [CredentialPromptProviding](https://github.com/puqingruiClaw/MyTunnel/blob/dbbb813fa3a961cdab3e093c7c66e2c486493954/Sources/Domain/CredentialService.swift) to prompt without UI dependencies. Cancellation throws `.userCancelled` and headless operation without a provider throws `.configurationInvalid`. On a miss, prompt and cache the result. A failed cache write only logs a warning. [CredentialAccountKey](https://github.com/puqingruiClaw/MyTunnel/blob/dbbb813fa3a961cdab3e093c7c66e2c486493954/Sources/Domain/CredentialService.swift) defines `ssh:<user>@<host>:<port>` and `passphrase:<host>@<ref>`. [CredentialServiceError](https://github.com/puqingruiClaw/MyTunnel/blob/dbbb813fa3a961cdab3e093c7c66e2c486493954/Sources/Domain/CredentialService.swift) normalizes four errors: `.hostMissing(tunnelID:) / .configurationInvalid(reason:) / .userCancelled / .underlying(Error)`. Thirteen [CredentialServiceTests](https://github.com/puqingruiClaw/MyTunnel/blob/dbbb813fa3a961cdab3e093c7c66e2c486493954/Tests/MyTunnelTests/CredentialServiceTests.swift) cover password hits, prompt/write/reuse, missing providers, keys with and without passphrases, missing identity or keychain reference, unsupported agent and keyboard-interactive methods, missing host, store/fetch/forget, cancellation, and account formats. `swift test --disable-sandbox`: **76/76 passed, two skipped**. |
| T2.5 | Define the `SSHEngine` protocol and prepare `LibSSH2Engine` for production. | 2d | Completed 2026-07-30. [Sources/SSH/LibSSH2Engine.swift](https://github.com/puqingruiClaw/MyTunnel/blob/dbbb813fa3a961cdab3e093c7c66e2c486493954/Sources/SSH/LibSSH2Engine.swift) changed from `final class @unchecked Sendable` to `public actor` to serialize connect, disconnect, and event emission. `disconnect()` is idempotent using `isDisconnected` and `eventStreamFinished`. `deinit` frees synchronously to avoid scheduling work after destruction. Local forwarding now pumps traffic: [startLocalForward](https://github.com/puqingruiClaw/MyTunnel/blob/dbbb813fa3a961cdab3e093c7c66e2c486493954/Sources/SSH/LibSSH2Engine.swift) calls `makeListenerSocket` (bind/listen/SO_REUSEADDR), then `runAcceptLoop` (blocking accept exits on EBADF after close). Each inbound `pumpInbound` task opens a channel with `libssh2_channel_direct_tcpip_ex`. `bidirectionalPump` runs two grouped tasks under an NSLock with `first-to-finish cancel all` semantics. Failure emits [.forwardClosed](https://github.com/puqingruiClaw/MyTunnel/blob/dbbb813fa3a961cdab3e093c7c66e2c486493954/Sources/SSH/SSHEngine.swift). [ActiveForward.stop()](https://github.com/puqingruiClaw/MyTunnel/blob/dbbb813fa3a961cdab3e093c7c66e2c486493954/Sources/SSH/LibSSH2Engine.swift) closes listeners and cancels pumps. `libssh2_keepalive_config(want_reply=1, interval=keepAliveInterval)` configures keepalive and `keepAliveTask` periodically calls `libssh2_keepalive_send` until disconnect. [SSHConnectionConfig.hostKeyPolicy](https://github.com/puqingruiClaw/MyTunnel/blob/dbbb813fa3a961cdab3e093c7c66e2c486493954/Sources/SSH/SSHEngine.swift) defaults to `.allowAny` for compatibility. After handshake and before fingerprint emission, `.custom` returning `.reject` throws `.hostKeyMismatch`. Known-host storage and interactive acceptance were left for T2.6. Dynamic and remote forwards still report `.notImplemented(reason:)` until T3.1. If `connect(_:)` fails partway, [failAndFinish(_:)](https://github.com/puqingruiClaw/MyTunnel/blob/dbbb813fa3a961cdab3e093c7c66e2c486493954/Sources/SSH/LibSSH2Engine.swift) emits `.failed(error)`, frees resources, and finishes the stream. Subsequent disconnect is harmless. `connect after disconnect` requires a fresh instance. `nonisolated` keeps `identifier`, `events`, `eventStream`, and `eventContinuation` synchronously accessible, preserving `let stream = engine.events` from T1.5. Five new [LibSSH2EngineTests](https://github.com/puqingruiClaw/MyTunnel/blob/dbbb813fa3a961cdab3e093c7c66e2c486493954/Tests/MyTunnelTests/LibSSH2EngineTests.swift) cover repeated disconnect, a single disconnected event, reuse throwing `.unexpected`, live host-key rejection throwing `.hostKeyMismatch`, and the BSD loopback accept/pump contract. `swift test --disable-sandbox`: **81/81 passed, three skipped**. `GetDiagnostics` reported zero errors. |
| T2.6 | `ConnectionSupervisor` actor and [state machine](https://github.com/puqingruiClaw/MyTunnel/blob/dbbb813fa3a961cdab3e093c7c66e2c486493954/DESIGN.md#L230-L248). | 1.5d | Completed 2026-07-30. [Sources/Domain/Supervisor/](https://github.com/puqingruiClaw/MyTunnel/tree/dbbb813fa3a961cdab3e093c7c66e2c486493954/Sources/Domain/Supervisor) mirrors the five states in [DESIGN §4.4](https://github.com/puqingruiClaw/MyTunnel/blob/dbbb813fa3a961cdab3e093c7c66e2c486493954/DESIGN.md#L230-L248). [TunnelRuntimeState](https://github.com/puqingruiClaw/MyTunnel/blob/dbbb813fa3a961cdab3e093c7c66e2c486493954/Sources/Domain/Supervisor/TunnelRuntimeState.swift) represents `.disconnected / .connecting / .connected / .reconnecting(attempt, nextAt, lastError) / .failed(err, attempts)` and conforms to Equatable and Sendable for transition assertions. [SupervisorEvent](https://github.com/puqingruiClaw/MyTunnel/blob/dbbb813fa3a961cdab3e093c7c66e2c486493954/Sources/Domain/Supervisor/TunnelRuntimeState.swift) includes state changes, forwarded engine events, retry scheduling, and give-up events. The UI can consume `stateChanged` while diagnostics see everything. The default ReconnectPolicy implementation [ExponentialBackoffPolicy](https://github.com/puqingruiClaw/MyTunnel/blob/dbbb813fa3a961cdab3e093c7c66e2c486493954/Sources/Domain/Supervisor/ReconnectPolicy.swift) uses `base=1, max=60, jitterRatio=0.2` to meet [PLAN T4.3](https://github.com/puqingruiClaw/MyTunnel/blob/dbbb813fa3a961cdab3e093c7c66e2c486493954/PLAN.md#L172-L172), with jitter to stagger clients. An exhaustive switch handles nonretryable `.hostKeyMismatch / .authenticationFailed / .libraryNotAvailable / .notImplemented`. `maxRetries==0` means unlimited as documented in [Tunnel.maxRetries](https://github.com/puqingruiClaw/MyTunnel/blob/dbbb813fa3a961cdab3e093c7c66e2c486493954/Sources/Domain/Models/Tunnel.swift#L50-L51). Tests can inject the RNG. Pure [SSHConfigBuilder](https://github.com/puqingruiClaw/MyTunnel/blob/dbbb813fa3a961cdab3e093c7c66e2c486493954/Sources/Domain/Supervisor/SSHConfigBuilder.swift) maps `Tunnel+HostAlias+ForwardBinding+SSHCredential → SSHConnectionConfig`, trims hostnames, validates ports and destinations for `.local/.remote`, and requires a positive listen port for `.dynamic`. Configuration errors [SSHConfigBuildError](https://github.com/puqingruiClaw/MyTunnel/blob/dbbb813fa3a961cdab3e093c7c66e2c486493954/Sources/Domain/Supervisor/SSHConfigBuilder.swift) (`.hostMissing / .invalidEndpoint / .invalidBinding / .invalidPort`) are distinct from runtime `SSHEngineError`. The [ConnectionSupervisor](https://github.com/puqingruiClaw/MyTunnel/blob/dbbb813fa3a961cdab3e093c7c66e2c486493954/Sources/Domain/Supervisor/ConnectionSupervisor.swift) actor exposes `public nonisolated let tunnelID / events` synchronously. `start()/stop()/retryNow()` are idempotent: ignore duplicate starts and idle stops, and retry only from `.reconnecting/.failed`. `stop()` waits for cleanup: `wakeBackoff()` wakes sleep, `runTask.cancel()` cancels, `await runTask.value` awaits completion, `engine.disconnect()` cleans up along with forwarder cancellation, and `.disconnected` is the final state. In [runLoop](https://github.com/puqingruiClaw/MyTunnel/blob/dbbb813fa3a961cdab3e093c7c66e2c486493954/Sources/Domain/Supervisor/ConnectionSupervisor.swift), each [runOnce](https://github.com/puqingruiClaw/MyTunnel/blob/dbbb813fa3a961cdab3e093c7c66e2c486493954/Sources/Domain/Supervisor/ConnectionSupervisor.swift) fetches credentials, builds the config, and calls `engineFactory()` for a fresh engine under the [no-reuse contract](https://github.com/puqingruiClaw/MyTunnel/blob/dbbb813fa3a961cdab3e093c7c66e2c486493954/Sources/SSH/LibSSH2Engine.swift). [engineEventForwarder](https://github.com/puqingruiClaw/MyTunnel/blob/dbbb813fa3a961cdab3e093c7c66e2c486493954/Sources/Domain/Supervisor/ConnectionSupervisor.swift) bridges `SSHEngineEvent → .engineEvent(SupervisorEvent)`. After `engine.connect(config)`, enter `.connected` and reset attempts. [awaitEngineTermination](https://github.com/puqingruiClaw/MyTunnel/blob/dbbb813fa3a961cdab3e093c7c66e2c486493954/Sources/Domain/Supervisor/ConnectionSupervisor.swift) waits on a checked continuation for `.disconnected/.failed` or cancellation. [defer](https://github.com/puqingruiClaw/MyTunnel/blob/dbbb813fa3a961cdab3e093c7c66e2c486493954/Sources/Domain/Supervisor/ConnectionSupervisor.swift) ensures `engine.disconnect()` and forwarder cleanup. On failure `nextDecision(attempt, error, autoReconnect, maxRetries)` returns `.retry(delay)` to enter `.reconnecting`, emit `.reconnectScheduled`, and wait in [sleepWithWaker](https://github.com/puqingruiClaw/MyTunnel/blob/dbbb813fa3a961cdab3e093c7c66e2c486493954/Sources/Domain/Supervisor/ConnectionSupervisor.swift) until its timer, [retryNow](https://github.com/puqingruiClaw/MyTunnel/blob/dbbb813fa3a961cdab3e093c7c66e2c486493954/Sources/Domain/Supervisor/ConnectionSupervisor.swift), or `stop()` wakes it. `.giveUp` enters `.failed(err, attempts)`, emits `.gaveUp`, and exits. The `MyTunnelSSH` module and `MyTunnelSSH` namespace clash, and Domain defines [HostKeyPolicy (String enum)](https://github.com/puqingruiClaw/MyTunnel/blob/dbbb813fa3a961cdab3e093c7c66e2c486493954/Sources/Domain/Models/TunnelValueTypes.swift#L16-L23). [SSHEngine.swift](https://github.com/puqingruiClaw/MyTunnel/blob/dbbb813fa3a961cdab3e093c7c66e2c486493954/Sources/SSH/SSHEngine.swift) exports `public typealias SSHHostKeyPolicy = HostKeyPolicy` to disambiguate. Ten [ConnectionSupervisorTests](https://github.com/puqingruiClaw/MyTunnel/blob/dbbb813fa3a961cdab3e093c7c66e2c486493954/Tests/MyTunnelTests/ConnectionSupervisorTests.swift) cover success, repeated starts emitting one `connecting`, idempotent stop, failure emitting `reconnectScheduled(attempt=1)`, `maxRetries=2` reaching `.failed(attempts>2)` and `.gaveUp`, `hostKeyMismatch` immediately reaching `.failed(attempts=1)`, `stop()` interrupting a 30 s delay in under 1 s, `retryNow()` recovering from `.failed` to `.connected`, and invalid empty hostnames reaching `.failed`. `MockSSHEngine` uses `@unchecked Sendable`, a locked `Counter`, `FastPolicy(delay=0)`, and `SlowPolicy(delay=30s)` for deterministic tests independent of libssh2. `swift test --disable-sandbox`: **91/91 passed, three skipped**. `GetDiagnostics` reported zero errors. |
| T2.7 | `TunnelManager` singleton and event broadcasting. | 1d | Completed 2026-07-30. [Sources/Domain/TunnelManager.swift](https://github.com/puqingruiClaw/MyTunnel/blob/dbbb813fa3a961cdab3e093c7c66e2c486493954/Sources/Domain/TunnelManager.swift) implements `public actor TunnelManager` as the supervisor owner for batch operations and event aggregation per [DESIGN §4.3](https://github.com/puqingruiClaw/MyTunnel/blob/dbbb813fa3a961cdab3e093c7c66e2c486493954/DESIGN.md#L222-L227). [TunnelSnapshot](https://github.com/puqingruiClaw/MyTunnel/blob/dbbb813fa3a961cdab3e093c7c66e2c486493954/Sources/Domain/TunnelManager.swift) holds `tunnelID + state` and is `Sendable+Equatable`. [TunnelsSnapshot](https://github.com/puqingruiClaw/MyTunnel/blob/dbbb813fa3a961cdab3e093c7c66e2c486493954/Sources/Domain/TunnelManager.swift) adds `activeCount / failedCount`, a `generatedAt` timestamp, and stable UUID ordering for sidebar counts. `Equatable` supports view model diffs. A single [TunnelManagerEvent](https://github.com/puqingruiClaw/MyTunnel/blob/dbbb813fa3a961cdab3e093c7c66e2c486493954/Sources/Domain/TunnelManager.swift) stream carries `.tunnelEvent(tunnelID, SupervisorEvent) / .tunnelRegistered / .tunnelRemoved`. Each `.tunnelEvent` includes its tunnel ID. `reload()` reconciles the store and preserves active supervisors. `register(tunnelID)` is idempotent. `start(tunnelID)` creates a supervisor lazily or throws `.tunnelNotFound`. `stop(tunnelID)` reuses the supervisor and subscription in `.disconnected`. Other operations include `retryNow(tunnelID)`, concurrent `stopAll()` via `withTaskGroup`, `snapshot(tunnelID)`, and `snapshotAll()`. Inject `store / credentialService / engineFactory / policyFactory / hostKeyPolicy`. `policyFactory` has type `@Sendable () -> ReconnectPolicy` so each supervisor owns its policy. [TunnelManagerError](https://github.com/puqingruiClaw/MyTunnel/blob/dbbb813fa3a961cdab3e093c7c66e2c486493954/Sources/Domain/TunnelManager.swift) normalizes `.tunnelNotFound(UUID) / .storeUnavailable(underlying:)` and maps the store's `.notFound`. Each supervisor has one `Task` forwarding `SupervisorEvent → TunnelManagerEvent`, keyed in sync with `supervisors`. `stopSupervisorAndForget` cancels and immediately removes the entry. `deinit` cancels forwarders and finishes the stream synchronously. Callers handle async cleanup through `stopAll()` as in [T2.6 ConnectionSupervisor.deinit](https://github.com/puqingruiClaw/MyTunnel/blob/dbbb813fa3a961cdab3e093c7c66e2c486493954/Sources/Domain/Supervisor/ConnectionSupervisor.swift). Nine [TunnelManagerTests](https://github.com/puqingruiClaw/MyTunnel/blob/dbbb813fa3a961cdab3e093c7c66e2c486493954/Tests/MyTunnelTests/TunnelManagerTests.swift) cover registration, lazy start, stable aggregate snapshots/counts, event IDs, idempotent start, stop-all, reload emitting `.tunnelRemoved`, missing IDs throwing `.tunnelNotFound`, and retry from `.failed` to `.connected`. `ManagerMockEngine` creates a new instance per `engineFactory` and uses a static counter for `.failThenSuccess`, with `ManagerFastPolicy(delay=0)`. `swift test --disable-sandbox`: **100/100 passed, three skipped** (91 + 9). `GetDiagnostics` reported zero errors. |
| T2.8 | Three-column SwiftUI main window based on the [UI sketch](https://github.com/puqingruiClaw/MyTunnel/blob/dbbb813fa3a961cdab3e093c7c66e2c486493954/DESIGN.md#L379-L394). | 2d | Completed 2026-07-30. [Sources/UI/MainWindow/TunnelListViewModel.swift](https://github.com/puqingruiClaw/MyTunnel/blob/dbbb813fa3a961cdab3e093c7c66e2c486493954/Sources/UI/MainWindow/TunnelListViewModel.swift) defines `@MainActor final class TunnelListViewModel: ObservableObject` as the main window's domain bridge. The async [TunnelListBackend](https://github.com/puqingruiClaw/MyTunnel/blob/dbbb813fa3a961cdab3e093c7c66e2c486493954/Sources/UI/MainWindow/TunnelListViewModel.swift) protocol lets structs, actors, or fakes substitute for actor-isolated [TunnelManager](https://github.com/puqingruiClaw/MyTunnel/blob/dbbb813fa3a961cdab3e093c7c66e2c486493954/Sources/Domain/TunnelManager.swift), which requires `@available(macOS 14, *)`. Tests need neither SwiftData nor Keychain. Snapshot [TunnelListItem](https://github.com/puqingruiClaw/MyTunnel/blob/dbbb813fa3a961cdab3e093c7c66e2c486493954/Sources/UI/MainWindow/TunnelListViewModel.swift) crosses actor boundaries safely. A live `Tunnel @Model` is tied to [SwiftDataStore.ModelContext](https://github.com/puqingruiClaw/MyTunnel/blob/dbbb813fa3a961cdab3e093c7c66e2c486493954/Sources/Domain/Persistence/SwiftDataStore.swift) and would generate Sendable warnings in a `@MainActor` view. `TunnelListItem` is `Sendable + Equatable + Identifiable` for diffing and assertions. Production [TunnelManagerBackend](https://github.com/puqingruiClaw/MyTunnel/blob/dbbb813fa3a961cdab3e093c7c66e2c486493954/Sources/UI/MainWindow/TunnelListViewModel.swift) reads names, bindings, and hosts with `fetchTunnels()`, derives `listenSummary / targetSummary` (using `"—"` for `.dynamic` or empty bindings), and combines these with runtime `snapshotAll()`. `bootstrap()` reloads, refreshes, and subscribes to manager events, re-reading `snapshotAll()` on each event for the expected few dozen tunnels. `reloadFromStore()` preserves previous runtime states to avoid a disconnected flash and clears deleted selections. `start/stop/retryNow` dispatch through `Task` and refresh. If `start` throws, copy `error.localizedDescription` to `@Published lastError`. [toggle](https://github.com/puqingruiClaw/MyTunnel/blob/dbbb813fa3a961cdab3e093c7c66e2c486493954/Sources/UI/MainWindow/TunnelListViewModel.swift) maps `.disconnected → start / .failed → retryNow / others → stop`. `filteredItems` intersects group and search filters, and `groupCounts` supplies `.all / .active / .failed` badges. [SidebarView](https://github.com/puqingruiClaw/MyTunnel/blob/dbbb813fa3a961cdab3e093c7c66e2c486493954/Sources/UI/MainWindow/SidebarView.swift) shows the groups with `viewModel.groupCounts`. Rows in [TunnelListView](https://github.com/puqingruiClaw/MyTunnel/blob/dbbb813fa3a961cdab3e093c7c66e2c486493954/Sources/UI/MainWindow/TunnelListView.swift) show status, name, type, listen-to-destination subtitle, and power button. `.searchable` binds to `searchText`. [TunnelDetailPlaceholderView](https://github.com/puqingruiClaw/MyTunnel/blob/dbbb813fa3a961cdab3e093c7c66e2c486493954/Sources/UI/MainWindow/TunnelDetailPlaceholderView.swift) shows a header, endpoint grid, and Connect/Disconnect/Retry or an empty selection hint. In [AppState.swift](https://github.com/puqingruiClaw/MyTunnel/blob/dbbb813fa3a961cdab3e093c7c66e2c486493954/Sources/App/AppState.swift), `@MainActor final class AppState: ObservableObject` assembles `SwiftDataStore + CredentialService + TunnelManager + engineFactory { LibSSH2Engine() }`. The initial [NullBackend](https://github.com/puqingruiClaw/MyTunnel/blob/dbbb813fa3a961cdab3e093c7c66e2c486493954/Sources/App/AppState.swift) supplies an empty list and inert stream. `bootstrap()` assembles the live backend on `macOS 14+` and surfaces errors through `initError`. `init()` observes `NSApplication.willTerminateNotification`, bridges through `DispatchSemaphore` to `MainActor Task { await shutdown() }` with a five-second timeout, and calls `TunnelManager.stopAll()` to release supervisors, engines, sockets, and channels. `MyTunnelApp` adds `MyTunnelSSH` for `LibSSH2Engine`, and `MyTunnelTests` adds `MyTunnelUI` for view model tests. Eleven [TunnelListViewModelTests](https://github.com/puqingruiClaw/MyTunnel/blob/dbbb813fa3a961cdab3e093c7c66e2c486493954/Tests/MyTunnelTests/TunnelListViewModelTests.swift) cover initial merging, snapshot and event refresh, filters and badges, case-insensitive trimmed search, actions and errors, retained state, and deleted selections. `FakeBackend` uses NSLock and `@unchecked Sendable` with `waitUntil` polling. `swift test --disable-sandbox`: **111/111 passed, three skipped** (100 + 11). `GetDiagnostics` reported zero errors. |
| T2.9 | Tunnel editor sheet for local forwards. | 1.5d | Completed 2026-07-30. [Sources/UI/TunnelEditor/TunnelEditorViewModel.swift](https://github.com/puqingruiClaw/MyTunnel/blob/dbbb813fa3a961cdab3e093c7c66e2c486493954/Sources/UI/TunnelEditor/TunnelEditorViewModel.swift) uses value-type [TunnelEditorDraft](https://github.com/puqingruiClaw/MyTunnel/blob/dbbb813fa3a961cdab3e093c7c66e2c486493954/Sources/UI/TunnelEditor/TunnelEditorViewModel.swift) for General, Connection, and Local Forward. Binding to `Tunnel @Model` would persist edits before Cancel and cross an actor boundary to `@MainActor`. A value draft supports `Equatable` dirty checks and Codable serialization. [TunnelEditorError](https://github.com/puqingruiClaw/MyTunnel/blob/dbbb813fa3a961cdab3e093c7c66e2c486493954/Sources/UI/TunnelEditor/TunnelEditorViewModel.swift) distinguishes nameEmpty, hostnameEmpty, userEmpty, hostPortInvalid, listenHostEmpty, listenPortInvalid, targetHostEmpty, targetPortInvalid, passwordRequired, and persistenceFailed. `field: TunnelEditorField?` points to the control except for `persistenceFailed`. [validate(draft:)](https://github.com/puqingruiClaw/MyTunnel/blob/dbbb813fa3a961cdab3e093c7c66e2c486493954/Sources/UI/TunnelEditor/TunnelEditorViewModel.swift) returns the first error in form order. Listen port 0 requests an OS-assigned port per [ForwardBinding](https://github.com/puqingruiClaw/MyTunnel/blob/dbbb813fa3a961cdab3e093c7c66e2c486493954/Sources/Domain/Models/TunnelValueTypes.swift). The [TunnelEditorBackend](https://github.com/puqingruiClaw/MyTunnel/blob/dbbb813fa3a961cdab3e093c7c66e2c486493954/Sources/UI/TunnelEditor/TunnelEditorViewModel.swift) protocol is `Sendable` and exposes `saveNew(draft) → UUID / saveExisting(id, draft) / loadExisting(id) → draft` for use with `FakeEditorBackend`. Production [TunnelEditorStoreBackend](https://github.com/puqingruiClaw/MyTunnel/blob/dbbb813fa3a961cdab3e093c7c66e2c486493954/Sources/UI/TunnelEditor/TunnelEditorViewModel.swift) creates with `store.createTunnel` and optionally `keychain.setString`. For `.password`, [CredentialAccountKey](https://github.com/puqingruiClaw/MyTunnel/blob/dbbb813fa3a961cdab3e093c7c66e2c486493954/Sources/Domain/CredentialService.swift) defines `ssh:<user>@<host>:<port>`. Editing calls `store.updateTunnel(id:mutate:)` and upserts the keychain item. An empty password preserves the existing secret. [TunnelEditorView.swift](https://github.com/puqingruiClaw/MyTunnel/blob/dbbb813fa3a961cdab3e093c7c66e2c486493954/Sources/UI/TunnelEditor/TunnelEditorView.swift) uses `.formStyle(.grouped)` with General (name, launch, reconnect, retries), Connection (host, port, user, auth, password only for `.password`), and Local Forward (listen and target endpoints). `NumberFormatter(min/max)` bounds ports. The banner shows `TunnelEditorError.localizedDescription`. Cancel and Save accompany a progress indicator and disabled controls during save. In [TunnelListView](https://github.com/puqingruiClaw/MyTunnel/blob/dbbb813fa3a961cdab3e093c7c66e2c486493954/Sources/UI/MainWindow/TunnelListView.swift), `+ New` sets `editorTarget = .new` and the row action `Edit…` sets `editorTarget = .edit(id)`. `sheet(item:)` takes `EditorTarget` to distinguish new profiles without IDs. [AppState](https://github.com/puqingruiClaw/MyTunnel/blob/dbbb813fa3a961cdab3e093c7c66e2c486493954/Sources/App/AppState.swift) provides `editorBackendProvider`, avoiding an App dependency in `MainWindowView`. New/Edit remain disabled before bootstrap. [AppState.bootstrap](https://github.com/puqingruiClaw/MyTunnel/blob/dbbb813fa3a961cdab3e093c7c66e2c486493954/Sources/App/AppState.swift) sets `editorBackend = TunnelEditorStoreBackend(store:)`. `Package.swift` adds `MyTunnelPlatform` to `MyTunnelUI` for `KeychainStore`. `vm.onSaved = { _ in await mainVM.reloadFromStore() }` refreshes the main list. Eleven [TunnelEditorViewModelTests](https://github.com/puqingruiClaw/MyTunnel/blob/dbbb813fa3a961cdab3e093c7c66e2c486493954/Tests/MyTunnelTests/TunnelEditorViewModelTests.swift) cover field checks and mappings, save/load, invalid-save short circuit, update dispatch, and backend errors. `swift test`: **129/129 passed** (the record cites 111 previous, 11 editor tests, and four T2.10 additions). `swift build` passed and `GetDiagnostics` reported zero errors. |
| T2.10 | State-machine and keychain round-trip tests. | 1d | Completed 2026-07-30. Ten [Tests/MyTunnelTests/KeychainStoreTests.swift](https://github.com/puqingruiClaw/MyTunnel/blob/dbbb813fa3a961cdab3e093c7c66e2c486493954/Tests/MyTunnelTests/KeychainStoreTests.swift) cover lossless set/get, upsert, missing get/delete returning `.notFound`, get after delete returning `.notFound`, idempotent `exists`, binary data including NUL and invalid UTF-8, a 4 KiB payload, Chinese and emoji string handling, and account/service isolation. CI uses `MYTUNNEL_SKIP_KEYCHAIN=1`. Eleven [Tests/MyTunnelTests/ConnectionSupervisorTests.swift](https://github.com/puqingruiClaw/MyTunnel/blob/dbbb813fa3a961cdab3e093c7c66e2c486493954/Tests/MyTunnelTests/ConnectionSupervisorTests.swift) cover `start` through `.disconnected → .connecting → .connected`, idempotent `start`, `stop` from `.connected`, repeated `stop`, failure with auto-reconnect producing `.reconnecting(attempt=1)` and `.reconnectScheduled`, `maxRetries` exhaustion through `.giveUp` to `.failed(attempts:)`, nonretryable `.hostKeyMismatch` going straight to `.failed`, `stop` interrupting `.reconnecting`, `retryNow()` from `.failed`, `SSHConfigBuilder` rejecting an empty hostname with `.failed(.unexpected)`, and the new assertion that `retryNow()` during `.connected` is harmless. Three [Tests/MyTunnelTests/TunnelEditorRoundTripTests.swift](https://github.com/puqingruiClaw/MyTunnel/blob/dbbb813fa3a961cdab3e093c7c66e2c486493954/Tests/MyTunnelTests/TunnelEditorRoundTripTests.swift) integration cases use `SwiftDataStore.inMemory()` and a real UUID-isolated `KeychainStore(service:)`. They verify equivalent drafts without echoed passwords, successful lookup at `ssh:deploy@bastion.prod:22`, edits updating profiles and replacing previous secrets, and blank-password edits preserving existing items. The cross-layer checks catch key, encoding, and relationship mismatches. `swift test`: **129/129 passed, three skipped**, included in the T2.9 total. |

#### Alpha deliverable
A working app supporting create → save → connect → green status indicator → disconnect.

#### Dependencies
- Sprint 1 complete.
- ADR-001 finalized.

#### Risks
- ~~Supporting macOS 13 would require a Core Data fallback and half a day for migration.~~ **Resolved 2026-07-30 in T2.1.** Package.swift targets `.macOS(.v14)`. Updated [README](https://github.com/puqingruiClaw/MyTunnel/blob/f6e85512874270c128460e95e79a48452167fc01/README.md#L20-L20), [DESIGN](https://github.com/puqingruiClaw/MyTunnel/blob/dbbb813fa3a961cdab3e093c7c66e2c486493954/DESIGN.md#L38-L38), and the [compatibility table](https://github.com/puqingruiClaw/MyTunnel/blob/dbbb813fa3a961cdab3e093c7c66e2c486493954/DESIGN.md#L96-L96). The CI runner (`macos-14`) already matches.
- SwiftData to-many relationships (`Tunnel.jumpChain` and `Tunnel.tags`) lack stable order. T2.3 must add ordering data or an intermediate entity for ProxyJump chains. See [Tunnel.jumpChain](https://github.com/puqingruiClaw/MyTunnel/blob/dbbb813fa3a961cdab3e093c7c66e2c486493954/Sources/Domain/Models/Tunnel.swift#L25-L37).

---

### Sprint 3 · MVP β (second half of M1, W4)

#### Goal
Complete the three forwarding types, public-key authentication, and basic error messages.

#### User Stories
- **S3-1** As a user, I can create remote forwards and dynamic SOCKS5 tunnels.
- **S3-2** As a user, I can authenticate using a passphrase-protected `~/.ssh/id_*` private key.
- **S3-3** As a user, I get clear errors for authentication failure, a busy port, or DNS failure.

#### Tasks
| ID | Task | Estimate | Delivery |
| --- | --- | --- | --- |
| T3.1 | Add `requestRemoteForward` and `startSOCKSProxy` to `LibSSH2Engine`. | 2d | Completed 2026-07-30. [Sources/SSH/LibSSH2Engine.swift](https://github.com/puqingruiClaw/MyTunnel/blob/dbbb813fa3a961cdab3e093c7c66e2c486493954/Sources/SSH/LibSSH2Engine.swift) uses `libssh2_channel_forward_listen_ex` and short, nonblocking `forward_accept` polls for remote forwarding. Dynamic forwarding negotiates the RFC 1928 no-auth subset and calls `libssh2_channel_direct_tcpip_ex`. `sessionLock` (NSLock) and synchronous `withSessionLock` serialize libssh2 calls. Disconnect releases remote listeners with `libssh2_channel_forward_cancel`. |
| T3.2 | Public-key authentication and passphrase prompt (Touch ID deferred). | 1d | Completed 2026-07-30. [TunnelEditorViewModel](https://github.com/puqingruiClaw/MyTunnel/blob/dbbb813fa3a961cdab3e093c7c66e2c486493954/Sources/UI/TunnelEditor/TunnelEditorViewModel.swift) adds `identityFile / usePassphrase / passphrase / kind`. [TunnelEditorView](https://github.com/puqingruiClaw/MyTunnel/blob/dbbb813fa3a961cdab3e093c7c66e2c486493954/Sources/UI/TunnelEditor/TunnelEditorView.swift) adds private key selection and passphrase input. `writeKeychainIfNeeded` uses [CredentialAccountKey](https://github.com/puqingruiClaw/MyTunnel/blob/dbbb813fa3a961cdab3e093c7c66e2c486493954/Sources/Domain/CredentialService.swift) with format `passphrase:<host>@<ref>`. `validate()` checks required public-key fields. |
| T3.3 | `TunnelError` error categories and a toast component. | 1d | Completed 2026-07-30. [Sources/Domain/TunnelError.swift](https://github.com/puqingruiClaw/MyTunnel/blob/dbbb813fa3a961cdab3e093c7c66e2c486493954/Sources/Domain/TunnelError.swift) defines six categories (`auth / network / hostKey / config / forward / internalError`). `TunnelError.from(SSHEngineError \| SSHConfigBuildError \| CredentialServiceError)` maps underlying errors to hints and retryability. [Sources/UI/Common/ToastCenter.swift](https://github.com/puqingruiClaw/MyTunnel/blob/dbbb813fa3a961cdab3e093c7c66e2c486493954/Sources/UI/Common/ToastCenter.swift) is a `@MainActor ObservableObject` with a queue, automatic dismissal, and same-category coalescing. [ToastOverlayView](https://github.com/puqingruiClaw/MyTunnel/blob/dbbb813fa3a961cdab3e093c7c66e2c486493954/Sources/UI/Common/ToastCenter.swift) attaches to [MainWindowView](https://github.com/puqingruiClaw/MyTunnel/blob/dbbb813fa3a961cdab3e093c7c66e2c486493954/Sources/UI/MainWindow/MainWindowView.swift) using `@EnvironmentObject`. |
| T3.4 | Show editor fields by tunnel kind. | 1d | Completed 2026-07-30. [TunnelEditorView](https://github.com/puqingruiClaw/MyTunnel/blob/dbbb813fa3a961cdab3e093c7c66e2c486493954/Sources/UI/TunnelEditor/TunnelEditorView.swift) adds a `Direction` picker (`local / remote / dynamic`). `.dynamic` hides the target fields and requires a listen port ≥1. `.remote` identifies the remote listener. `validate()` validates by kind. The listen section title, host placeholder, and port label update accordingly. |
| T3.5 | Test three forwarding types with two authentication modes. | 1d | Completed 2026-07-30. [Tests/MyTunnelTests/SSHConfigBuilderMatrixTests.swift](https://github.com/puqingruiClaw/MyTunnel/blob/dbbb813fa3a961cdab3e093c7c66e2c486493954/Tests/MyTunnelTests/SSHConfigBuilderMatrixTests.swift) covers the six combinations and verifies that dynamic forwarding ignores the target. [Tests/MyTunnelTests/TunnelErrorMappingTests.swift](https://github.com/puqingruiClaw/MyTunnel/blob/dbbb813fa3a961cdab3e093c7c66e2c486493954/Tests/MyTunnelTests/TunnelErrorMappingTests.swift) checks every engine, configuration, and credential error mapping and its retryability. `swift test`: **164/164 passed, four skipped** (keychain/live sshd gated). |

#### Beta deliverable (completed 2026-07-30)
A working app covering the forwarding types in [F1](https://github.com/puqingruiClaw/MyTunnel/blob/dbbb813fa3a961cdab3e093c7c66e2c486493954/DESIGN.md#L47-L51), with ProxyJump deferred.

#### Dependencies
- Sprint 2 complete.

---

### Sprint 4 · Beta α (first half of M2, W5–W6)

#### Goal
Add a persistent menu bar item, automatic reconnection, and ProxyJump.

#### User Stories
- **S4-1** As a user, I can control my tunnels from the menu bar after closing the main window.
- **S4-2** As a user, my tunnel reconnects automatically after a network interruption.
- **S4-3** As a user, I can configure a tunnel through a jump host.

#### Tasks
| ID | Task | Estimate | Status |
| --- | --- | --- | --- |
| T4.1 | `MenuBarExtra` and panel with tunnel list, indicators, and toggles. | 2d | Completed 2026-07-30. [Sources/UI/MenuBar/MenuBarContentView.swift](https://github.com/puqingruiClaw/MyTunnel/blob/dbbb813fa3a961cdab3e093c7c66e2c486493954/Sources/UI/MenuBar/MenuBarContentView.swift) shows status, name, kind, listen summary, toggle, and offline banner. [MyTunnelApp.swift](https://github.com/puqingruiClaw/MyTunnel/blob/dbbb813fa3a961cdab3e093c7c66e2c486493954/Sources/App/MyTunnelApp.swift) uses `MenuBarExtra { MenuBarContentView } label: { MenuBarLabel }` and `.menuBarExtraStyle(.window)`. `.environmentObject` shares [TunnelListViewModel](https://github.com/puqingruiClaw/MyTunnel/blob/dbbb813fa3a961cdab3e093c7c66e2c486493954/Sources/UI/MainWindow/TunnelListViewModel.swift) and [NetworkStatusStore](https://github.com/puqingruiClaw/MyTunnel/blob/dbbb813fa3a961cdab3e093c7c66e2c486493954/Sources/UI/MenuBar/MenuBarContentView.swift) with the main window. The lightweight status store avoids a UI-to-App dependency. `MenuBarLabel` picks `.green/.yellow/.red` from aggregate status. |
| T4.2 | Integrate `NetworkMonitor` (NWPathMonitor) with supervisors. | 1d | Completed 2026-07-30. [Sources/Domain/Network/NetworkMonitor.swift](https://github.com/puqingruiClaw/MyTunnel/blob/dbbb813fa3a961cdab3e093c7c66e2c486493954/Sources/Domain/Network/NetworkMonitor.swift) wraps `NWPathMonitor` and exposes `@Published isNetworkAvailable`. [AppState](https://github.com/puqingruiClaw/MyTunnel/blob/dbbb813fa3a961cdab3e093c7c66e2c486493954/Sources/App/AppState.swift) bridges `.onChange` to [TunnelManager](https://github.com/puqingruiClaw/MyTunnel/blob/dbbb813fa3a961cdab3e093c7c66e2c486493954/Sources/Domain/TunnelManager.swift) and broadcasts [ConnectionSupervisor.pauseForNetworkLoss()](https://github.com/puqingruiClaw/MyTunnel/blob/dbbb813fa3a961cdab3e093c7c66e2c486493954/Sources/Domain/Supervisor/ConnectionSupervisor.swift) or `resumeForNetworkReturn()`. `deinit` calls `monitor.cancel()` to release the monitor. |
| T4.3 | Configurable `ReconnectPolicy` with 1–60 s exponential backoff. | 1d | Completed 2026-07-30, extending T2.6. The sprint plan records an `isNetworkAvailable` parameter on [ExponentialBackoffPolicy](https://github.com/puqingruiClaw/MyTunnel/blob/dbbb813fa3a961cdab3e093c7c66e2c486493954/Sources/Domain/Supervisor/ReconnectPolicy.swift). When offline, `.giveUp` lets the supervisor enter `.reconnecting` without consuming an attempt. |
| T4.4 | `Reconnecting` UI and retry count. | 0.5d | Completed 2026-07-30. [TunnelListView](https://github.com/puqingruiClaw/MyTunnel/blob/dbbb813fa3a961cdab3e093c7c66e2c486493954/Sources/UI/MainWindow/TunnelListView.swift) already displayed `.reconnecting` in the T2.8 status indicator. The menu bar uses the same colors. |
| T4.5 | Engine A ProxyJump using nested direct-tcpip channels. | 3d | Fallback recorded under ADR-002. [LibSSH2Engine.connect(_:)](https://github.com/puqingruiClaw/MyTunnel/blob/dbbb813fa3a961cdab3e093c7c66e2c486493954/Sources/SSH/LibSSH2Engine.swift) rejects `config.jumpChain.isEmpty == false`, throwing `.notImplemented("use SystemSSHEngine instead")`. The upper layer selects engine B for that configuration. |
| T4.6 | Engine B ProxyJump with `ssh -J` arguments. | 0.5d | Completed 2026-07-30. [SystemSSHEngine.buildArguments](https://github.com/puqingruiClaw/MyTunnel/blob/dbbb813fa3a961cdab3e093c7c66e2c486493954/Sources/SSH/SystemSSHEngine.swift) builds `-J user1@host1:port1,user2@host2:port2,...` using user, host, and port from each [SSHJumpHost](https://github.com/puqingruiClaw/MyTunnel/blob/dbbb813fa3a961cdab3e093c7c66e2c486493954/Sources/SSH/SSHEngine.swift). `-i` specifies the primary private key with OpenSSH `IdentityFile` semantics. [Tunnel.orderedJumpChain](https://github.com/puqingruiClaw/MyTunnel/blob/dbbb813fa3a961cdab3e093c7c66e2c486493954/Sources/Domain/Models/Tunnel.swift) order is client → h1 → h2 → h3 → target. |
| T4.7 | Add a multiline Jump Chain editor. | 1d | Completed 2026-07-30. [TunnelEditorView](https://github.com/puqingruiClaw/MyTunnel/blob/dbbb813fa3a961cdab3e093c7c66e2c486493954/Sources/UI/TunnelEditor/TunnelEditorView.swift) adds/removes HostAlias rows. [TunnelEditorDraft](https://github.com/puqingruiClaw/MyTunnel/blob/dbbb813fa3a961cdab3e093c7c66e2c486493954/Sources/UI/TunnelEditor/TunnelEditorViewModel.swift) adds `jumpChain: [HostAliasDraft]`. The backend saves using [Tunnel.setJumpChain(_:)](https://github.com/puqingruiClaw/MyTunnel/blob/dbbb813fa3a961cdab3e093c7c66e2c486493954/Sources/Domain/Models/Tunnel.swift) to preserve order. |
| T4.8 | Unit tests for `ReconnectPolicy` timing, mock `NetworkMonitor`, `SSHConfigBuilder` jump-chain mapping, and `SystemSSHEngine` `-J` arguments. | 1d | Completed 2026-07-30. Five T4.3 cases in `SSHConfigBuilderMatrixTests` cover empty, single, ordered multi-hop, invalid endpoint, and private-key credentials. Three T4.6 cases in `SystemSSHEngineTests` cover one hop, order, and omission of `-J` for an empty chain. `ConnectionSupervisorTests` covers `pauseForNetworkLoss/resumeForNetworkReturn`. |

#### Deliverables
- Working menu bar controls.
- Successful automatic reconnection after a five-second outage.
- At least one working tunnel through two jump hosts.

#### Dependencies
- Sprint 3 complete.

#### Risks
- **Multi-hop libssh2 is the main uncertainty.** If it overruns by two days without working, switch to engine B and record the choice in ADR-002.

---

### Sprint 5 · Beta β (second half of M2, W7)

#### Goal
Integrate system SSH configuration, notifications, and diagnostics.

#### User Stories
- **S5-1** As an existing SSH user, I can import hosts from `~/.ssh/config` in one action.
- **S5-2** As a user, I receive macOS notifications when connections succeed or fail.
- **S5-3** As a user, I can filter and copy diagnostics in the log window.

#### Tasks
| ID | Task | Estimate | Status |
| --- | --- | --- | --- |
| T5.1 | `SSHConfigParser` with Host, HostName, Port, User, IdentityFile, ProxyJump, and Include. | 2d | Completed in [SSHConfigParser.swift](https://github.com/puqingruiClaw/MyTunnel/blob/dbbb813fa3a961cdab3e093c7c66e2c486493954/Sources/Domain/SSHConfig/SSHConfigParser.swift). |
| T5.2 | SSH config import wizard. | 1d | Completed in [ImportWizardViewModel.swift](https://github.com/puqingruiClaw/MyTunnel/blob/dbbb813fa3a961cdab3e093c7c66e2c486493954/Sources/UI/Import/ImportWizardViewModel.swift) and [ImportWizardView.swift](https://github.com/puqingruiClaw/MyTunnel/blob/dbbb813fa3a961cdab3e093c7c66e2c486493954/Sources/UI/Import/ImportWizardView.swift). |
| T5.3 | `NotificationService` using UNUserNotificationCenter. | 0.5d | Completed in [NotificationService.swift](https://github.com/puqingruiClaw/MyTunnel/blob/dbbb813fa3a961cdab3e093c7c66e2c486493954/Sources/Platform/NotificationService.swift) and [TunnelNotifier.swift](https://github.com/puqingruiClaw/MyTunnel/blob/dbbb813fa3a961cdab3e093c7c66e2c486493954/Sources/Domain/Notifier/TunnelNotifier.swift). |
| T5.4 | Log window with ring buffer, level/tunnel filtering, and redacted copying. | 2d | Completed in [LogRingBuffer.swift](https://github.com/puqingruiClaw/MyTunnel/blob/dbbb813fa3a961cdab3e093c7c66e2c486493954/Sources/Domain/Logging/LogRingBuffer.swift) and [LogWindowView.swift](https://github.com/puqingruiClaw/MyTunnel/blob/dbbb813fa3a961cdab3e093c7c66e2c486493954/Sources/UI/LogWindow/LogWindowView.swift). |
| T5.5 | Integrate ssh-agent using `SSH_AUTH_SOCK`. | 1d | Completed with the `.agent` case in [SSHEngine.swift](https://github.com/puqingruiClaw/MyTunnel/blob/dbbb813fa3a961cdab3e093c7c66e2c486493954/Sources/SSH/SSHEngine.swift) and [LibSSH2Engine.authenticateWithAgent](https://github.com/puqingruiClaw/MyTunnel/blob/dbbb813fa3a961cdab3e093c7c66e2c486493954/Sources/SSH/LibSSH2Engine.swift). |
| T5.6 | SSHConfigParser edge-case tests. | 0.5d | Completed in [SSHConfigParserTests.swift](https://github.com/puqingruiClaw/MyTunnel/blob/dbbb813fa3a961cdab3e093c7c66e2c486493954/Tests/MyTunnelTests/SSHConfigParserTests.swift). |

#### Deliverables
- Distribute the beta to 5–10 early users.

#### Dependencies
- Sprint 4 complete.

---

### Sprint 6 · RC (first half of M3, W8–W9)

#### Goal
Complete security, usability, localization, and the update channel.

#### User Stories
- **S6-1** As a user, I can unlock a keychain password with Touch ID.
- **S6-2** As a user, I can share profiles with colleagues through JSON import and export.
- **S6-3** As an international user, I can use the app in English.
- **S6-4** As a user, I get automatic checks for updates.

#### Tasks
| ID | Task | Estimate |
| --- | --- | --- |
| T6.1 | Touch ID: `LAContext` + `SecAccessControl(.biometryCurrentSet)` | 1d |
| T6.2 | Host-key verification UI with first-use prompt and prominent change warning. | 1.5d |
| T6.3 | JSON import/export (see [format design](https://github.com/puqingruiClaw/MyTunnel/blob/dbbb813fa3a961cdab3e093c7c66e2c486493954/DESIGN.md#L321-L345)). | 1d |
| T6.4 | Chinese and English `Localizable.strings` and a string audit. | 1.5d |
| T6.5 | Sparkle 2 integration and EdDSA-signed appcast. | 1d |
| T6.6 | Preferences window with General, Network, Security, and Advanced tabs. | 2d |
| T6.7 | Launch at login (SMAppService) and `mytunnel://` URL scheme. | 1d |
| T6.8 | Accessibility walkthrough with VoiceOver. | 0.5d |

#### Deliverables
- Release Candidate
- Full functional test report in Excel or Markdown.

#### Dependencies
- Sprint 5 complete.
- **Prerequisite:** active Apple Developer account with a usable Team ID.

---

### Sprint 7 · GA (second half of M3, W10)

#### Goal
Sign, notarize, and distribute v1.0.

#### User Stories
- **S7-1** As a user, I can drag-install the DMG from the website and launch without a Gatekeeper block.
- **S7-2** As a user, I can install with `brew install --cask mytunnel`.

#### Tasks
| ID | Task | Estimate |
| --- | --- | --- |
| T7.1 | Developer ID Application signing, hardened runtime, and entitlement review. | 1d |
| T7.2 | Automate `notarytool submit` and `stapler` in CI. | 1d |
| T7.3 | Generate a DMG with a background image using `create-dmg`. | 0.5d |
| T7.4 | Static product website (GitHub Pages with Astro or VitePress). | 1d |
| T7.5 | Submit a Homebrew Cask PR. | 0.5d |
| T7.6 | Release notes, main screenshot, and 15-second feature video. | 1d |
| T7.7 | GA smoke test on clean Macs, one Intel and one Apple Silicon. | 0.5d |

#### Deliverables
- **v1.0 GA**
- Live product website.
- Merged Homebrew Cask PR, possibly in Sprint 8.

#### Dependencies
- Sprint 6 complete, developer account, and a hosting URL for the Sparkle appcast.

---

### Sprint 8 · Buffer (W11)

#### Goal
Stabilize the release, fix bugs, and complete documentation.

#### Task pool
- Address feedback from the first week after GA.
- Profile with Instruments against the [nonfunctional targets](https://github.com/puqingruiClaw/MyTunnel/blob/dbbb813fa3a961cdab3e093c7c66e2c486493954/DESIGN.md#L88-L98): ≥50 tunnels, CPU <1%, memory <100 MB.
- Write `docs/USER_GUIDE.md` if users need it.
- Prioritize v1.1 against [milestone M4](https://github.com/puqingruiClaw/MyTunnel/blob/dbbb813fa3a961cdab3e093c7c66e2c486493954/DESIGN.md#L516-L516): CLI, URL scheme, and diagnostics.

#### Deliverables
- v1.0.1 patch if needed.
- Draft v1.1 plan.

---

## 2. Dependencies and prerequisites

| Prerequisite | Needed by | Notes |
| --- | --- | --- |
| Xcode 15+ and macOS 13+ SDK | S0 | Available at planning time |
| Docker Desktop for test sshd | S1 | Installation required |
| Apple Developer account | S6–S7 | Apply **two weeks in advance**. The budget assumed USD 99/year for an individual. |
| Sparkle appcast hosting (S3 or GitHub Pages) | S6 | Budgeted as free |
| Domain and website | S7 | Optional. GitHub Releases alone is also possible. |
| Homebrew Cask account | S7 | Free |

---

## 3. Activities for every sprint

- **Review.** Use pull requests even for solo work and wait for CI before merging.
- **Test coverage.** Target at least 70% for the core Domain layer (see [test strategy](https://github.com/puqingruiClaw/MyTunnel/blob/dbbb813fa3a961cdab3e093c7c66e2c486493954/DESIGN.md#L482-L491)).
- **Document decisions.** Record deviations in [DESIGN.md](DESIGN.md) or a new ADR at `docs/adr/NNN-title.md`.
- **Dependencies.** Run `swift package update` at the end of the sprint and check CI for regressions.

---

## 4. Risk register

| ID | Risk | Likelihood | Impact | Sprint | Response |
| --- | --- | --- | --- | --- | --- |
| R1 | libssh2 build or algorithm compatibility | Medium | High | S1 | Fall back to engine B and record it in an ADR. |
| R1-b | Libssh2Prebuild remains on OpenSSL 1.1.1w (1.1.1 reached EOL in September 2023) | Medium | Medium | S1–M2 | Monitor forks. If no OpenSSL 3 variant emerges, start ADR-004 before M2 for vendored libssh2 and OpenSSL 3. |
| R2 | libssh2 multi-hop ProxyJump exceeds estimates | Medium | Medium | S4 | Evaluate early and switch to engine B if it overruns. |
| R3 | Apple rejects notarization | Low | High | S7 | Run a notarization smoke test in S3 and reserve one day. |
| R4 | Sandbox restricts access to `~/.ssh` | Medium | Medium | S5 | Use a security-scoped bookmark or defer Mac App Store distribution. |
| R5 | Touch ID API compatibility | Low | Low | S6 | Fall back to password unlock. |
| R6 | Developer time lost to illness or overtime | Medium | Medium | Any | Preserve the W11 buffer and schedule critical tasks early. |

---

## 5. Metrics for weekly review

| Metric | Target |
| --- | --- |
| Merged PRs | ≥3/week |
| CI pass rate | ≥95% |
| Domain unit test coverage | Increase 5% per week, reaching 70% by S6 |
| Open P0 bugs | 0 |
| Deviation from plan | <20%, estimated using story points |

---

## 6. Recommended toolchain

| Category | Tool |
| --- | --- |
| IDE | Xcode 15+ / Cursor / Trae |
| Version control | Git and GitHub |
| CI | GitHub Actions (`macos-14` runner) |
| Issue tracking | GitHub Issues, Milestones, and Projects (Kanban) |
| Documentation | In-repository Markdown (DESIGN.md, PLAN.md, ADRs) |
| Communication | Solo: this plan and weekly retrospective notes. Two people: Slack or Feishu. |
| Crash reporting | Sparkle crash reports or a custom service |
| Test sshd | Docker Compose (`linuxserver/openssh-server`) |

---

## 7. Planned releases after v1.0

See design milestones [M4/M5](https://github.com/puqingruiClaw/MyTunnel/blob/dbbb813fa3a961cdab3e093c7c66e2c486493954/DESIGN.md#L516-L517).

- **v1.1** (W12–W15): `mytunnelctl` companion CLI, extended URL scheme, and latency/packet-loss diagnostics.
- **v2.0** (Q4): SFTP panel, iCloud profile sync, and Shortcuts integration.

---

## Appendix A · Sprint schedule starting 2026-07-29

| Sprint | Start | End |
| --- | --- | --- |
| S0 | 07-29 (Wed) | 07-31 (Fri) |
| S1 | 08-03 | 08-07 |
| S2 | 08-10 | 08-21 |
| S3 | 08-24 | 08-28 |
| S4 | 08-31 | 09-11 |
| S5 | 09-14 | 09-18 |
| S6 | 09-21 | 10-02 |
| S7 | 10-05 | 10-09 |
| S8 | 10-12 | 10-16 |
| GA | — | **Target v1.0 release: 2026-10-09** |

> The dates exclude public holidays. Shift the schedule for long breaks such as the National Day holiday.
