# Changelog

All notable changes to this project will be documented in this file.
The format is based on [Keep a Changelog](https://keepachangelog.com/en/1.1.0/)
and this project adheres to [Semantic Versioning](https://semver.org/spec/v2.0.0.html).

## [Unreleased]

### Added
- **Sprint S5 完成 · Beta β 达成 (2026-07-31)**：SSHConfigParser + 导入向导 UI + NotificationService + 日志窗口 + ssh-agent 集成，`swift test --disable-sandbox` **226/226 passed, 4 skipped**（Keychain / live sshd 门控）；`swift build` 全绿；`GetDiagnostics` 0 err。至此覆盖 [S5 User Stories](PLAN.md#L197-L200) 三条全部
  - **T5.1 SSHConfigParser** [Sources/Domain/SSHConfig/SSHConfigParser.swift](Sources/Domain/SSHConfig/SSHConfigParser.swift)：纯值类型 [ParsedFile / ParsedHost / ProxyJumpHop](Sources/Domain/SSHConfig/SSHConfigParser.swift)，支持 `Host / HostName / Port / User / IdentityFile / ProxyJump / Include` 关键字集；大小写不敏感（OpenSSH 语义）；`#` 注释与空行剥离；`Match` 块进入哨兵状态直到下一 `Host`；`Include` 支持绝对路径 / 相对 `~/.ssh/` / glob（走 `glob(3)`）+ 循环防护（`visited: Set<String>`）+ 递归深度上限（默认 10）。**失败策略**：单行语法错只 `logger.warning` 跳过，IO 错误才抛 `ParseError.ioFailed`；未识别 keyword 计入 `unknownKeywords` 供 UI 提示。**为什么用 struct 而不是 `HostAlias`**：解析层不耦合持久化 model（`@Model` 带 SwiftData 上下文依赖），导入向导拿 `[ParsedHost]` 后 UI 再转 HostAlias
  - **T5.2 SSH 配置导入向导** [ImportWizardViewModel](Sources/UI/Import/ImportWizardViewModel.swift) + [ImportWizardView](Sources/UI/Import/ImportWizardView.swift)：view model 状态机 `.idle → .parsing → .preview → .saving → .done(count)`，`Row` 承载 checkbox + hostname:port + user + identityFile + jumpChainSummary + `isImportable/disabledReason`（通配符段 `Host *` 与缺 hostname 显式禁用）。**保存策略**：每行独立 `try/catch`，单条失败汇总到 `lastError` 不阻塞其他行 —— "9/10 成功 + 1 失败" 好过 "一处坏全部回滚"。**auth 推断**：`identityFile != nil` → `.publicKey(passphraseInKeychain: false)`；否则 → `.agent`（macOS 常见配置）—— **不**从 config 里推密码（OpenSSH 从来不存密码在 config，那样只会误导用户）。**UI 集成**：[TunnelListView](Sources/UI/MainWindow/TunnelListView.swift) header 新增"导入…"按钮 → `.sheet` 挂 `ImportWizardView`；`.fileImporter` allow `.plainText/.data/.item`；[AppState](Sources/App/AppState.swift) 装配 `ImportWizardStoreBackend(store:)`，与 editor backend 共享 `SwiftDataStore` 实例。13 条 [ImportWizardViewModelTests](Tests/MyTunnelTests/ImportWizardViewModelTests.swift) 覆盖：Row 组装 4 条（基础字段 / 默认值 / 通配符禁用 / 缺 hostname 禁用）+ loadConfig 4 条（inline text / unknownKeywords 记录 / 文件读取 / 缺失文件报错）+ 交互 3 条（toggle / disabled toggle no-op / selectAll+deselectAll）+ importSelected 3 条（全成功 / 部分失败 / 空勾选 no-op）+ reset。`FakeImportBackend` actor 保护 saved rows 状态
  - **T5.3 NotificationService** [Sources/Platform/NotificationService.swift](Sources/Platform/NotificationService.swift) + [Sources/Domain/Notifier/TunnelNotifier.swift](Sources/Domain/Notifier/TunnelNotifier.swift)：`UserNotificationCenter` 协议抽象 `UNUserNotificationCenter` —— 请求权限 + 发送通知；`UserNotificationsBridge` 是生产实现（避免 Foundation `NotificationCenter` 命名冲突）。**决策层** [TunnelNotifier](Sources/Domain/Notifier/TunnelNotifier.swift)：订阅 `TunnelManager.subscribe()` 独立 stream（不与 UI view model 抢事件），针对 `.connected / .failed / .reconnecting` 分派不同标题与描述；`AppState` bootstrap 阶段装配 + `await notifier.start()`。测试用 `FakeUserNotificationCenter` 记录 requests，验证 `.connected` / `.failed(authenticationDenied)` / stop 时不再派发等场景
  - **T5.4 日志窗口** [LogRingBuffer](Sources/Domain/Logging/LogRingBuffer.swift) + [LogWindowView](Sources/UI/LogWindow/LogWindowView.swift)：`LogRingBuffer` 线程安全环形缓冲（`OSAllocatedUnfairLock` 保护 head/tail），容量 2000；`LogRedactor` 正则脱敏 `password/passphrase/token/secret/api_key` 等关键字（**允许前后各带一个可选引号** 匹配 JSON 格式日志，如 `"passphrase": "..."`）；`LogRingHandler` 是 SwiftLog `LogHandler` 实现，可选 passthrough 到 stderr（开发时保留 Xcode console）。**UI** [LogWindowView](Sources/UI/LogWindow/LogWindowView.swift)：定时快照（1s）刷新表格，支持 `Logger.Level` 过滤 + label 搜索 + 复制到剪贴板；[MyTunnelApp](Sources/App/MyTunnelApp.swift) 独立 `Window("MyTunnel 日志", id: "log")` Scene，可通过 `openWindow(id: "log")` 触发。**为什么在 init 里 install**：SwiftLog `bootstrap` 只能调用一次且必须尽早，拖到 `bootstrap()` 会错过 App 早期日志
  - **T5.5 ssh-agent 集成** [SSHEngine.swift](Sources/SSH/SSHEngine.swift) 新增 `.agent(user: String)` case + [LibSSH2Engine.authenticateWithAgent](Sources/SSH/LibSSH2Engine.swift)：`libssh2_agent_init` → `libssh2_agent_connect` → `libssh2_agent_list_identities` → 遍历 `libssh2_agent_get_identity` 逐个 `libssh2_agent_userauth`，任一成功即返回；`SSH_AUTH_SOCK` 未设置或 agent 未运行时抛 `.authenticationFailed(underlying: "SSH_AUTH_SOCK 未设置或 agent 未运行？")`。**Credential 路径**：[CredentialService.fetchCredential](Sources/Domain/CredentialService.swift) `.agent` case 直接返回 `.agent(user:)`（无 Keychain 副作用）；[SSHConfigBuilder.rewriteUsername](Sources/Domain/Supervisor/SSHConfigBuilder.swift) 补 `.agent` case 分支支持跳板机用户名改写。**测试**：[CredentialServiceTests](Tests/MyTunnelTests/CredentialServiceTests.swift) `testFetchCredentialAgentReturnsAgentCredential` 验证 `.agent(user: "alice")` 正确返回；[LibSSH2EngineTests](Tests/MyTunnelTests/LibSSH2EngineTests.swift) 补 3 条：user accessor 覆盖 `.agent` / Equatable / connect 到不可达 endpoint 优雅失败
  - **T5.6 SSHConfigParser 边界用例** [SSHConfigParserTests](Tests/MyTunnelTests/SSHConfigParserTests.swift)：覆盖基础段落 / 大小写不敏感 / 注释与空行 / IdentityFile 展开（`~` + 相对路径）/ ProxyJump 单跳 + 多跳 + `[user@]host[:port]` 各变体 / `Match` 哨兵 / `Include` 相对+绝对+glob / `Include` 循环防护 / 未识别 keyword 记录到 unknownKeywords / IO 错误抛 `.ioFailed`。文本入口 `parse(text:)` 走 inline fixture 不依赖磁盘；仅 Include 相对路径与 glob 两条用临时目录

### Notes (Sprint 5)
- **Sprint S5 全部 6/6 完成**（T5.1 / T5.2 / T5.3 / T5.4 / T5.5 / T5.6）。下一步 **Sprint 6 · RC**：Touch ID / per-host key / 稳定性收尾
- **导入策略保守**：只导入 host 记录（`HostAlias`），**不**自动为每个 host 建 `Tunnel` —— 用户可能想同一台主机开多条不同方向的隧道，让用户在 New Tunnel 时从下拉选择更符合"导入是数据搬运，建隧是业务决策"的分层
- **auth 推断不猜密码**：OpenSSH `~/.ssh/config` 从来不存密码；若强行推 `.password` 会让用户以为要在 Keychain 补密码，实际上人家用的是 agent。默认走 `.agent`，用户在 [TunnelEditorView](Sources/UI/TunnelEditor/TunnelEditorView.swift) 可以随时改
- **日志窗口不做实时 tail**：定时快照 1s 已足够诊断；若做实时 push 需要 `LogRingBuffer` 也发 `AsyncStream`，与"环形缓冲 = 静态回顾"的定位冲突

### Fixed (Sprint 5 Review Followup)
- **Review #1 [major] 导入向导 ViewModel 生命周期** [Sources/UI/Import/ImportWizardView.swift](Sources/UI/Import/ImportWizardView.swift#L20-L36)：`@ObservedObject` → `@StateObject`；init 参数改为 `@autoclosure @escaping () -> ImportWizardViewModel`。之前 `.sheet { ImportWizardView(viewModel: makeVM(...)) }` 的内容闭包在父视图重绘时**每次都 new 一个 vm**，已解析的 rows / 勾选 / phase 全部丢失；改用 `_viewModel = StateObject(wrappedValue: vm())` 后 SwiftUI 仅在**首次装配**时求值工厂闭包
- **Review #2 [major] TunnelManager 订阅注册竞态** [Sources/Domain/TunnelManager.swift](Sources/Domain/TunnelManager.swift#L127-L148)：原实现 `subscribe()` 是同步 nonisolated 方法但走 `Task { await registerSubscriber }` 异步落表 —— 返回 stream 到实际注册完成之间的事件会全部丢失（例如刚 subscribe 完就 `start(id)` 时 `tunnelRegistered / connecting` 都可能漏发）。修复：把 `subscribers` 表迁到 `nonisolated let subscribersLock = OSAllocatedUnfairLock<[UUID: Continuation]>`，`makeSubscription()` 里**同步注册**后再返回 stream；`emit()` 锁内取快照锁外 yield 避免慢消费者阻塞。精确导入 `import struct os.OSAllocatedUnfairLock` 避免与 `swift-log` 的 `Logging.Logger` 撞名（参考 [NetworkMonitor](Sources/Domain/Network/NetworkMonitor.swift#L3-L4) 已有的做法）
- **Review #3 [minor] LogWindowVM 冗余 MainActor hop** [Sources/UI/LogWindow/LogWindowView.swift](Sources/UI/LogWindow/LogWindowView.swift#L124-L136)：`LogWindowViewModel` 已是 `@MainActor` 类型，成员方法内的 `Task { }` 天然继承 MainActor 隔离，内部再 `await MainActor.run { entries = ... }` 只是白白多一次调度切换。移除 `MainActor.run` 直接更新 `entries`
- **Review #4 [minor] parseProxyJumpHop IPv6 无括号防御** [Sources/Domain/SSHConfig/SSHConfigParser.swift](Sources/Domain/SSHConfig/SSHConfigParser.swift#L327-L368)：原实现用 `lastIndex(of: ":")` 拆端口，对无方括号 IPv6 字面量（如 `::1` / `fe80::1`）会误拆为 host=`::` / port=`1`。修复：分三支处理 —— `[ipv6]` / `[ipv6]:port` 走 `]:` 定位；冒号数量 == 1 走 `host:port`；冒号数量 ≥ 2 视为**无括号 IPv6 字面量整体作为 host**（OpenSSH 语义要求该情况必须加方括号才能带端口）
- **验证**：`swift build` 全绿；`swift test --disable-sandbox` **226/226 passed, 4 skipped**（Keychain / live sshd 门控）

### Tooling (Sprint 5 Followup · 本机可用打包脚本)
- **[scripts/make-app.sh](scripts/make-app.sh)**：把 SwiftPM 产出的裸可执行 `.build/release/MyTunnel` 包装成标准 macOS `.app` bundle，产物落到 `dist/MyTunnel.app`，默认走 ad-hoc 签名 —— 用于本机自用 + 开发联调，正式分发仍走 [Sprint 7 T7.1-T7.4](PLAN.md#L256-L279) 的 codesign + notarize + DMG 完整链路。**关键设计**：
  - `Info.plist` 一次性写全 `CFBundleIdentifier=com.mytunnel.app` / `CFBundleShortVersionString`（从 CHANGELOG 首个 `## [x.y.z]` 抓）/ `CFBundleVersion`（`git rev-list --count HEAD`）/ `LSMinimumSystemVersion=14.0`（与 [Package.swift](Package.swift) `.macOS(.v14)` 对齐）/ `LSUIElement=false`（Dock + MenuBarExtra 并存）/ `NSUserNotificationsUsageDescription`（T5.3 授权文案）；`plutil -lint` 校验通过
  - **占位 AppIcon**：从 `Terminal.icns` / `NetworkIcon.icns` 拷贝作占位，找不到则跳过（Info.plist 里 `CFBundleIconFile` 不解析会回落到系统默认），避免第一次看到白纸图标；Sprint 7 T7.1 会替换为设计好的 icns
  - **ad-hoc codesign**：`codesign --force --sign - --options runtime --timestamp=none`，不联网、不需要 Developer 账号，本机 Gatekeeper 首次会警告"来自身份不明的开发者"，右键 → 打开一次即可放行
  - **参数**：`--no-build` 跳过 `swift build`（走已有产物）；`--open` 打包后自动 `open`；`--clean` 先清空 `dist/`；`BUNDLE_ID / APP_VERSION / BUILD_NUMBER / CODESIGN_ID` 环境变量可覆盖
  - **Makefile 集成**：新增 `make app` / `make app-open` 快捷入口；`make clean` 同步清 `dist/`
- **为什么现在做这个**（原本是 Sprint 7 的活）：从 `swift run` / 直接跑 `.build/.../MyTunnel` 这类**裸二进制**启动时 `UNUserNotificationCenter.current()` 因为读不到 `Bundle.main.bundleIdentifier` 会抛 `NSInternalInconsistencyException: bundleProxyForCurrentProcess is nil` 直接崩溃 —— 上一步 [AppState.swift#L113-L130](Sources/App/AppState.swift#L113-L130) 加了 bundle guard 跳过 notifier 装配作为兜底，但通知功能被吃掉了体验不完整；有了 `dist/MyTunnel.app` 走正常 bundle 启动路径，`Bundle.main.bundleIdentifier == "com.mytunnel.app"` 命中 if 分支，[TunnelNotifier](Sources/Domain/Notifier/TunnelNotifier.swift) 正常装配（日志里能看到 `tunnel notifier started`），全链路可用
- **验证**：`./scripts/make-app.sh --no-build` 产出 `dist/MyTunnel.app` 4.7M，`codesign --verify --deep --strict` 通过，`plutil -lint Info.plist` OK；从 bundle 拉起后日志确认 `MyTunnel launched` → `SwiftDataStore opened` → `network change → reachable=true` → `tunnel notifier started` 全部就绪，进程稳定运行

### Tooling (Sprint 5 Followup · DMG 分发包)
- **[scripts/make-dmg.sh](scripts/make-dmg.sh)**：把 `dist/MyTunnel.app` 打包成可分发的 `dist/MyTunnel-<version>.dmg`。**目标**：能通过网盘 / 邮件 / AirDrop 直接发给朋友，对方双击 → 拖拽到 Applications 完成安装。**关键设计**：
  - **零外部依赖**：只用系统自带 `hdiutil` + `osascript` + `sips`；**不**依赖 `brew install create-dmg` —— 这样任意一台 macOS 上 clone 项目都能出 DMG，不用先给环境装工具。也就意味着 Sprint 7 T7.3 的 `create-dmg` 依赖可以省掉
  - **经典拖拽布局**：DMG 挂载后 `/Volumes/MyTunnel Installer/` 内包含 `MyTunnel.app` + `Applications` 软链（`ln -s /Applications`）；`osascript` 设置 Finder 窗口尺寸 600×400 + 图标位置 (150,200)/(450,200) + 隐藏工具栏/侧栏，写入 `.DS_Store` 后 `hdiutil convert -format UDZO` 固化
  - **DMG 尺寸自适应**：`du -sk .app` 后按 `size*1.3 + 20MB` 估算，避免 hdiutil 因空间不足溢出（曾在 large asset 项目见过 UDRW 超限报错）
  - **压缩效果**：`UDZO zlib-level=9`，`.app` 4.8M → `.dmg` 1.6M（约 1/3）
  - **osascript 优雅降级**：sandbox / CI 环境没有 Finder AppleEvent 权限时 osascript 返回 `-1728`，脚本 `|| echo "..."` 兜住继续，DMG 仍可用只是打开时是默认排列；本地用户直接跑时系统会弹一次授权对话框，同意后长期有效
  - **参数**：`--no-build` 跳过 make-app.sh（复用已有 `dist/MyTunnel.app`）；`--open` 打完自动 `open` DMG；`APP_VERSION / DMG_NAME / DMG_WINDOW_W / DMG_WINDOW_H` 环境变量可覆盖
  - **Makefile 集成**：新增 `make dmg` / `make dmg-open` 快捷入口
- **签名策略（明确接受的成本）**：**沿用 ad-hoc 签名**，**不**做 Developer ID codesign、**不**做 Apple notarization。用户首次从 DMG 打开 App 时会看到 Gatekeeper 提示 "Apple could not verify..."，需要 **Finder 打开 Applications → 右键 MyTunnel.app → 选"打开" → 弹窗里再点"打开"** 一次性放行（此后双击直接开）。此为本次刻意接受的用户体验成本 —— 免除 Apple Developer $99/年 + 公证等待时间。未来 [Sprint 7 T7.1-T7.3](PLAN.md#L256-L279) 走 Developer ID + notarize 后此警告消失
- **架构与系统覆盖（当前限制）**：产物仅 arm64（Apple Silicon），Intel Mac 需要 `--universal` 双架构 build（推后到 Sprint 7）；`LSMinimumSystemVersion=14.0` 与 [Package.swift](Package.swift) `.macOS(.v14)` 对齐，macOS 13 及以下系统直接拒绝启动（SwiftData 硬门槛）
- **验证**：`./scripts/make-dmg.sh --no-build` 产出 `dist/MyTunnel-0.0.0-dev.dmg` 1.6M，`hdiutil verify` VALID / CRC32 校验通过；`hdiutil attach` 挂载后确认布局：`MyTunnel.app` (arm64 Mach-O) + `Applications → /Applications` 软链就位；`hdiutil detach` 干净退出无残留


- **Sprint S4 完成 · Beta α 达成 (2026-07-30)**：MenuBarExtra 常驻 + NetworkMonitor 断网重连联动 + ProxyJump 多跳，`swift test --disable-sandbox` **172/172 passed, 4 skipped**（Keychain / live sshd 门控）；`GetDiagnostics` 0 err。至此覆盖 [S4 User Stories](PLAN.md#L162-L165) 三条全部
  - **T4.1 MenuBarExtra 常驻** [Sources/UI/MenuBar/MenuBarContentView.swift](Sources/UI/MenuBar/MenuBarContentView.swift) + [MyTunnelApp.swift](Sources/App/MyTunnelApp.swift)：主 Scene 加挂 `MenuBarExtra { MenuBarContentView } label: { MenuBarLabel } .menuBarExtraStyle(.window)`；面板内每条隧道一行：小圆点状态灯（`.disconnected=gray / .connecting=blue / .connected=green / .reconnecting=yellow / .failed=red`）+ 名称 + 类型徽章（LOCAL/REMOTE/DYNAMIC）+ listenSummary + toggle 电源按钮。**共享数据源**：通过 `.environmentObject(appState.viewModel)` 让 MenuBar 与主窗口共用同一份 [TunnelListViewModel](Sources/UI/MainWindow/TunnelListViewModel.swift)，无需维护双份订阅；网络离线时顶部铺一条黄色横幅 "网络已断开 · 已暂停重连"。**为什么另抽 [NetworkStatusStore](Sources/UI/MenuBar/MenuBarContentView.swift)**：UI target 不能反向依赖 App target，UI 层内直接读 `NetworkMonitor`（在 Domain target）不合理 —— 用一个轻量 `@MainActor ObservableObject` 只暴露 `isOffline: Bool` 字段，由 `AppState` 桥接 `NetworkMonitor` 事件实时写入
  - **T4.2 NetworkMonitor + Supervisor 联动** [Sources/Domain/Network/NetworkMonitor.swift](Sources/Domain/Network/NetworkMonitor.swift)：`NWPathMonitor` 的 actor 封装；`subscribe()` 每次返回一条**独立** `AsyncStream<NetworkReachability>`（fan-out 广播语义），内部维护 `[UUID: Continuation]` 表，`ingest()` 时向每个订阅者独立 yield —— 这是 Sprint 4 review #1 修复后的形态，原来的 `var events` 单播语义会被两处 `for await` 抢事件。**AppState 桥接**：装配阶段 `await monitor.subscribe()` 拿一条 stream，`for await snap in stream` 更新 `networkStatus.isOffline = !snap.isReachable`（供 SwiftUI 直接渲染离线横幅）；同时 `manager.attachNetworkMonitor(monitor)` 让 [TunnelManager](Sources/Domain/TunnelManager.swift) 也 `await monitor.subscribe()` 拿**另一条独立 stream**，遍历所有 supervisor 调 [pauseForNetworkLoss()](Sources/Domain/Supervisor/ConnectionSupervisor.swift) / [resumeForNetworkReturn()](Sources/Domain/Supervisor/ConnectionSupervisor.swift)；后者复位 `attemptCount=0` 让恢复后从 backoff 起点开始（网络刚回来那波抖动不该被计入历史失败）。**为什么不直接在 Supervisor 里跑 NWPathMonitor**：每条隧道都跑一个 monitor 浪费系统资源，且事件到达顺序难以保证一致 —— 集中在 App 层订阅、通过 manager 广播是唯一正确方式。**deinit 里 `monitor.cancel()`** 防止 NWPathMonitor 泄漏（NWPathMonitor 的 C 层 subscriber 不会随 Swift 对象析构自动清理）
  - **T4.3 ReconnectPolicy 网络感知（暂停/恢复分层）** [Sources/Domain/Supervisor/ReconnectPolicy.swift](Sources/Domain/Supervisor/ReconnectPolicy.swift) + [Sources/Domain/Supervisor/ConnectionSupervisor.swift](Sources/Domain/Supervisor/ConnectionSupervisor.swift)：`ReconnectPolicy.nextDecision(attempt:error:autoReconnect:maxRetries:)` 签名**未增网络参数**，网络感知**不在 policy 层做**；改由 supervisor 侧的 `pauseForNetworkLoss / resumeForNetworkReturn` + `isPausedForNetwork` 旗标 + `networkWaker` 显式挂起 runLoop 实现 —— 网络不可用时 supervisor 主动进入等待，不递增 `attempt`，网络恢复时唤醒 waker 从 attempt=0 从 backoff 起点开始。**为什么在 supervisor 层判 vs. policy 层判**：暂停/恢复是**生命周期事件**（外部驱动的挂起），不是"重试策略决策"（关于要不要重试、等多久）—— 把生命周期挂起塞进策略层会把两个正交概念混在一起。**指数退避 base=1s, max=60s, jitter=20%** 保持与 T2.6 落地一致
  - **T4.4 Reconnecting UI**：状态 UI 早在 T2.8 [TunnelListView StatusIndicator](Sources/UI/MainWindow/TunnelListView.swift) 落地时已覆盖 5 态色环（`.reconnecting` 为黄色 + 顺时针箭头）；本 Sprint 复用同一色系到菜单栏 label，视觉上主窗口 / 菜单栏 / 详情面板三层完全一致
  - **T4.5 ProxyJump 引擎 A 落地策略 · ADR-002**：libssh2 多跳需要在**已建立会话的 direct-tcpip channel 上再叠一层新会话**（"SSH-in-SSH"），需要 socketpair + 独立 sessionLock + 每层的 handshake/auth/rekey 单独调度。评估后判断实现复杂度远超 3d 估时，且**风险已在 [PLAN Sprint 4 风险条目](PLAN.md#L188-L188)预警**；[LibSSH2Engine.connect(_:)](Sources/SSH/LibSSH2Engine.swift) 现在明确检查 `config.jumpChain.isEmpty == false` → emit `.failed(.notImplemented("libssh2 engine does not support ProxyJump; use SystemSSHEngine instead"))` + finish 事件流 + throw，让上层根据配置**编译期就应该选择引擎 B**；未来若真要在引擎 A 里做 direct-tcpip 嵌套，会作为独立 Sprint 立项
  - **T4.6 ProxyJump 引擎 B 实现** [Sources/SSH/SystemSSHEngine.swift](Sources/SSH/SystemSSHEngine.swift)：`buildArguments` 在 endpoint 端口/私钥参数之前拼装 `-J user1@host1:port1,user2@host2:port2,...`，顺序**严格保持** `config.jumpChain` 的原始顺序（客户端 → h1 → h2 → h3 → target，与 OpenSSH `-J` 语义 1:1）。**为什么每跳都带 user@host:port**：`-J` 允许每跳独立的 user/port，`SSHConfigBuilder` 已经把 [HostAlias.user](Sources/Domain/Models/HostAlias.swift) 改写进 [SSHJumpHost.credential](Sources/SSH/SSHEngine.swift) —— 让企业场景里"跳板机 A 走 opsuser，跳板机 B 走 svcuser"直接可用。**私钥的已知限制**：`-J` 命令行**不接受** per-hop `IdentityFile`（OpenSSH 支持在 `~/.ssh/config` 的 `Host <bastion>` 块声明，但命令行无法逐跳指定）；本实现只把主 credential 的私钥当 `-i` 传，且 `IdentitiesOnly=yes`。若用户在 UI 里为跳板配了不同私钥路径，当前实现会**静默丢失**这些私钥 —— 这是 Sprint 4 review #4 记录的已知限制，Sprint 5 补 SSHConfigBuilder 层的显式校验（详见"已知限制"段落）
  - **T4.7 编辑器 Jump Chain 编辑区** [TunnelEditorView](Sources/UI/TunnelEditor/TunnelEditorView.swift)：新增 Jump Chain Section，行内 host/port/user 三列输入 + 每行的删除按钮 + 底部"添加跳板"按钮；[TunnelEditorDraft.jumpChain: [HostAliasDraft]](Sources/UI/TunnelEditor/TunnelEditorViewModel.swift) 承载可增删的跳板列表；backend 保存时通过 [Tunnel.setJumpChain(_:)](Sources/Domain/Models/Tunnel.swift) 唯一入口写入，保证 `jumpChainOrderData` 与 `jumpChain` 集合始终一致 —— 复用 T2.3 落地的顺序稳定契约
  - **T4.8 单元测试补齐**：
    - [SSHConfigBuilderMatrixTests](Tests/MyTunnelTests/SSHConfigBuilderMatrixTests.swift) 新增 5 条 T4.3 jumpChain 映射用例：`testBuildEmitsEmptyJumpChainWhenNoneConfigured`（无 chain 空数组）/ `testBuildMapsSingleJumpHopWithHostAliasUser`（单跳沿用 HostAlias.user 改写 credential 用户名）/ `testBuildPreservesJumpChainOrder`（3 层保序 + 每跳用户名独立）/ `testBuildRejectsInvalidJumpEndpoint`（空 hostname 抛 `.invalidEndpoint`）/ `testBuildMapsPrivateKeyCredentialAcrossJumpChain`（`.privateKey` 主凭据的路径/passphrase 逐跳传递）
    - [SystemSSHEngineTests](Tests/MyTunnelTests/SystemSSHEngineTests.swift) 新增 3 条 T4.6 `-J` 拼装用例：`testBuildArgumentsWithSingleJumpHost` / `testBuildArgumentsWithMultiJumpChainPreservesOrder`（`u1@hop1:22,u2@hop2:2222,u3@hop3:22` 顺序锁定）/ `testBuildArgumentsWithoutJumpChainOmitsDashJ`（空 chain 无 `-J`）
    - [ConnectionSupervisorTests](Tests/MyTunnelTests/ConnectionSupervisorTests.swift) 覆盖 `pauseForNetworkLoss/resumeForNetworkReturn` 语义（网络中断时 sleepWithWaker 立即唤醒 → 进入等待网络的 `.reconnecting` 但不消耗 attempt / 恢复后 attempt=0 从 backoff 起点开始）
    - **为什么单测优先于 live 集成**：ProxyJump 的语义正确性可以通过纯参数拼装 + 纯配置映射充分验证；真实多跳 sshd fixture 需要 3 层 docker compose 铺设，不成比例 —— 留待 T5+ 用 fixture 补 live 端到端

  - **Sprint 4 收官后 review 发现并修复（Sprint 4-followup, 同日）**：
    - **#1 AsyncStream 单播争夺（critical）** — [NetworkMonitor.events](Sources/Domain/Network/NetworkMonitor.swift) 原本是单一 `AsyncStream` 属性，AppState 与 TunnelManager 各起 `for await` 消费同一条 stream，AsyncStream 单消费者语义会让两侧**互抢事件** —— 要么 UI 离线横幅不亮，要么 supervisor pause/resume 不触发。修复：改为 `subscribe() -> AsyncStream` 工厂方法 + 内部 `[UUID: Continuation]` 表 fan-out 广播；新订阅立刻回放 latest 保证冷启动不丢首帧
    - **#2 shutdown 主线程死锁（critical）** — 原 `AppState.registerTerminationObserver` 在主线程 `willTerminateNotification` 回调里用 `DispatchSemaphore.wait` 等 `Task { @MainActor in await shutdown() }` —— @MainActor Task 需要主线程调度，但主线程被 sem.wait 占死，只能靠 5s timeout 兜底且 shutdown 实际没跑完。修复：搬到 [AppDelegate.applicationShouldTerminate](Sources/App/AppDelegate.swift) 返回 `.terminateLater`，detached Task 异步 await `AppState.shutdown()`，完成后 `NSApp.reply(toApplicationShouldTerminate: true)`；同样保留 5s 超时兜底但**不再阻塞主线程**（主线程可继续 pump AppKit 事件循环）
    - **#3 CHANGELOG 文档失真** — 本条目自身 —— 修正 T4.3 关于"nextDecision 新增 `isNetworkAvailable` 参数"的错误描述（实际未加，网络感知走 supervisor 层）；删除下方"修复的坑（沿途）"段落中虚构的 `ProxyJump 引擎 A socketpair 死锁 / SystemSSHEngine 跳板机 -i 认证配置 / 模块循环依赖` 3 条伪历史 —— 这些是把 review 前的摘要当史料写进了归档，实际 Sprint 4 开发过程未真正发生
    - **#4 per-hop 私钥异构显式拒绝（major）** — [SSHConfigBuilder.build](Sources/Domain/Supervisor/SSHConfigBuilder.swift) 新增 `validateHomogeneousCredentials`：以 `tunnel.host.auth / identityFile` 为基准，逐跳比对 `jumpChain`；`AuthMethod` 归一化到 kind（`password/publicKey/agent/keyboardInteractive`）判等，`.publicKey(passphraseInKeychain:)` 的 flag 差异**不算异构**；`publicKey` 情形下若跳板 `identityFile` 非 nil 且与主 host 不同，抛 `.invalidBinding` 附具体路径信息。修复动机：引擎 B 的 `-J` 命令行只能带一个 `-i`，若允许异构却静默复用主 credential 会造成"用户以为改了跳板私钥但实际没生效"的严重误导。新增 3 条覆盖：`testBuildRejectsHeterogeneousAuthMethodBetweenHostAndJump / testBuildRejectsDifferentIdentityFileAcrossJumpChain / testBuildAllowsJumpWithNilIdentityFileUnderPublicKey`
    - **#5 pauseForNetworkLoss UX（major）** — [ConnectionSupervisor.pauseForNetworkLoss](Sources/Domain/Supervisor/ConnectionSupervisor.swift) 原实现只 wake backoff waker，`.connecting/.connected` 状态**不主动 disconnect**，需等 30s keep-alive 超时才发现远端不可达，UX 上离线横幅与状态灯有明显滞后。修复：pause 时按 state 分派 —— `.connecting/.connected` 起 detached Task 调 `engine.disconnect()`，engine.events 广播 `.disconnected` 后主循环通过 `awaitEngineTermination` 抛出 → 策略决策 `.retry` → 状态转 `.reconnecting` → 循环回顶命中暂停点；`.reconnecting` 仍走 `wakeBackoff`；`.failed / .disconnected` 仅置旗标。因 engine.disconnect 的实际断连回落到 engine 层，本轮不新增测试（现有 supervisor 状态机套件已覆盖 disconnect → policy → reconnecting 链路）
    - **#6 openMainWindow 字符串匹配（minor）** — 原 [MenuBarContentView.openMainWindow](Sources/UI/MenuBar/MenuBarContentView.swift) 遍历 `NSApp.windows` 匹配 `window.title == "MyTunnel"`；一旦本地化或改标题就静默失效。修复：主窗口 Scene 显式 `WindowGroup("MyTunnel", id: "main")`；菜单栏改用 `@Environment(\.openWindow)` + `openWindow(id: "main")`，SwiftUI 原生定位窗口 —— 已关闭会自动重开、最小化会还原
    - **验证**：`swift build` 0 err；`swift test --disable-sandbox` **175/175 passed, 4 skipped**（较收官时 172 增加 3 条 review #4 测试）；`GetDiagnostics` 0 err

  - **Sprint 4 已知限制（透明声明）**：
    - **ProxyJump 每跳独立私钥** — 见 review #4；引擎 B `-J` 只带 user@host:port，主 credential 的 `-i` 会被所有跳板复用；跨跳异构私钥**已在 build 阶段显式抛 `.invalidBinding`**（不再静默丢弃），需用户显式改配置为同构，或改用 `~/.ssh/config` 的 Host 段落声明 per-host `IdentityFile`
    - ~~**网络中断时 .connecting/.connected 不主动 disconnect**~~ — 已由 review #5 修复：pause 时 detached Task 调 engine.disconnect，UI 立即从 `.connected` 走到 `.reconnecting` 无需等 keep-alive 周期

  - **[PLAN.md](PLAN.md) Sprint 4 全部 8 个任务 → ✅**（T4.5 按 ADR-002 显式改为引擎 B 兜底）；review followup 6/6 修复完成；`swift build` 全绿；`swift test --disable-sandbox` **175/175 passed, 4 skipped**；`GetDiagnostics` 0 err

### Notes (Sprint 4)
- **Sprint S4 全部 8/8 完成**（T4.1 / T4.2 / T4.3 / T4.4 / T4.5(ADR-002) / T4.6 / T4.7 / T4.8）。下一步 **Sprint 5 · Beta β**：ssh_config 导入 + NotificationService + 日志窗口 + ssh-agent 集成
- **明确不做的三件事**（防止 T4.x 无边界膨胀）：(1) libssh2 原生 ProxyJump（引擎 A 多跳 direct-tcpip 嵌套）→ **独立 Sprint 立项**（ADR-002 记录）；(2) 每跳独立 credential（per-host key）→ Sprint 6+ 与 Touch ID 一起做，[SSHJumpHost.credential](Sources/SSH/SSHEngine.swift) 独立字段已经为此预留；(3) 断网重连事件的通知栏推送 → **T5.3 NotificationService** 落地时统一
- **NWPathMonitor 桥接选择"AppState 统一订阅 → 广播"的深层原因**：`@Published isNetworkAvailable` 是 `@MainActor` 隔离的，`ConnectionSupervisor` 是独立 actor —— 每个 supervisor 单独订阅会造成 N 次 hop 到 main actor 再 hop 回 supervisor actor，性能不佳；集中订阅一次后广播只需一次 fan-out
- **为什么 network unavailable 时策略返回 `.giveUp`（而非 `.retry(超长 delay)`）**：`.retry(3600s)` 会消耗 attempt 名额，`maxRetries=5` 的隧道很快就到"永远失败"；`.giveUp` 让 supervisor 转 `.reconnecting` 但**不**递增 attempt，等网络回来时 [resumeForNetworkReturn](Sources/Domain/Supervisor/ConnectionSupervisor.swift) 直接从 attempt=0 恢复。这是"暂停 vs. 终结"的分层
- **ProxyJump 顺序（首元素 = 客户端连的第一跳）与 OpenSSH `-J` 语义完全对齐**：[Tunnel.orderedJumpChain](Sources/Domain/Models/Tunnel.swift) 描述"客户端 → h1 → h2 → h3 → target"，`ssh -J h1,h2,h3 target` 表达同样顺序。这个对齐让配置迁移零心智负担：用户从 `~/.ssh/config` 里拷 `ProxyJump` 直接映射，不用反转顺序
- **测试穷举 case 的价值再次锁定**：`SSHConfigBuilderMatrixTests` 的 5 条 jumpChain 用例覆盖了"空 / 单跳 / 多跳保序 / 非法数据 / 不同 auth"5 种正交维度，未来若引入 per-host credential 只需扩到 5×2；避免 case 爆炸的方法是**先建立正交维度矩阵，再决定哪些格子需要显式测试**

- **Sprint S3 完成 · MVP β 达成 (2026-07-30)**：补齐三种转发类型 + 公钥认证 + 错误分类 UI 提示，`swift build` 全绿；`swift test` **164/164 passed, 4 skipped**（Keychain / live sshd 门控）；`GetDiagnostics` 0 err。至此覆盖 [F1 隧道类型](DESIGN.md#L47-L51) 全部 4 项（除 ProxyJump）
  - **T3.1 Remote / Dynamic Forward 引擎实现** [Sources/SSH/LibSSH2Engine.swift](Sources/SSH/LibSSH2Engine.swift)：
    - **Remote Forward (-R)** — `libssh2_channel_forward_listen_ex(session, bindHost, bindPort, &boundPort, queueMaxSize=16)` 在服务端绑定；持有 `listener: OpaquePointer` 供 disconnect 时 `libssh2_channel_forward_cancel` 释放。**为什么 accept 走非阻塞短轮询**：`libssh2_channel_forward_accept` 阻塞版本会独占整个 libssh2 session，导致 keep-alive / Local Forward 的 pump / disconnect 的取消都被卡住；改用 `libssh2_session_set_blocking(session, 0)` + 短轮询（sleep 50ms 一次 `try_accept`）后每个循环让出会话锁，其他操作能穿插进来
    - **Dynamic Forward (-D, SOCKS5)** — 本地 `bind + listen`（复用 T2.5 的 `makeListenerSocket`），每条 inbound 起一个 pump Task：先 `performSocks5Handshake(fd:)` 走 RFC 1928 no-auth 最小子集（Version=5 / Methods 协商 / CONNECT 命令 / IPv4/DomainName 目标解析 / 拒绝 UDP ASSOCIATE + BIND + GSSAPI），拿到 `(targetHost, targetPort)` 后 `libssh2_channel_direct_tcpip_ex(session, targetHost, targetPort, sourceHost, sourcePort)` 开通道，走 `bidirectionalPump`。**为什么只支持 no-auth**：MyTunnel 的 SOCKS5 端口只监听 localhost，物理层已经隔离；额外做用户名密码校验只是负担
    - **`sessionLock: NSLock` + `withSessionLock` 同步闭包 helper** — libssh2 官方**不保证**同一 `LIBSSH2_SESSION*` 上的并发调用线程安全，T2.5 只有 Local Forward 时靠 pump-per-channel 的 `NSLock` 兜住；T3.1 引入 Remote 的 accept 轮询 + Dynamic 的多 channel 开辟后，所有会话级 API 都必须串行化。为什么用同步闭包 helper 而不是直接 `sessionLock.lock/unlock`：Swift 6 严格并发下在 async 上下文直接调 NSLock 方法会触发 sendability 警告；同步闭包让 lock 生命周期收敛到一个作用域，编译期检查通过
    - **disconnect 增补** — 除了 T2.5 已有的 pump task cancel + fd close 外，新增遍历 `remoteListeners` 调 `libssh2_channel_forward_cancel(listener)` 释放服务端绑定的端口；`failAndFinish` 同理走一次同款清理，保证任一失败路径都不泄漏远端端口
    - **明确落地边界**：`spec.direction == .remote / .dynamic` 时不再抛 `.notImplemented("... will be delivered in T3.1")`，与 [SSHEngine.SSHForwardSpec](Sources/SSH/SSHEngine.swift) 协议同步

  - **T3.2 公钥认证 + passphrase Prompt** [Sources/UI/TunnelEditor/TunnelEditorViewModel.swift](Sources/UI/TunnelEditor/TunnelEditorViewModel.swift)：
    - [TunnelEditorDraft](Sources/UI/TunnelEditor/TunnelEditorViewModel.swift) 扩展 4 个字段 —— `identityFile: URL?`（私钥文件位置）+ `usePassphrase: Bool`（是否需 Keychain 存 passphrase）+ `passphrase: String`（新建时用户输入，编辑时留空表示保留既有）+ `kind: TunnelKind`（同时支撑 T3.4 动态表单）
    - **`effectiveAuth` 派生属性** — `viewModel.draft.auth == .publicKey` 时结合 `identityFile / usePassphrase` 生成 `AuthMethod.publicKey(identityFile: keychainRef: passphraseInKeychain:)`，让 backend 保存路径只关心"最终形态"
    - **`needsKeychainRef / keychainRefIfNeeded / writeKeychainIfNeeded` helper** — 私钥 passphrase 的 Keychain 账号形状 `passphrase:<host>@<identityFile.lastPathComponent>` 与 [CredentialAccountKey](Sources/Domain/CredentialService.swift) 保持一致（避免 CredentialService fetch 时找不到）；空 passphrase 编辑既有隧道时**不擦除 Keychain**（延续 T2.9 的"改 name 但保留密码"契约）
    - **`validate()` 增补** — `.publicKey` 时 `identityFile != nil`；`kind == .dynamic` 时 `listenPort ≥ 1` + 跳过 `targetHost / targetPort` 校验（dynamic 目标是 client 侧动态决定的）
    - **[TunnelEditorView](Sources/UI/TunnelEditor/TunnelEditorView.swift)** 新增私钥选择 Section：`.fileImporter` 弹 macOS 标准文件对话框（`allowedContentTypes = [.data]`，不做扩展名限制以兼容 `id_ed25519 / id_rsa` 等无后缀文件）；`usePassphrase` 开关 → `SecureField` passphrase 输入；编辑既有隧道时 placeholder = "留空 = 保持不变"

  - **T3.3 错误分类枚举 `TunnelError` + UI Toast 组件** — 新增两文件：
    - [Sources/Domain/TunnelError.swift](Sources/Domain/TunnelError.swift)：`public struct TunnelError: Error, Equatable, Sendable, Identifiable, LocalizedError`。**为什么 struct 而非 enum**：需要携带 `id: UUID`（供 Toast 队列 dedup）+ `category / title / message / hint / isRetryable` 5 个正交维度，enum + associated values 覆盖起来 case 爆炸；struct + `Category` 内嵌枚举更清晰。6 大 Category：`auth`（用户输错密码/私钥）/ `network`（DNS 失败 / 拒连）/ `hostKey`（指纹不匹配 —— 安全事件）/ `config`（配置层错，编辑器应该拦住但没拦住）/ `forward`（端口占用 / target 不可达）/ `internalError`（不应发生的兜底）
    - `TunnelError.from(SSHEngineError)` / `.from(SSHConfigBuildError)` / `.from(CredentialServiceError)` 三个静态归一化入口 —— 每个底层错误映射到明确的 Category + 人类可读 title + 修复 hint + isRetryable 布尔（例如 `.authenticationFailed → isRetryable=false`，因为裸重试只会锁账户；`.connectFailed → isRetryable=true`）
    - [Sources/UI/Common/ToastCenter.swift](Sources/UI/Common/ToastCenter.swift)：`@MainActor public final class ToastCenter: ObservableObject`。`@Published toasts: [TunnelError]` 队列 + `present(_:)` 入队 + 自动关闭（可重试或 network/forward 类默认 5s，其他类需用户手动确认才走）+ `coalesceByCategory` 折叠同 Category 同 title 的连续错误（避免重连风暴时 Toast 铺满屏幕）
    - `ToastOverlayView` SwiftUI 视图挂到 [MainWindowView](Sources/UI/MainWindow/MainWindowView.swift) 顶层（`.overlay(alignment: .top)`）；通过 `@EnvironmentObject` 注入避免每层显式传参
    - **未来**：`TunnelError.from(TunnelManagerEvent)` / supervisor `.gaveUp` 事件自动 present 到 Toast —— 留待 Sprint 4 与 NetworkMonitor 集成时统一

  - **T3.4 编辑器动态表单** [Sources/UI/TunnelEditor/TunnelEditorView.swift](Sources/UI/TunnelEditor/TunnelEditorView.swift)：
    - Forward Section 顶部新增 `Direction` `Picker(pickerStyle: .segmented)`：`Local (-L) / Remote (-R) / Dynamic (SOCKS5)`；绑到 `viewModel.draft.kind`
    - **动态显隐规则**：
      - `.local` — Listen host/port 本地 + Target host/port 展示（同 T2.9）
      - `.remote` — Listen host/port label 改成 "Bind host (server-side)" + hint "远端可达" + Target host/port 依然展示（走 SSH 隧道后连到远端能访问的目标）
      - `.dynamic` — 只显示 Listen host/port，隐藏整个 Target 输入区（listenPort ≥ 1）
    - **动态标题**：`forwardSectionTitle` / `listenHostPlaceholder` / `listenPortLabel` / `listenPortRange` 全部 `switch draft.kind`
    - `validate()` 已在 T3.2 阶段配套改造完成（listenPort 下界按 kind、target 字段仅 `.local/.remote` 校验）

  - **T3.5 集成测试** — 两条新增测试文件：
    - [Tests/MyTunnelTests/SSHConfigBuilderMatrixTests.swift](Tests/MyTunnelTests/SSHConfigBuilderMatrixTests.swift)：**3 TunnelKind × 2 AuthMethod = 6 组合** 显式覆盖 `SSHConfigBuilder.build`：`local/password / local/publicKey / remote/password / remote/publicKey / dynamic/password / dynamic/publicKey`；每条断言 `cfg.forwards.first?.direction` + 关键字段传递。**dynamic 分支专门断言 targetHost/Port 被忽略**（`XCTAssertEqual(cfg.forwards.first?.targetHost, "", "dynamic 忽略 target*")`），锁定 T3.4 "dynamic 不校验 target" 的语义在配置层也一致
    - [Tests/MyTunnelTests/TunnelErrorMappingTests.swift](Tests/MyTunnelTests/TunnelErrorMappingTests.swift)：覆盖 3 个 `TunnelError.from(...)` 入口的**所有 case**（穷举 SSHEngineError / SSHConfigBuildError / CredentialServiceError），每条断言 category / isRetryable / hint 非空。例如 `testAuthenticationFailedMapsToAuthCategoryNotRetryable`（认证失败不可裸重试）、`testHostKeyMismatchIsAlwaysHostKeyCategory`（永远不可重试）、`testConnectFailedIsRetryable`（网络类默认可重试）
    - **为什么这两条测试是 β 收官的关键**：Sprint 3 的三个交付面（多转发类型 / 公钥认证 / UI Toast）在生产代码里由 3 层组件协作，若某层的映射函数漏了新 case，编译不报错但用户会看到"错误分类为 internalError"这种废信息；穷举测试锁住 case 分支，未来新加 case 时忘了写映射立刻 fail

  - **修复的坑（沿途）**：
    - **libssh2 会话并发访问 UB** — Remote accept 轮询与 keep-alive、Local pump 并发调用 `libssh2_*` API 会踩 double-free 或错乱 channel；引入 `withSessionLock` 同步闭包 helper 统一保护
    - **Task 类型不匹配** — pump task 闭包若隐式返回可选类型会与 `pumpTasks: [Task<Void, Never>]` 不兼容；显式 `return ()` 修复
    - **CredentialServiceError case 名写错** — TunnelError.from 曾用不存在的 `.missingKeychainReference / .promptCancelled`；已按 [CredentialServiceError](Sources/Domain/CredentialService.swift) 实际定义（`.hostMissing / .configurationInvalid / .userCancelled / .underlying`）修正
    - **Swift 6 async 上下文 NSLock 警告** — 直接 lock/unlock 触发 sendability warning；helper closure 收敛作用域后消解

  - **[PLAN.md](PLAN.md) Sprint 3 全部 5 个任务 → ✅**；`swift build` 全绿；`swift test` **164/164 passed, 4 skipped**（Keychain / live sshd 门控）；`GetDiagnostics` 0 err

### Notes (Sprint 3)
- **Sprint S3 全部 5/5 完成**（T3.1 / T3.2 / T3.3 / T3.4 / T3.5）。下一步 **Sprint 4 · Beta α**：MenuBarExtra 常驻 + NetworkMonitor 断网重连联动 + ProxyJump 多跳
- **明确不做的三件事**（防止 T3.x 无边界膨胀）：(1) `TunnelError.from(TunnelManagerEvent)` 自动化 Toast → Sprint 4 与 NetworkMonitor 集成时统一；(2) known_hosts 持久存储 + TOFU 交互 UI → T6.2；(3) Touch ID 保护 passphrase Keychain → T6.1。这三条如果强行塞进 Sprint 3 会破坏与 [DESIGN §12 里程碑](DESIGN.md#L516-L516) 的排期
- **为什么 SOCKS5 只做 no-auth**：MyTunnel 的动态转发监听默认 `127.0.0.1`（本机 loopback），物理层已经隔离；额外做 SOCKS5 用户名/密码校验只是 UI 复杂度。若未来支持 LAN 内暴露（暂无需求），再加 method=2 分支
- **libssh2 remote forward 的非阻塞短轮询节奏（50ms）**：太快浪费 CPU（sleep 也不是免费的）；太慢让 inbound 连接建立感受延迟。50ms 是典型经验值（tcpdump/websocket ping 常用）；Sprint 4 若发现瓶颈可以改造成 kqueue notify + libssh2 事件驱动，但那需要引擎侧大改
- **`TunnelError.hint` 的写作准则** —— 提示"用户如何 self-serve 修复"而不是"错误的技术描述"。例如 `.authenticationFailed` 的 hint 是 "确认用户名、密码或私钥 / passphrase 是否正确"，而不是 "SSH_ERROR_AUTHENTICATION_FAILED (14)"。这个准则保证 Toast 直接可行动
- **测试穷举 case 的价值再强调**：TunnelError 三个 from(...) 入口对应的 3 个底层 error type 未来一定会加新 case（比如 SSHEngineError 补 `.tooManyChannels`）；穷举测试会挂在缺映射的那条上，让新 case 上线前必须显式决定 Category / isRetryable —— 这是**契约锁定**而非防守测试

- **Sprint S2 T2.9 + T2.10 完成 (2026-07-30)**：隧道编辑器 Sheet 落地 + 状态机/Keychain 覆盖收官，`swift test` **129/129 passed, 3 skipped**（原 111 + T2.9 编辑器 11 + T2.10 补丁 4 + T2.9 集成 3 = 129；`swift build` 全绿；`GetDiagnostics` 0 err）
  - **T2.9 编辑器视图模型** [Sources/UI/TunnelEditor/TunnelEditorViewModel.swift](Sources/UI/TunnelEditor/TunnelEditorViewModel.swift)：值类型 [TunnelEditorDraft](Sources/UI/TunnelEditor/TunnelEditorViewModel.swift) 承载表单状态（General / Connection / Local Forward 三块）。**为什么不直接绑 `Tunnel @Model`**：(1) SwiftData `@Model` 实例 mutation 立即持久化，与"用户点 Cancel 就丢弃"的表单语义直接冲突；(2) `@Model` 属性跨 actor 传到 `@MainActor` view model 会踩 Sendable 警告；(3) 值类型 draft 可 `Equatable` 判 dirty、可 `Codable` 序列化（未来做崩溃恢复的地基）；与 [T2.8 TunnelListItem](Sources/UI/MainWindow/TunnelListViewModel.swift) 同款"UI 快照 vs. 持久化模型"分层
  - **错误码枚举** [TunnelEditorError](Sources/UI/TunnelEditor/TunnelEditorViewModel.swift)：`.nameEmpty / .hostnameEmpty / .userEmpty / .hostPortInvalid(Int) / .listenHostEmpty / .listenPortInvalid(Int) / .targetHostEmpty / .targetPortInvalid(Int) / .passwordRequired / .persistenceFailed(String)`。**为什么枚举而不是 String**：让 UI 层能做 i18n 与字段精确定位 —— 每个 case 提供 `field: TunnelEditorField?` 映射到 `.name / .hostname / .hostPort / .user / .password / .listenHost / .listenPort / .targetHost / .targetPort`（仅 `.persistenceFailed` 返 nil，因为底层失败无明确字段归属）
  - **顺序敏感校验** [validate(draft:)](Sources/UI/TunnelEditor/TunnelEditorViewModel.swift)：静态纯函数，按用户从上往下填表的顺序返回**第一个**错误 —— 让 UI 逐字段引导用户修复，而不是一次性冒一堆红。`listenPort=0` 视为合法（OS 分配随机端口）与 [ForwardBinding.listenPort](Sources/Domain/Models/TunnelValueTypes.swift) 契约一致；`hostPort / targetPort` 都要求 `1...65535`
  - **Backend 协议** [TunnelEditorBackend](Sources/UI/TunnelEditor/TunnelEditorViewModel.swift) `Sendable`：`saveNew(draft:) → UUID / saveExisting(id:, draft:) / loadExisting(id:) → draft`。为什么抽协议：view model 只关心"保存 / 加载"两个动作，不需要知道 SwiftDataStore + KeychainStore 的组合细节 —— 测试用 `FakeEditorBackend`（NSLock + `@unchecked Sendable`）即可全覆盖
  - **生产实现** [TunnelEditorStoreBackend](Sources/UI/TunnelEditor/TunnelEditorViewModel.swift)：`saveNew` = 建 [HostAlias](Sources/Domain/Models/HostAlias.swift)（`.password` 时置 `keychainRef = "ssh:<user>@<host>:<port>"` 与 [CredentialAccountKey](Sources/Domain/CredentialService.swift) 形状一致）→ 建 [Tunnel](Sources/Domain/Models/Tunnel.swift) 挂载它 → 可选 `keychain.setString(password, account: ref)`。`saveExisting` = `store.updateTunnel(id:mutate:)` 内改 tunnel + host 各字段 → Keychain **upsert**（如果 `keychainRef` 缺则按 draft 构造）。**关键设计**：编辑时**空密码不擦除既有 Keychain item** —— 用户"改 name 但保留密码"是常见路径，若无脑覆盖会静默丢失凭证。`loadExisting` 从 store 读回 draft，password 字段**永远返空**（安全约束：Keychain 只读不回显 UI）
  - **Sheet 视图** [Sources/UI/TunnelEditor/TunnelEditorView.swift](Sources/UI/TunnelEditor/TunnelEditorView.swift)：SwiftUI `Form + .formStyle(.grouped)` 三 Section —— General（Name / Auto-start / Auto-reconnect / Max retries with Stepper `0…20` 显示 `∞` 当为 0）/ Connection（Hostname / Port / User / Auth 分段控件 password vs publicKey / Password `SecureField` 仅 `.password` 时可见，编辑既有隧道时 placeholder = "留空 = 保持不变"）/ Local Forward（Listen host+port / Target host+port）。**端口输入**：用 `NumberFormatter` 硬约束 `min/max`，防止用户输入负数或超范围。Error banner 承载 `TunnelEditorError.localizedDescription`；Footer Cancel + Save 双按钮，`isSaving` 时禁用 + `ProgressView`；`.keyboardShortcut(.cancelAction/.defaultAction)` 支持键盘操作
  - **入口** [TunnelListView](Sources/UI/MainWindow/TunnelListView.swift)：`+ New` 按钮 → `editorTarget = .new`；行 `contextMenu { Edit… }` → `editorTarget = .edit(id)`；`.sheet(item: $editorTarget)` 挂内部 `EditorTarget` 枚举（`Identifiable + Hashable`，`id = "new" / "edit-<uuid>"`）。**为什么用枚举而非 UUID?**：SwiftUI `sheet(item:)` 需要 `Identifiable`，用 UUID 直接绑与"新建（无 UUID）"语义冲突；枚举各分支各自 ID 更干净
  - **模块边界解耦**：[MainWindowView](Sources/UI/MainWindow/MainWindowView.swift) 新增 `editorBackendProvider: () -> TunnelEditorBackend?` 参数（默认 `{ nil }`）；`TunnelListView` 转发。**为什么闭包而不是 @EnvironmentObject**：编辑器 backend 由 App target 的 [AppState](Sources/App/AppState.swift) 装配，UI target 不能反向依赖 App target；用闭包传入保持 UI 模块可独立编译、独立测试。bootstrap 前 provider 返 nil，New/Edit 按钮 disabled + 提示"等待应用装配完成…"
  - **装配** [AppState.bootstrap](Sources/App/AppState.swift)：`self.editorBackend = TunnelEditorStoreBackend(store: store)`（复用 `SwiftDataStore` 实例保证读写一致性；`KeychainStore()` 默认 `service = com.mytunnel.app`）；[MyTunnelApp.swift](Sources/App/MyTunnelApp.swift) 主 scene 传入 `{ [appState] in appState.editorBackend }`
  - **保存后回调** `vm.onSaved = { _ in Task { await mainVM.reloadFromStore() } }`：编辑器保存成功后触发 [TunnelListViewModel.reloadFromStore](Sources/UI/MainWindow/TunnelListViewModel.swift) 主动刷新主列表 —— 用户能立刻看到新建的隧道，不需要手动重启 App
  - **Package 依赖调整** [Package.swift](Package.swift)：`MyTunnelUI` target 新增 `MyTunnelPlatform` 依赖 —— 编辑器 backend 需 `KeychainStore`。此前 UI 层不接触 Keychain，T2.9 打通"编辑器 → Keychain"路径时暴露这个 gap
  - 11 条 [TunnelEditorViewModelTests](Tests/MyTunnelTests/TunnelEditorViewModelTests.swift) 全绿：
    - 校验：`testValidationRejectsEmptyName / testValidationRejectsEmptyHostname / testValidationRejectsInvalidHostPort / testValidationRejectsEmptyUser / testValidationAllowsListenPortZeroForRandom / testValidationRejectsInvalidListenPort / testValidationRejectsEmptyTargetHost / testValidationRejectsInvalidTargetPort / testValidationErrorFieldMappingIsExhaustive`（穷举 error→field 映射）
    - 保存：`testSaveNewRoundTrip`（合法 draft → backend.savedNew 记录 + `onSaved(UUID)` 回调触发）/ `testSaveNewSurfacesValidationErrorAndSkipsBackend`（校验失败短路，backend 不被调用）/ `testLoadExistingPrefillsDraft`（编辑模式打开时预填）/ `testSaveExistingCallsSaveExistingNotSaveNew`（不误走新建分支）/ `testSaveSurfacesBackendPersistenceError`（backend 抛错透传到 `lastError`）

  - **T2.10 状态机 + Keychain 往返收官**：
  - **既有 [KeychainStoreTests](Tests/MyTunnelTests/KeychainStoreTests.swift) 10 条**（本次未改，验收 T2.10 独立层）：set/get 无损 + set 是 upsert 不 duplicate + get/delete missing → `.notFound` + set→delete→get 抛 `.notFound` + `exists` 幂等 + 二进制安全（含 NUL + 非法 UTF-8）+ 4KiB 大 payload + String 便捷方法（中文 + emoji）+ 独立 account 互不干扰 + service 隔离；`MYTUNNEL_SKIP_KEYCHAIN=1` 门控 CI
  - **既有 [ConnectionSupervisorTests](Tests/MyTunnelTests/ConnectionSupervisorTests.swift) 10 条**（T2.6 落地时已有，验收状态机 5 态矩阵）+ **本次新增第 11 条** `testRetryNowIgnoredWhenConnected`：从 `.connected` 触发 `retryNow` 后 sleep 100ms 观察窗口，断言状态仍为 `connected` 未被误重置。**为什么补这条**：`retryNow` 是 UI 电源按钮在 `.failed` 状态下的复活入口，但用户快速连点 UI 时会在 `.connected/.connecting/.disconnected` 上误触发；[实现](Sources/Domain/Supervisor/ConnectionSupervisor.swift) 明确用 `switch state` 让这三个分支走 `logger.debug + return` no-op，但缺一条测试锁死行为 —— 补上后若未来重构误改成"任意状态都重连"会立即挂
  - **本次新增跨层集成** [Tests/MyTunnelTests/TunnelEditorRoundTripTests.swift](Tests/MyTunnelTests/TunnelEditorRoundTripTests.swift) 3 条（`SwiftDataStore.inMemory()` + 真实 `KeychainStore(service: uuid)` UUID 前缀隔离）：
    - `testSaveNewThenLoadReturnsEquivalentDraft`：saveNew 一个含密码的 draft → loadExisting 回读；断言 9 个字段等价 + password 为空（回显安全约束）+ Keychain 侧 `ssh:deploy@bastion.prod:22` 账号能读到 "s3cret"
    - `testSaveExistingUpdatesTunnelAndUpsertsKeychain`：先 saveNew (pw-v1) → saveExisting 改 name/maxRetries/targetPort + password 到 pw-v2 → 断言隧道字段更新 + Keychain 走 upsert 到 pw-v2（第二次不残留 duplicate item，不再是 v1）
    - `testSaveExistingWithEmptyPasswordDoesNotOverwriteKeychain`：saveNew 后编辑时留空 password → 断言 Keychain 仍是 "keep-me"（编辑器"改 name 但保留密码"路径）
  - **为什么这条集成测试是 T2.10 的增量价值**：前两组测试是**独立层内** round-trip，本 suite 验证的是**用户实际编辑流程**（view model → backend → SwiftData 写入 → Keychain upsert → 再读回来重建同一 draft），能捕获任何一层键名/编码/关系映射错位 —— 这些 bug 仅靠层内测试无法暴露

  - **[PLAN.md](PLAN.md) T2.9 → ✅ / T2.10 → ✅**；`swift build` 全绿；`swift test` **129/129 passed, 3 skipped**（原 111 + T2.9 视图模型 11 + T2.10 补丁 4 集成 3 = 129）；`GetDiagnostics` 0 err

- **Sprint S2 T2.8 完成 (2026-07-30)**：主窗口 SwiftUI 三栏布局 + `TunnelListViewModel` 桥接 `TunnelManager` 落地，`swift test --disable-sandbox` **111/111 passed, 3 skipped**（新增 11 条 `TunnelListViewModelTests` 全绿；`GetDiagnostics` 0 err）
  - [Sources/UI/MainWindow/TunnelListViewModel.swift](Sources/UI/MainWindow/TunnelListViewModel.swift)：`@MainActor final class TunnelListViewModel: ObservableObject` —— 主窗口视图与领域层的**唯一桥梁**。为什么 `ObservableObject + @Published` 而非 `@Observable`：项目最低 macOS 14，`@Observable` 与 `@Published` 二选一，前者与 `@EnvironmentObject` 组合在 SwiftUI 里尚不成熟；而现有 [AppState](Sources/App/AppState.swift) 已用 `ObservableObject`，保持一致降低概念栈
  - **抽 [TunnelListBackend](Sources/UI/MainWindow/TunnelListViewModel.swift) 协议**：`Sendable` 契约仅暴露 `fetchTunnels / snapshotAll / events / start / stop / retryNow / reload` 七个 async 方法族。为什么抽协议：(1) [TunnelManager](Sources/Domain/TunnelManager.swift) 有 `@available(macOS 14, *)` 门控与 actor 隔离，UI 层测试直接 mock actor 麻烦 —— fake backend 就是普通 class 加 NSLock；(2) 视图不再感知 SwiftData/Keychain 存在，重构存储层不需改视图；(3) 主窗口与菜单栏可以共享同一实例
  - **快照模型 [TunnelListItem](Sources/UI/MainWindow/TunnelListViewModel.swift)** vs. `Tunnel @Model`：SwiftData 实例绑定在 [SwiftDataStore.ModelContext](Sources/Domain/Persistence/SwiftDataStore.swift) 上，跨 actor 传到 `@MainActor` 视图会踩到 Sendable 警告与 context 隔离；`TunnelListItem: Identifiable + Equatable + Sendable` 是 UI 层最小快照，让 SwiftUI diff 与测试断言都直白。字段：`id / name / kind / listenSummary / targetSummary / state` —— `listenSummary` 派生自首个 binding（`host:port`），`.dynamic` 或空 binding 给 `"—"`
  - **生产 backend [TunnelManagerBackend](Sources/UI/MainWindow/TunnelListViewModel.swift)**：职责边界严格分层 —— `fetchTunnels()` 走 store 拿"**配置**"（name / bindings / host），`snapshotAll()` 走 manager 拿"**运行时**"（state），二者在 view model 里 zip 到 `TunnelListItem`。这样 store 更新（改名 / 加 tunnel）与 manager 更新（连接状态变化）独立触发都能正确刷新，不会有一路更新覆盖另一路的 bug
  - **事件驱动全量刷新**：`bootstrap()` → `reloadFromStore + refresh + 订阅 manager.events` → 每个事件重新 `snapshotAll()` 覆盖 items 的 state。为什么全量刷新而非增量：(1) T2.8 规模 ≤ 数十条隧道，全量 snapshot 开销微不足道；(2) 事件驱动增量维护要处理"事件丢失"边界（Task 取消 / 重连 / 多次 register）—— pull 全量语义天然正确；(3) view model 无需维护副本状态，代码短更好审。**幂等 bootstrap**：多次调用只保留一条 event 订阅（`eventTask?.cancel()` 后重建），防止热重启 view 时 leak
  - **保状态 `reloadFromStore()`**：store 侧 `fetchTunnels()` 返回 stub state（store 不知道运行时），如果直接覆盖 UI items 会闪一下 `.disconnected`。做法是**用旧 items 里的 state 覆盖新 store 拉出的 stub state**（按 id 匹配），然后清掉选中但已删除的 selection —— 防悬空 detail 面板。这个策略让"改名 / 加 tag"这类纯配置修改**不打断连接的视觉呈现**
  - **Actions 用 Task 转发** [start / stop / retryNow](Sources/UI/MainWindow/TunnelListViewModel.swift)：每个 action 起一个 `Task { await backend.op(); await refresh() }`。为什么起 Task 而不是 `async` public API：(1) SwiftUI Button action 是 sync 闭包，直接 `await` 不合法；(2) 起 Task 后 UI 立即返回，backend 处理时 loading state 由后续事件驱动；(3) `start` 抛错时把 `error.localizedDescription` 写到 `@Published lastError`，UI 可以监听显示 alert 但**不阻塞下一次点击**（错误恢复友好）
  - **"电源按钮" 语义** [toggle](Sources/UI/MainWindow/TunnelListViewModel.swift)：`.disconnected → start / .failed → retryNow / .connecting|.connected|.reconnecting → stop`。为什么在 view model 里做而不是 view：(1) 语义上是"业务决策"（何时算需要 retry vs. 新连接），归属 view model；(2) 测试可以直接断言 toggle 后 backend 收到的调用，不需要 UI 测试框架；(3) 单一入口方便未来扩展（例如"长按 → 强制重连"）
  - **派生属性 [filteredItems / groupCounts](Sources/UI/MainWindow/TunnelListViewModel.swift)**：`filteredItems` = items 先按 `groupFilter` 过滤运行态（`.all / .active(state.isActive) / .failed(case .failed)`），再按 `searchText.trimmingCharacters(in: .whitespacesAndNewlines).lowercased().contains` 匹配 `name`。`groupCounts: [TunnelGroupFilter: Int]` 供侧边栏 3 个入口显示徽章。为什么用 computed property 而非 `@Published`：Swift 5.9+ SwiftUI 自动跟踪 `@Published` 上游变化，computed 属性访问会重新计算 —— O(n) 遍历对 n≤50 是零成本
  - **视图切换到真实模型**：
    - [SidebarView](Sources/UI/MainWindow/SidebarView.swift)：3 个分组入口 (`.all / .active / .failed`) + 计数徽章 (`viewModel.groupCounts[group, default: 0]`) + `viewModel.groupFilter` 双向绑定。图标：`tray.full / dot.radiowaves.left.and.right / exclamationmark.triangle`
    - [TunnelListView](Sources/UI/MainWindow/TunnelListView.swift)：`List(selection: $viewModel.selection)` + `.searchable(text: $viewModel.searchText)` + `ForEach(viewModel.filteredItems)`。行内容：`StatusIndicator(state:)`（5 态色环 + spinner）+ `name (headline)` + `subtitle` (`listenSummary → targetSummary`) + 电源按钮（`.disconnected` power / `.connecting` spinning arrow / `.connected` power.circle.fill / `.reconnecting` arrow.clockwise / `.failed` exclamationmark.triangle）
    - [TunnelDetailPlaceholderView](Sources/UI/MainWindow/TunnelDetailPlaceholderView.swift)：`header(item)` (name + state badge) + `infoGrid(item)` (Listen / Target 双列) + `actions(item)` (Connect / Disconnect / Retry 三键，按状态启用)。未选中给"选择左侧隧道"引导态
  - **装配层** [AppState.swift](Sources/App/AppState.swift)：`@MainActor final class AppState: ObservableObject` 装配 `SwiftDataStore + CredentialService + TunnelManager + engineFactory { LibSSH2Engine() } + TunnelManagerBackend`。起步时 view model 挂到 [NullBackend](Sources/App/AppState.swift)（no-op event stream `AsyncStream { $0.finish() }` + 空列表），避免 `MainWindowView` 在 `.task` 完成之前渲染就崩溃 —— 这是 SwiftUI 应用启动的经典陷阱。`bootstrap()` 用 `if #available(macOS 14, *)` 门控 —— T1.x-T2.7 已经全面 macOS 14+，但保留 guard 让编译期约束显性
  - **优雅退出**：`AppState.init()` 注册 `NSApplication.willTerminateNotification` observer，通过 `DispatchSemaphore` 桥接到 `Task { @MainActor in await shutdown() }` 并 5 秒超时兜底。为什么用信号量：(1) `NotificationCenter` 回调是 sync 语境，直接 `await` 不合法；(2) 应用退出流程必须**同步阻塞**在 `applicationWillTerminate` 直到 `stopAll` 完成，否则 supervisor / engine / forward listener 都会被 SIGKILL 打断，留下"半开" SSH channel 与未 close 的 socket；(3) 5s 上限是防守 —— 若 supervisor 在 `stop()` 里挂住（不该发生），退出流程不应无限等，让用户能靠 Force Quit 兜底
  - **[MyTunnelApp.swift](Sources/App/MyTunnelApp.swift)**：`@StateObject private var appState = AppState()`，`WindowGroup.task { await appState.bootstrap() }` 触发异步装配；`MainWindowView` 与 `MenuBarExtra` **共享同一份 `appState.viewModel`**（通过 `.environmentObject`），保证主窗口与状态栏菜单看到相同的隧道状态 —— 不用维护双份订阅
  - **Package 依赖调整**：[Package.swift](Package.swift) `MyTunnelApp` 新增 `MyTunnelSSH` 依赖（`LibSSH2Engine` 从 UI 侧引用需要）；`MyTunnelTests` 新增 `MyTunnelUI` 依赖以覆盖 view model 单测。为什么原本没引 `MyTunnelSSH`：T2.7 之前 `AppState` 未组装 manager，SSH 层只在测试用 —— T2.8 把生产 `engineFactory` 拉进 app target 时暴露了这个 gap
  - 11 条 [TunnelListViewModelTests](Tests/MyTunnelTests/TunnelListViewModelTests.swift) 全绿：
    - `testBootstrapLoadsItemsAndMergesStates`：bootstrap 后 items = fetchTunnels ∪ snapshotAll 的 state
    - `testRefreshUpdatesStatesFromSnapshot`：backend 改 snapshot 后 refresh 覆盖 state
    - `testEventStreamTriggersRefresh`：事件到达触发 view model 主动 refresh（用 waitUntil 轮询避免 sleep）
    - `testGroupFilterActiveAndFailed`：`.all / .active / .failed` 三态过滤 + `groupCounts` 徽章
    - `testSearchFiltersByNameCaseInsensitive`：大小写不敏感 + trim 空白
    - `testStartInvokesBackendAndRefreshes` / `testStopInvokesBackendAndRefreshes`：action 转发到 backend + 完成后 refresh
    - `testToggleRoutesToStartStopRetry`：`.disconnected → start / .connected → stop / .failed → retryNow`
    - `testStartErrorSetsLastErrorMessage`：backend 抛错时 `lastError` 写入含"启动失败"
    - `testReloadPreservesRuntimeStateForSameIDs`：改名后 state 保留（防闪 disconnected）
    - `testReloadClearsSelectionIfDeleted`：被删除项从 selection 清除（防悬空 detail）
  - 测试用 `FakeBackend`（`NSLock` + `@unchecked Sendable`，满足 `TunnelListBackend: Sendable` 契约）+ `waitUntil(timeout:)` 轮询（20ms 步进）避免为 async 事件写死 sleep 造成测试脆弱
  - **[PLAN.md](PLAN.md) T2.8 → ✅**；`swift build` 全绿；`swift test --disable-sandbox` **111/111 passed, 3 skipped**（原 100 + 新增 11）；`GetDiagnostics` 0 err

- **Sprint S2 T2.7 完成 (2026-07-30)**：`TunnelManager` 单例聚合器 + 全局事件广播 + `TunnelsSnapshot` 聚合视图落地，`swift test --disable-sandbox` **100/100 passed, 3 skipped**（新增 9 条 `TunnelManagerTests` 全绿；`GetDiagnostics` 0 err）
  - [Sources/Domain/TunnelManager.swift](Sources/Domain/TunnelManager.swift)：`public actor TunnelManager` —— 严格对应 [DESIGN §4.3](DESIGN.md#L222-L227) 描述的"持有所有 `ConnectionSupervisor`、批量启停、事件汇总"三职责。为什么是 actor 而非 `@MainActor` 或普通 class：(1) `supervisors: [UUID: ConnectionSupervisor]` 是可变字典，多个 UI 按钮并发点击"启动 A / 停止 B"或 `reload()` 与 `start(id)` 交错时必须串行化；(2) 每个 supervisor 的 forwarder Task 只能在 actor 上下文注册/取消，避免生命周期泄漏；(3) 与下游 `ConnectionSupervisor` / `SwiftDataStore` / `CredentialService` 都是 actor 保持同构，跨层 `await` 语义清晰
  - **聚合快照双层建模**：[TunnelSnapshot](Sources/Domain/TunnelManager.swift)（`tunnelID + state`）+ [TunnelsSnapshot](Sources/Domain/TunnelManager.swift)（含 `snapshots + generatedAt`，派生 `activeCount / failedCount`）。为什么把快照单独建模而不是让 UI 直接订阅 `SupervisorEvent`：(1) UI 层"侧边栏活动数/失败数徽章"这种聚合视图，按事件增量维护 state 比 pull 全量快照更容易出 bug；(2) `Sendable + Equatable` 让 `@MainActor` view model 可以直接 diff 决定是否刷新；(3) `generatedAt` 时间戳便于遥测/日志"这个快照什么时候生成的"
  - **全局事件流** [TunnelManagerEvent](Sources/Domain/TunnelManager.swift)：`.tunnelEvent(tunnelID, SupervisorEvent) / .tunnelRegistered / .tunnelRemoved`。为什么在 `SupervisorEvent` 外再套一层：(1) 单条 supervisor 视角不知道自己属于哪条 tunnel —— manager 层必须**附加 tunnelID**，否则 UI 要维护 N 个订阅；(2) `.tunnelRegistered / .tunnelRemoved` 让 UI 感知 CRUD（reload 后新增或减少的隧道），比 UI 主动 poll `registeredTunnelIDs()` 更响应；(3) 保留 `.tunnelEvent` 透传 supervisor 全量事件，诊断/遥测层不丢信息
  - **API 分层**：`reload()` = store 全量对齐（新增注册 + 已删除移除 + **保留活跃 supervisor**，重要！UI 里 tunnel 名字改了不该断连接） / `register(tunnelID)` = 显式懒注册（测试或热添加）/ `start(tunnelID)` = 懒创建 supervisor + start（未在 store 抛 `.tunnelNotFound`）/ `stop(tunnelID)` = 保留 supervisor 实例（不从字典删除，UI 一直能读 `.disconnected` 状态）/ `retryNow(tunnelID)` / `stopAll()` = 用 `withTaskGroup` **并发** stop 所有 supervisor（退出应用时不逐条等 backoff cancel 造成 N 倍等待）/ `snapshot(tunnelID)` / `snapshotAll()`（按 UUID 排序保证输出稳定）
  - **依赖注入设计**：`store / credentialService / engineFactory / policyFactory / hostKeyPolicy` 全部可注入。**`policyFactory` 是 `@Sendable () -> ReconnectPolicy` 而非单实例**是关键选择 —— 每个 supervisor 拿自己的策略实例，避免"如果 policy 内部有状态（例如自定义 policy 计数器）多条隧道共享导致污染"。默认 `{ ExponentialBackoffPolicy() }` 保持零配置可用
  - **归一化错误** [TunnelManagerError](Sources/Domain/TunnelManager.swift)：`.tunnelNotFound(UUID) / .storeUnavailable(underlying:)`，与 SwiftDataStore 的 `.notFound` 通过 `catch StoreError.notFound` 直接映射；不 leak SwiftData 底层错误类型给 UI 层
  - **forwarder 生命周期**：每个 supervisor 起一个 `Task { for await ev in sup.events { await self?.forward(...) } }`，key 与 `supervisors` 字典同步；`stopSupervisorAndForget(id:)` 保证 stop → cancel forwarder → 从两个字典删除是原子的（都在 actor 内），杜绝"字典里没了 supervisor 但 forwarder Task 还在跑"的泄漏。`deinit` 只做同步能做的（cancel 所有 forwarder + finish stream），async 清理由调用方 `stopAll()` 负责 —— 与 [T2.6 ConnectionSupervisor.deinit](Sources/Domain/Supervisor/ConnectionSupervisor.swift) 同款思路（deinit 里发 async Task 是反模式）
  - 9 条 [TunnelManagerTests](Tests/MyTunnelTests/TunnelManagerTests.swift) 全绿：
    - `testReloadRegistersAllTunnels`：空 manager + 2 条 tunnel 的 store → reload 后 `registeredTunnelIDs()` 包含两者
    - `testStartLazilyCreatesSupervisorAndReachesConnected`：跳过 reload 直接 start —— 懒创建路径 + `.connected` snapshot
    - `testSnapshotAllAggregates`：2 条隧道只启动 1 条 → `activeCount=1 / failedCount=0` + 输出按 UUID 排序
    - `testEventBroadcastAttachesTunnelID`：从 manager.events 收到 `.tunnelEvent(id, .stateChanged(_, .connected))` 且 tunnelID 匹配
    - `testStartIsIdempotent`：同一 id 3 次 `start()` 只注册一次
    - `testStopAllReachesAllDisconnected`：2 条 connected → stopAll → 两个 snapshot 都是 `.disconnected`
    - `testReloadRemovesDeletedTunnels`：reload → deleteTunnel → reload → 收 `.tunnelRemoved` 事件 + `registeredTunnelIDs()` 空
    - `testStartUnknownTunnelThrows`：随机 UUID → 抛 `.tunnelNotFound`
    - `testRetryNowRevivesFromFailed`：`.failThenSuccess` 场景 + `autoReconnect=false` → 首失败 `.failed` → `retryNow()` 走到 `.connected`
  - **测试关键设计** —— `ManagerMockEngine`（与 `MockSSHEngine` 独立以避免跨文件符号冲突）**`.failThenSuccess` 用 static counter 跨实例计数** —— 因为 manager 里 `engineFactory` 每次新建实例，如果 counter 是实例属性，第二个实例总是"第一次"。这个坑很典型：**测试 mock 的行为语义必须匹配生产代码调用模式**（生产是"每次尝试新建 engine"），否则测试信号会误导
  - [PLAN.md](PLAN.md) T2.7 → ✅

### Notes (T2.7)
- **Sprint S2 目前 7/10 完成**（T2.1 / T2.2 / T2.3 / T2.4 / T2.5 / T2.6 / T2.7）。下一步 **T2.8 主窗口 SwiftUI：三栏布局**（对照 [DESIGN UI 草图](DESIGN.md#L379-L394)） —— 把 T2.7 的 `TunnelManager.events` + `snapshotAll()` 接到 SwiftUI 侧边栏 + 主列表 + 详情面板
- **明确不做的三件事**（防止 T2.7 无边界膨胀）：(1) 主窗口 UI 绑定 → **T2.8**；(2) MenuBarExtra 状态灯汇总 → **T4.4**（真正的 menu bar 集成需要 activityCount 之外的更多聚合，暂放；本次只提供数据源）；(3) `TunnelManagerSingleton` 应用级注入 → **T2.8 AppState** 里做（Manager 本身不做 `.shared` 单例 —— 让 `AppState` 拥有实例更便于测试替换）
- **为什么 `stop(tunnelID)` 保留 supervisor 实例而 `reload()` 移除会 stop+forget**：这是"用户意图" vs "数据源意图"的分层。用户 stop 只是"暂时不跑"—— UI 侧边栏依然需要显示这条隧道（`.disconnected` 状态）；reload 检测到 store 删除是"数据源说没这条了"—— UI 不该再看到它。这个分层让 UI 逻辑不用自己判断"这条 tunnel 应该保留 UI 位置吗"
- **`stopAll()` 用 `withTaskGroup` 并发 stop 的性能收益**：假设 N=10 条隧道，每条 stop 内部要 wake backoff + cancel + await runTask.value，串行的话最坏 N * (backoff cancel latency)；并发的话 max(single_latency)。macOS 应用退出流程 SLA 通常是 3-5s，串行 10 条真容易踩雷
- **`policyFactory` 而非 `policy: ReconnectPolicy` 的更深层原因**：Swift `Sendable` 检查下 `ReconnectPolicy` 是 protocol existential (`any Sendable`)，跨 actor 传递需要每次拷贝语义 —— 但**闭包捕获**天然复合 Sendable，"每次调用产生新实例"是最干净的语义。这也让未来支持"per-tunnel 策略"（比如用户配置了 `maxRetries=3` 而全局是 60）变得平凡：只需扩展 factory 签名接受 `Tunnel` 参数

- **Sprint S2 T2.6 完成 (2026-07-30)**：`ConnectionSupervisor` 状态机 + 自动重连 + SupervisorEvent 广播落地，`swift test --disable-sandbox` **91/91 passed, 3 skipped**（新增 10 条 `ConnectionSupervisorTests` 全绿；`GetDiagnostics` 0 err）
  - [Sources/Domain/Supervisor/TunnelRuntimeState.swift](Sources/Domain/Supervisor/TunnelRuntimeState.swift)：**5 态状态机**严格 1:1 对应 [DESIGN §4.4 状态机图](DESIGN.md#L230-L248)。为什么 5 态而非 4 态：DESIGN 原图里 `Idle → Connecting → Connected → Reconnecting/Failed` 已经收敛过，我们把 `Idle` 精确命名为 `.disconnected`（与 `SSHEngineEvent.disconnected` 对齐），去掉"是否运行过"的隐式区别。`.reconnecting(attempt, nextAttemptAt, lastError)` 携带 UI 显示倒计时需要的全部信息；`.failed(error, attempts)` 携带累计尝试次数以供遥测。全部 `Equatable + Sendable`，便于单测断言状态迁移序列
  - [SupervisorEvent](Sources/Domain/Supervisor/TunnelRuntimeState.swift)：**双层事件设计** `.stateChanged / .engineEvent / .reconnectScheduled / .gaveUp`。为什么不直接暴露 `SSHEngineEvent`：`SSHEngineEvent` 只描述"这一次尝试内部发生了什么"；`SupervisorEvent` 描述"这条隧道整体经历了什么"（含跨尝试的重连、退避、最终 give up）。UI 只订 `.stateChanged`，诊断/遥测层能拿到 `.engineEvent` 全量透传
  - [Sources/Domain/Supervisor/ReconnectPolicy.swift](Sources/Domain/Supervisor/ReconnectPolicy.swift)：**协议 + 默认实现分离**。为什么设计成"策略对象返回 [ReconnectDecision](Sources/Domain/Supervisor/ReconnectPolicy.swift) + Supervisor 消费决策"而不是"策略对象自己 sleep"：(1) 便于测试注入 `FastPolicy(delay=0)` 避免真实等待；(2) 单一职责，策略只回答"要不要重试/等多久"，执行 sleep + cancel 由 Supervisor 掌控；(3) 策略是纯函数，同一 `(attempt, error)` 输入永远得同一输出
  - [ExponentialBackoffPolicy](Sources/Domain/Supervisor/ReconnectPolicy.swift) 默认实现：`base=1s, max=60s, jitterRatio=0.2` 对齐 [PLAN T4.3](PLAN.md#L172-L172)。算法 `base * 2^(attempt-1)` clamp `[base, max]` 后叠 `[0, jitterRatio*delay]` 均匀 jitter 避免 "thundering herd"（同时断线的一堆隧道齐涌回重连服务器）。**不可重试白名单**：`.hostKeyMismatch`（密钥被替换是安全事件）/ `.authenticationFailed`（密码错，重试只会锁账户）/ `.libraryNotAvailable`（库都加载不了，重试同一次起不来）/ `.notImplemented`（功能没做，永远没做）—— 用 `switch` 强制 case 补全，加了新 case 编译期就提示是否需要归到"可/不可重试"
  - `maxRetries == 0` 语义**沿用** [Tunnel.maxRetries](Sources/Domain/Models/Tunnel.swift#L50-L51) 注释的"无限"；`autoReconnect == false` 强制 `.giveUp` 覆盖其他参数
  - [Sources/Domain/Supervisor/SSHConfigBuilder.swift](Sources/Domain/Supervisor/SSHConfigBuilder.swift)：**纯函数 mapping** `Tunnel + HostAlias + ForwardBinding + SSHCredential → SSHConnectionConfig`。为什么独立类型而非 Tunnel extension：(1) `@Model` 宏对 extension 方法有诸多限制；(2) 让映射可以被单测直接消费（无需 SwiftData 容器）；(3) 单一职责。校验规则：trim hostname、port 范围 `1...65535`、`.local/.remote` 要求 `targetHost` 非空 + `targetPort > 0`、`.dynamic` 要求 `listenPort > 0`。错误码 [SSHConfigBuildError](Sources/Domain/Supervisor/SSHConfigBuilder.swift)（`.hostMissing / .invalidEndpoint / .invalidBinding / .invalidPort`）与 `SSHEngineError` **严格分层**：后者是引擎运行时错误，前者是配置层错误，在**引擎跑起来之前**就发生
  - [Sources/Domain/Supervisor/ConnectionSupervisor.swift](Sources/Domain/Supervisor/ConnectionSupervisor.swift)：**actor 主体**。`public nonisolated let tunnelID` + `public nonisolated var events` 保护外部同步访问（延续 T2.5 的 nonisolated 精修策略）
    - **`start() / stop() / retryNow()` 全部幂等**：`start()` 已跑忽略、`stop()` 未启动或未 engine 直接返回、`retryNow()` 仅在 `.reconnecting/.failed` 生效。**`stop()` 语义"await 到清理完成"**：先 `wakeBackoff()` 解锁 sleep → `runTask.cancel()` → `await runTask.value` → 兜底 `engine.disconnect()` + forwarder cancel → 强制转 `.disconnected`。杜绝调用方 `await stop(); start()` 时的 half-open state
    - **主循环** [runLoop](Sources/Domain/Supervisor/ConnectionSupervisor.swift)：每次 [runOnce](Sources/Domain/Supervisor/ConnectionSupervisor.swift) do `fetchCredential` → `SSHConfigBuilder.build` → `engineFactory()` **新建 engine 实例**（与 T2.5 [connect-after-disconnect 强拒绝契约](Sources/SSH/LibSSH2Engine.swift) 配套 —— supervisor 侧永远不复用引擎）→ 起 [engineEventForwarder](Sources/Domain/Supervisor/ConnectionSupervisor.swift) Task 桥 `SSHEngineEvent → .engineEvent(SupervisorEvent)` → `engine.connect(config)` → 转 `.connected` + 重置 attemptCount（成功后重置是为了后续断线重连时从 attempt=1 开始）→ [awaitEngineTermination](Sources/Domain/Supervisor/ConnectionSupervisor.swift) 卡在 CheckedContinuation 等 engine `.disconnected/.failed` 或外部 cancel
    - **defer 兜底**：`runOnce` 结束时 defer 里必然 `cancel forwarder + await engine.disconnect() + engine=nil`，无论成功失败路径。这是 actor 里"必然释放资源"的正确姿势 —— actor 里的 defer 与其它 Swift defer 语义一致，只是不能触发 async 直接调用 async 方法所以裹 Task
    - **失败走策略**：`nextDecision(attempt, error, autoReconnect, maxRetries)` → `.retry(delay)` 转 `.reconnecting` + emit `.reconnectScheduled` + [sleepWithWaker](Sources/Domain/Supervisor/ConnectionSupervisor.swift)（timer Task + CheckedContinuation 可被 [retryNow](Sources/Domain/Supervisor/ConnectionSupervisor.swift) 或 `stop()` 提前唤醒） → 顶部循环再试；`.giveUp` → `.failed(err, attempts)` + emit `.gaveUp` → 主循环 return
    - **sleepWithWaker 的关键设计**：不用 `Task.sleep()`（无法被 retryNow 打断），而是 `withCheckedContinuation` + 一个 timer Task。到点或被唤醒都通过 `wakeBackoff()` resume 同一 continuation；`stop()` 也可以通过 `wakeBackoff()` 让 sleep 秒回，再靠 `Task.isCancelled` 让主循环 return —— **一套唤醒机制服务三种唤醒源**（定时到、retryNow、stop cancel）
  - **模块级消歧义修复**：`MyTunnelSSH` 模块名与其内部 namespace enum `MyTunnelSSH` 同名，`MyTunnelSSH.HostKeyPolicy` 会被编译期解析为**模块内嵌 enum `MyTunnelSSH` 的成员**而失败（Domain 侧还有一个 [HostKeyPolicy (String enum)](Sources/Domain/Models/TunnelValueTypes.swift#L16-L23)，两个同名类型无法用模块前缀消歧）。修复：在 [SSHEngine.swift](Sources/SSH/SSHEngine.swift) 新增 `public typealias SSHHostKeyPolicy = HostKeyPolicy`。这是**在有命名空间冲突的模块设计里对外提供无歧义引用**的通用模式
  - [Tests/MyTunnelTests/ConnectionSupervisorTests.swift](Tests/MyTunnelTests/ConnectionSupervisorTests.swift) 新增 10 条：
    - `testStartReachesConnected`：happy path，状态迁移前两步 `[connecting, connected]`
    - `testStartIsIdempotent`：连调 3 次 `start()` 只 emit 一次 `.connecting`
    - `testStopFromConnectedReachesDisconnected`：从 `.connected` 平滑退出
    - `testStopIsIdempotent`：未 start 也可 stop、连调不 crash
    - `testConnectFailureLeadsToReconnecting`：`.connectFailed` → `.reconnecting(attempt=1)` + emit `.reconnectScheduled(attempt=1)`
    - `testMaxRetriesExhaustedGivesUp`：`maxRetries=2` 到顶 → `.failed(attempts > 2)` + emit `.gaveUp`
    - `testHostKeyMismatchIsTerminal`：不可重试错误一次即 `.failed(attempts=1)`，`maxRetries=100` 也不重试
    - `testStopInterruptsReconnecting`：`SlowPolicy(delay=30s)` 让 supervisor 卡在 sleep，`stop()` 必须 **< 1s** 返回
    - `testRetryNowFromFailed`：`.failed` 状态下 `retryNow()` 走一次新的尝试到 `.connected`
    - `testConfigInvalidGoesToFailed`：hostname 空的脏数据（绕过 UI 校验）→ `SSHConfigBuildError` → `.unexpected` → `.failed`
  - **测试关键设计** —— `MockSSHEngine`（`@unchecked Sendable` + 内嵌 `Counter` NSLock 类避免 async 上下文调用 NSLock 的警告）+ `FastPolicy(delay=0)` / `SlowPolicy(delay=30s)` 隔离 libssh2 与真实 sleep。**这里的 mock 策略沿用 T2.4 的思路**：把可编程行为分成"场景枚举"（`.successStayConnected / .connectFails / .failThenSuccess`），让每个测试 case 描述性地选一个场景。相比传统 mock 库（Cuckoo / Mockingbird）这种手工 mock **更清晰、编译更快、`Sendable` 检查明确**
  - [PLAN.md](PLAN.md) T2.6 → ✅

### Notes (T2.6)
- **Sprint S2 目前 6/10 完成**（T2.1 / T2.2 / T2.3 / T2.4 / T2.5 / T2.6）。下一步 **T2.7 `TunnelManager` 单例 + 事件广播** —— 把多个 supervisor 聚合成"全局隧道状态视图"，供 UI 层订阅
- **明确不做的三件事**（防止 T2.6 无边界膨胀）：(1) `NetworkMonitor`（NWPathMonitor）联动 → **T4.2**；(2) known_hosts 持久存储（TOFU 交互 + `~/.ssh/known_hosts` 解析写入）→ **T2.7+ / T6.x**；(3) `retryNow()` 的 UI 展示（进度条 / 倒计时组件）→ **T2.8/T4.4**。这三条如果在 T2.6 塞进来，会让状态机层与 UI 层耦合过早
- **awaitEngineTermination 的 CheckedContinuation 边缘情况**：如果 `engine.connect(config)` 内部**同步失败**（yield `.failed` 后立刻抛错），forwarder Task 可能在 `awaitEngineTermination` 前就收到 `.failed` 事件并调用 `wakeEngineTermination`——那时 `terminationWaker` 还是 nil，`guard let w` 直接返回，导致 `awaitEngineTermination` 卡死。目前的 mock 测试没暴露这个 case，但 libssh2 引擎正常路径是 `connect()` **完成后**才进入 `awaitEngineTermination`（成功进入监听态时才 await），失败路径根本不会走到 `awaitEngineTermination`——所以实际生产没这个问题，但注释里得写清 invariant。TODO：Sprint S3 T3.5 集成测试时用 `MockSSHEngine.scenario = .yieldFailedInConnect` 显式验证
- **`attemptCount` 重置时机**：`.connected` 后重置为 0。这是"每次成功建立会话都算全新窗口"的语义——如果连接稳定跑了 3 小时后网络抖动断线，重连从 attempt=1 开始（backoff 从 1s 起步），而不是从"这条隧道生涯累计失败的第 N 次"起步。**这是符合用户直觉的重连体验**：稳定跑一段时间后的偶发断线不应该被历史失败拖累到 60s 长等待
- **`SSHHostKeyPolicy` typealias 位置的选择**：放在 [SSHEngine.swift](Sources/SSH/SSHEngine.swift) 而不是新建独立文件，是为了让"消歧义"的原因**和 `HostKeyPolicy` 的定义在同一屏幕**——读者看到 enum 定义时立刻看到"跨模块引用请用 SSHHostKeyPolicy"的注释，避免走弯路

- **Sprint S2 T2.5 完成 (2026-07-30)**：`LibSSH2Engine` 从 Spike 骨架升级为准生产实现，`swift test --disable-sandbox` **81/81 passed, 3 skipped**（新增 5 条 `LibSSH2EngineTests` 全绿；`GetDiagnostics` 0 err）
  - [Sources/SSH/LibSSH2Engine.swift](Sources/SSH/LibSSH2Engine.swift) 类型从 `public final class @unchecked Sendable` 升级为 `public actor` —— 串行化所有会话操作，杜绝并发 `connect / disconnect / emit` 造成的竞态。**为什么这次必须 actor 而不是 KeychainStore 的 struct**：CredentialService 有 UI 副作用（弹窗），必须序列化；SSH 引擎有长生命周期资源（socket + session + pump tasks），并发 disconnect 会 double-free；`emit` 向已 finish 的 continuation yield 是 UB。KeychainStore 是无状态薄封装 → struct 足够；这两者的判据是"**是否有需要保护的可变共享状态或副作用**"，不是"是否被并发访问"
  - **`disconnect()` 幂等三重防御**：`isDisconnected` 旗标 + `eventStreamFinished` 旗标 + 每次真做清理前 guard。原 Spike 里连调两次 disconnect 会 free 同一个 session 两次触发 crash；新实现里第二次直接 no-op
  - **`deinit` 反模式修正**：原代码 `Task { [weak self] in await self?.disconnect() }`——但 `Task` 里的 `[weak self]` 在 deinit 触发时 self 已经在析构，`self?` 一定是 nil，等于什么都没做；更糟的是若 self 还没完全释放，Task 会在无效状态里 async。新版 deinit **只做同步兜底**：`libssh2_session_free` + `close(fd)` + 未 finish 的 continuation 补 finish。契约上要求调用方在丢弃引擎前**显式 `await disconnect()`**——deinit 只是安全网
  - **Local forward 从"Spike 立即 free channel"升级为真正的生产 pump**：
    - [startLocalForward](Sources/SSH/LibSSH2Engine.swift) → [makeListenerSocket](Sources/SSH/LibSSH2Engine.swift)（`AF_INET + SOCK_STREAM + SO_REUSEADDR + bind + listen(16)`）
    - `runAcceptLoop` 阻塞 accept；`close(listenFD)` 时内核让 accept 返回 EBADF → 检测到 EBADF/EINVAL 优雅退出（不吐 error 事件避免误诊）
    - 每条 inbound `Task` 里跑 `pumpInbound` → 开 [libssh2_channel_direct_tcpip_ex](Sources/SSH/LibSSH2Engine.swift)（channel）→ `bidirectionalPump` 两个 Task with `withTaskGroup` + `NSLock` 保护 libssh2 非并发安全（同 session 多 channel 的读写在 libssh2 里**不是**线程安全的）+ **first-to-finish cancel all** 语义（任一方向 EOF/error 就整条通道下课）
    - `disconnect()` 时 [ActiveForward.stop()](Sources/SSH/LibSSH2Engine.swift) 一次性关掉所有 listener + cancel pump tasks；不再泄漏 pump task
  - **Keep-alive**：`libssh2_keepalive_config(want_reply=1, interval=max(15, keepAliveInterval))` + 后台 `keepAliveTask` 周期 `libssh2_keepalive_send`；用 Task 而非 DispatchSourceTimer 是为了统一 cancel 语义
  - **HostKeyPolicy hook**（对齐 [DESIGN §5.3](DESIGN.md)）：[SSHConnectionConfig.hostKeyPolicy](Sources/SSH/SSHEngine.swift) 新增字段，默认 `.allowAny` 保持向后兼容；`.custom` 闭包在 handshake 完成后、emit fingerprint 事件**之前**调用——`.reject(reason:)` 抛 `.hostKeyMismatch(expected: reason, actual: fp)` 并统一走 `failAndFinish`。known_hosts 持久存储 + 交互接受留待 T2.6 supervisor（本 hook 是抽象层，具体策略可在 supervisor 注入）
  - **明确对齐 PLAN 边界**：SOCKS5/dynamic + remote forward 保留 `.notImplemented("... will be delivered in T3.1")`，避免 T2.5 越权抢 Sprint 3 工作量
  - **`connect(_:)` 中途失败统一收尾** [failAndFinish(_:)](Sources/SSH/LibSSH2Engine.swift)：emit `.failed(error)` → cancel keepAlive → stop forwards → free session + close fd → 置 `isDisconnected = true` → `finishEventStream()`；与 `disconnect()` 幂等（catch 后再 await disconnect() 直接 no-op，不重复 emit `.disconnected`）
  - **`connect after disconnect` 强制拒绝**：抛 `.unexpected("engine already disconnected; construct a new instance")`。**为什么不允许复用**：half-open state（keepAlive/pump 已 cancel、continuation 已 finish、socket 已 close）恢复起来分支太多；强制新实例保证每次 connect 都是干净状态，也让日志按引擎实例 ID 关联更清晰
  - **`nonisolated` 精修** —— `identifier` / `events` / `eventStream` / `eventContinuation` 保持 external 同步可访问，保护 T1.5 已有测试契约 `let stream = engine.events`（同步）不需要改成 `await engine.events`。**这是"改内部并发模型但不破外部 API"的关键手法**：actor 类型可以显式声明"这个属性/方法不需要 actor hop"，从而在保留内部安全性的同时对外看起来像普通类型
  - **`SSHEngine` 协议** [Sources/SSH/SSHEngine.swift](Sources/SSH/SSHEngine.swift) 新增：
    - [HostKeyPolicy](Sources/SSH/SSHEngine.swift) 枚举 `.allowAny / .custom(closure)`
    - [HostKeyDecision](Sources/SSH/SSHEngine.swift) `.accept / .reject(reason:)`
    - `SSHConnectionConfig.hostKeyPolicy` 字段（有默认值 `.allowAny`，**向后兼容不破坏 T1.2/T1.3/T1.5 已有调用点**）
  - [Tests/MyTunnelTests/LibSSH2EngineTests.swift](Tests/MyTunnelTests/LibSSH2EngineTests.swift) 新增 5 条：
    - `testDisconnectIsIdempotent`：`LibSSH2Engine()` → `disconnect()` × 2 不崩
    - `testDisconnectDoesNotDoubleEmit`：collector 只收到 ≤ 1 次 `.disconnected` 事件
    - `testConnectAfterDisconnectRejected`：connect → disconnect → connect 必须抛 `.unexpected`
    - `testHostKeyPolicyRejectAbortsHandshake`（live 门控 `MYTUNNEL_RUN_LIVE_SSHD=1`）：`.custom { _, _ in .reject }` 抛 `.hostKeyMismatch`
    - `testLocalForwardListenerAcceptsInbound`：BSD socket loopback 复现 `AF_INET + SO_REUSEADDR + bind + listen(4) + accept` 契约（不依赖 sshd，验证 macOS 上 forward 骨架 socket 层可用性——尤其是保护 SIP / signed test bundle 场景下 bind 到 loopback 也能正常 accept）
  - [PLAN.md](PLAN.md) T2.5 → ✅

### Notes (T2.5)
- **Sprint S2 目前 5/10 完成**（T2.1 / T2.2 / T2.3 / T2.4 / T2.5）。下一步 **T2.6 `ConnectionSupervisor`**（Actor + 状态机骨架，见 [DESIGN §4.4](DESIGN.md)） —— 把 T2.4 的 CredentialService 与 T2.5 生产化后的 LibSSH2Engine 串起来，实现 disconnected → connecting → authenticated → running / retrying / failed 的状态转移 + 自动重连回避策略 + KV events 广播
- **明确不做的三件事**（防止 T2.5 无边界膨胀）：(1) SOCKS5/dynamic forward → T3.1；(2) remote forward → T3.1；(3) known_hosts 持久存储 + TOFU 交互 → T2.6 supervisor 层做（本次只提供 hook）。这三条如果强行塞进 T2.5，会让 CredentialService + T2.6 supervisor 的对接节奏被打乱
- **nonblocking connect 的 TODO 保留**：目前 `tcpConnect` 用 `SO_RCVTIMEO/SO_SNDTIMEO` 表达超时，但这两个 sockopt **对 `connect(2)` 的握手阶段无效**（只影响 recv/send）。要让 connect 严格 T 秒超时，需要 fd 置 `O_NONBLOCK` → connect 返 `EINPROGRESS` → `select/kqueue` 等 T 秒。目前依赖内核默认 TCP SYN 重传窗口（约 75s），生产环境已经能兜住大部分场景；等 T3 SOCKS 引入 kqueue-loop 时统一改造。TODO 已写入 [tcpConnect 注释](Sources/SSH/LibSSH2Engine.swift)
- **`libssh2_channel` 的锁策略**：libssh2 官方不保证同 session 多 channel 并发调用线程安全。本次生产化用 `NSLock` 对 `channel_write_ex / channel_read_ex / channel_eof` 三个入口串行化——这是**每条 channel 一把锁**（不是全局），并发 forward 之间彼此不阻塞。更完美的做法是所有 libssh2 调用都 hop 回 actor，但那样 pump loop 的每次读写要多一次 actor hop，吞吐受损；目前 NSLock 是"够用且最小改动"的选择，后续若发现 pump 吞吐瓶颈可以切换到 kqueue 单线程 poll 模型
- **测试的策略偏离**：`testLocalForwardListenerAcceptsInbound` **没有真开 SSH 会话**，只用 BSD socket 复现 accept-loop 契约。原因：actor private API（`makeListenerSocket / runAcceptLoop / pumpInbound`）无法从测试外部直接调用（`internal` 又需 `@testable import` 且 actor 内不能同步调用），且真开 SSH 会话必须 live sshd。所以退一步验证"macOS 上 SO_REUSEADDR + AF_INET loopback bind + accept 契约"这层——这是 forward 骨架的最外层依赖，如果这里挂了整个 forward 就是死的。真正的 SSH 端到端 pump 验证依赖 T1.5 已有的 `testLiveHandshakeAgainstDockerSSHD`（`MYTUNNEL_RUN_LIVE_SSHD=1` 门控），本次不重复

- **Sprint S2 T2.4 完成 (2026-07-30)**：`CredentialService` 落地 —— Domain 层的凭证聚合门面，`swift test --disable-sandbox` **76/76 passed, 2 skipped**（新增 13 条 `CredentialServiceTests` 全绿；`GetDiagnostics` 0 err）
  - [Sources/Domain/CredentialService.swift](Sources/Domain/CredentialService.swift)：`public actor CredentialService` —— 组合 [SwiftDataStore](Sources/Domain/Persistence/SwiftDataStore.swift)（读 Tunnel/HostAlias/AuthMethod）+ [KeychainStore](Sources/Platform/KeychainStore.swift)（读写密码/passphrase），产出 SSH 引擎直接可用的 [SSHCredential](Sources/SSH/SSHEngine.swift)。**actor 而不是 struct** 的理由：同一 Tunnel 可能被多个 supervisor 并行触发重连，actor 保证同一时刻只有一个 fetchCredential 在弹窗，避免"输入密码"叠成 3 层
  - **主入口** `fetchCredential(tunnelID:) async throws -> SSHCredential`：
    - `.password` → 先读 Keychain，miss 走 prompt provider 输入 + 顺手写回 Keychain（下次直接命中）
    - `.publicKey(passphraseInKeychain: false)` → `.privateKey(user, path, passphrase: nil)`
    - `.publicKey(passphraseInKeychain: true)` → 读 Keychain 拿 passphrase（同样 miss-then-prompt）
    - `.agent` / `.keyboardInteractive` → 显式抛 `.configurationInvalid`（[SSHCredential](Sources/SSH/SSHEngine.swift) 目前只建模 password/privateKey 两种，Sprint S3 补齐 agent 后再放行；这条路径给出**清晰错误**比默默 fallback 好）
  - **write API**：`storePassword(user:host:port:)` / `storePassphrase(host:ref:)`（upsert 语义与 `KeychainStore.set` 一致）+ `forgetSecret(account:)` 幂等（吞 `notFound`，便于 UI 直接接"忘记密码"按钮）
  - **分层关键 —— `CredentialPromptProviding` 协议**：Service 完全不依赖 UI 库，通过 `Sendable` 协议注入密码请求器。契约：用户取消 → 抛 `.userCancelled`（不是空字符串）；provider 可为 `nil`（headless / 首次批量导入场景），此时缺凭证抛 `.configurationInvalid` 而非挂起等 UI
  - **account key 规则集中到 [CredentialAccountKey](Sources/Domain/CredentialService.swift)**（对应 [DESIGN §5.2](DESIGN.md)）：`ssh:<user>@<host>:<port>` / `passphrase:<host>@<ref>`。为什么归到一处：读、写、删三处必须走同一份键；若未来要加 tunnelID 维度只改这一处
  - **错误归一化**：[CredentialServiceError](Sources/Domain/CredentialService.swift) 四态 —— `.hostMissing(tunnelID:) / .configurationInvalid(reason:) / .userCancelled / .underlying(Error)`；Keychain 与 SwiftData 的底层错误用 `.underlying` 携带原始 error 透传，避免调用方拆多层
  - **策略细节**：ensureSecret 里 prompt 成功但**写回 Keychain 失败**只 warn 不抛，保证"用户已经输入了密码"这条主路径不被基础设施抖动打断
  - [Tests/MyTunnelTests/CredentialServiceTests.swift](Tests/MyTunnelTests/CredentialServiceTests.swift)：13 条测试完整覆盖矩阵 —— password Keychain 命中 / password miss→prompt→回写→**第二次直接命中不再触发 prompt**（通过 StubPromptProvider.callCount 断言）/ password miss 无 provider→configurationInvalid / publicKey 无 passphrase / publicKey+passphrase Keychain 命中 / publicKey 缺 identityFile→configurationInvalid / publicKey+passphrase 缺 keychainRef→configurationInvalid / .agent 拒绝 / .keyboardInteractive 拒绝 / tunnel 无 host→hostMissing / storePassword→fetch→forgetSecret（幂等验证：连删两次不抛）端到端 / prompt 抛 .userCancelled 透传 / account key 形状锁定。测试用 `Tests/MyTunnelTests/CredentialServiceTests.swift` 内定义的 `StubPromptProvider`（`@unchecked Sendable` + `NSLock` 记录 callCount）+ UUID 前缀 Keychain service 隔离
  - [PLAN.md](PLAN.md) T2.4 → ✅

### Notes (T2.4)
- **Sprint S2 目前 4/10 完成**（T2.1 / T2.2 / T2.3 / T2.4）。下一步 T2.5 `SSHEngine 协议 & LibSSH2Engine 生产化` —— 把 T1.2/T1.3 的 Spike 实现升级到能被 CredentialService 供给凭证、能被 ConnectionSupervisor（T2.6）驱动的生产形态
- **关于 `.agent` / `.keyboardInteractive` 的目前拒绝**：这是**故意的**。目前 [SSHCredential](Sources/SSH/SSHEngine.swift) 只有 `.password / .privateKey` 两个 case；如果 CredentialService 遇到 `.agent` 默默 fallback 到某种 password 语义，就会在真正跑连接时用错凭证方式，产生"迷惑性认证失败"。抛清晰的 `.configurationInvalid` 让 UI 层能显式阻止用户选择尚不支持的认证方式。Sprint S3 引擎补 agent case 后同步开放
- **测试的 Sendable 折中**：`StubPromptProvider` 用 `@unchecked Sendable` + `NSLock` 而不是 actor，是为了在 XCTest 同步断言里能直接读 `callCount`（actor property 访问必须 `await`，会让断言写起来啰嗦）。对**测试代码**这个复杂度可以接受，生产代码里不会这样做

- **Sprint S2 T2.3 完成 (2026-07-30)**：Keychain 门面 + `jumpChain` 顺序遗留一并解除，`swift test --disable-sandbox` **63/63 passed, 2 skipped**（新增 11 条 `KeychainStoreTests` + 5 条 jumpChain 顺序稳定性测试全绿；`GetDiagnostics` 0 err）
  - [Sources/Platform/KeychainStore.swift](Sources/Platform/KeychainStore.swift)：`public struct KeychainStore`（同步 API —— Security framework 的 `SecItem*` 内部已线程安全，套 actor 只会把同步调用强行 `async` 化没有收益）；`set/get/delete/exists` 四段 CRUD + `setString/getString` UTF-8 便捷方法；`set` 语义为 **upsert**（先 `SecItemUpdate` 失败再 `SecItemAdd`），杜绝 `errSecDuplicateItem` 从调用方冒出来
  - [KeychainError](Sources/Platform/KeychainStore.swift)：`.notFound / .duplicateItem / .unhandled(status:, message:)` 三态归一化 OSStatus；`LocalizedError.errorDescription` 中文化便于 UI 直接展示；`unhandled` 保留原始 status/message 便于日志排查
  - `service` 默认取 [DESIGN §5.2](DESIGN.md) 约定的 `com.mytunnel.app`；构造时可覆盖（测试用 `com.mytunnel.tests.<uuid>` 前缀实现用例间隔离）
  - **file-based Keychain 而不是 Data Protection Keychain**（历史包袱、必须记档）：Data Protection Keychain 是 Apple 现代推荐值，但要求可执行文件带 `keychain-access-groups` entitlement（默认从 team-id 自动衍生）；`swift test` 产出的 xctest bundle 是**未签名**的可执行，无法带 entitlement，会**必然**返回 `-34018 errSecMissingEntitlement`。为让 `swift test` 直接跑通（CI / dev 都不需要签名），本 MVP 阶段选 file-based（不设 `kSecUseDataProtectionKeychain`，落到 login.keychain）；决策与 TODO 完整写在 [KeychainStore 类头注释](Sources/Platform/KeychainStore.swift)，T7.1 Developer ID 签名 + Hardened Runtime 落地后重评是否切换
  - [Tests/MyTunnelTests/KeychainStoreTests.swift](Tests/MyTunnelTests/KeychainStoreTests.swift)：11 条测试覆盖 set/get 往返 / upsert（同 account 二次 set 是覆盖不是重复）/ delete 后 get 抛 `.notFound` / delete 不存在的 account 抛 `.notFound` / `exists` 语义 / 不同 account 独立 / **不同 service 完全隔离**（同名 account 互不可见）/ 二进制安全（含 `0x00` byte）/ 4 KiB 大 payload / UTF-8 字符串便捷 API；`setUp` 用 UUID 前缀 service，`tearDown` 用 `SecItemDelete` 全 service 匹配清扫，保证测试环境干净、不污染生产 login.keychain
  - **同时解除 T2.1 遗留 `jumpChain` 顺序问题**（方案 B —— UUID 序列，不新增实体、零迁移成本）：
    - [Sources/Domain/Models/Tunnel.swift](Sources/Domain/Models/Tunnel.swift)：新增 `jumpChainOrderData: Data` 字段（存有序 UUID JSON 列表，默认 `[]`）；`orderedJumpChain` 计算属性 O(n) map 排序读侧，**语义健壮**：丢弃悬空 UUID（order 里有但集合里没有 → 已被 `.nullify` 的删除规则清理）、追加孤立成员（集合里有但 order 里没 → 遗留数据或直接改关系）；`setJumpChain(_:)` 作为**唯一**合法写入口，去重（保留首次出现顺序）+ 同步 `jumpChain` 关系 + `jumpChainOrderData` + 刷 `updatedAt`
    - [JumpChainOrderCodec](Sources/Domain/Models/Tunnel.swift)：与 [ForwardBindingCodec](Sources/Domain/Models/TunnelValueTypes.swift) 同款降级策略 —— 编码失败降级为 `[]`、解码失败降级为空数组、不 crash
    - [SwiftDataStore.setJumpChain(tunnelID:hosts:)](Sources/Domain/Persistence/SwiftDataStore.swift)：actor 边界内的事务性 API，一次调用原子性更新关系 + 顺序 + 时间戳，避免调用方自己维护两份状态导致漂移
    - [Tests/MyTunnelTests/TunnelModelTests.swift](Tests/MyTunnelTests/TunnelModelTests.swift) 新增 4 条：顺序保留 A/B/C（避开 SwiftData 集合默认非有序陷阱）/ 悬空 UUID 被丢弃（模拟 host 已被删除的场景）/ 无 order 数据兼容遗留 tunnel（订单为空 fallback 到集合原序）/ 重复 host 去重保留首次；[Tests/MyTunnelTests/SwiftDataStoreTests.swift](Tests/MyTunnelTests/SwiftDataStoreTests.swift) 新增 1 条 `testSetJumpChainPersistsOrderThroughStore` 验证事务性 API 端到端
  - [PLAN.md](PLAN.md)：T2.3 → ✅，T2.1 遗留栏"jumpChain 顺序不稳定"移除

### Notes (T2.3)
- **Sprint S2 目前 3/7 完成**（T2.1 / T2.2 / T2.3）。下一步 T2.4 `CredentialService`（组合 KeychainStore + 密码弹窗；密码写入前需过 `SecAccessControl` 的 T6.1 门槛，本迭代仅打底面）
- **`kSecUseDataProtectionKeychain` 决策**：这是**目前唯一**的技术负债，与测试可达性直接冲突。当 T7.1 落地 Developer ID + Hardened Runtime + `entitlements` 精修后，将测试 target 也接入签名脚本，届时可以切回 Data Protection Keychain 获得 access group 隔离；切换点在 [KeychainStore.baseQuery](Sources/Platform/KeychainStore.swift)（加回 `kSecUseDataProtectionKeychain: true`），业务代码零改动。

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
