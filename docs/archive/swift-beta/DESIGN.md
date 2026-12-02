# MyTunnel design

> This document records the Swift Beta design. For the current architecture, see the [repository guide](../../../AGENTS.md).

> A native macOS SSH port forwarding manager modeled on [Core Tunnel](https://codinn.com/tunnel/).
> Developers and operators can manage local, remote, and dynamic (SOCKS) forwarding and jump hosts through a graphical interface, with one-click connections to remote servers.

---

## 1. Overview

### 1.1 Background and motivation
Developers regularly need SSH tunnels to reach remote databases, internal web services, and Kubernetes API servers. Managing these connections on the command line (`ssh -L`, `ssh -R`, `ssh -D`, `ssh -J`) has several drawbacks:

- Long commands and flags are hard to remember.
- Parallel tunnels scatter across terminal windows and are tedious to restart.
- Dropped connections need manual diagnosis and reconnection.
- Sharing tunnel configurations with teammates is difficult.
- Integration with Notification Center, the menu bar, and Touch ID takes extra work.

**MyTunnel** brings these capabilities into a native macOS app:

- Configure SSH tunnels graphically.
- Connect or disconnect with one click and reconnect automatically after a drop.
- Start and stop tunnels from a persistent menu bar item.
- Reuse the system keychain, ssh-agent, and `~/.ssh/config`.
- Import and export configurations for team use.

### 1.2 Intended users
| Users | Typical scenario |
| --- | --- |
| Backend and operations engineers | Frequent access to internal databases, Redis, and Kubernetes |
| Frontend and full-stack engineers | Access to canary backend deployments and staging environments |
| Security engineers and penetration testers | Reach internal services through SOCKS5 dynamic forwarding |
| DevOps engineers and SREs | Access production systems in batches through jump hosts |

### 1.3 Out of scope
- Full SSH terminal emulation or a replacement for Terminal
- SFTP file-transfer UI in the first release
- Cross-platform builds in the first release (macOS 14+ only)
- VPN-layer routing or control of TUN devices

---

## 2. Requirements

### 2.1 Functional requirements

#### F1 Tunnel types
- **F1.1 Local Forward (`-L`)**: local port → remote host and port
- **F1.2 Remote Forward (`-R`)**: remote port → local host and port
- **F1.3 Dynamic Forward (`-D`, SOCKS5)**: local SOCKS5 proxy
- **F1.4 Jump Host / ProxyJump (`-J`)**: multi-hop jump chains

#### F2 Connection management
- F2.1 Connect or disconnect an individual tunnel with one click.
- F2.2 Start or stop tunnels in batches by tag or group.
- F2.3 Reconnect automatically with exponential backoff and a configurable retry limit.
- F2.4 Keep connections alive with `ServerAliveInterval` and `ServerAliveCountMax`.
- F2.5 Show live status (Idle, Connecting, Connected, Reconnecting, Failed).

#### F3 Authentication
- F3.1 Password authentication with keychain storage and optional Touch ID unlock.
- F3.2 Public-key authentication using `~/.ssh/id_*`, including passphrase-protected keys.
- F3.3 ssh-agent forwarding using `SSH_AUTH_SOCK`.
- F3.4 Keyboard-Interactive (2FA / OTP)
- F3.5 Verify host keys, prompt on first use, and save accepted keys to `~/.ssh/known_hosts`.

#### F4 Configuration management
- F4.1 Create, inspect, edit, and delete tunnel profiles in the UI.
- F4.2 Import and export JSON profiles.
- F4.3 Import host aliases from `~/.ssh/config`.
- F4.4 Organize tunnels by tag or group.
- F4.5 Search all tunnels.

#### F5 System integration
- F5.1 Persistent menu bar item with active tunnel count and status indicator.
- F5.2 Main application window accessible from the Dock.
- F5.3 Native notifications on connection, failure, and reconnection.
- F5.4 URL Scheme: `mytunnel://connect?id=xxx`
- F5.5 Optional companion CLI `mytunnelctl` in phase two.
- F5.6 Launch at login using a LaunchAgent.
- F5.7 Follow the system light or dark appearance.

#### F6 Logging and observability
- F6.1 Separate logs per tunnel, with a ring buffer and on-disk storage.
- F6.2 Global log window with level and tunnel filters.
- F6.3 Copy redacted diagnostics for issue reports.

### 2.2 Nonfunctional requirements

| Area | Target |
| --- | --- |
| Performance | At least 50 concurrent tunnels per instance, idle CPU <1%, memory <100 MB |
| Startup | Menu bar visible within 800 ms of a cold start |
| Stability | MTBF >30 days and >99% successful reconnections after network recovery |
| Security | Protect keys and passwords using Keychain, avoid plaintext on disk, and enable sandboxing |
| Compatibility | macOS 14 Sonoma or later, universal binary for Intel and Apple Silicon |
| Accessibility | VoiceOver and dynamic type sizes |
| Localization | Simplified Chinese and English in the first release |

---

## 3. Technology choices

### 3.1 Language and frameworks
| Layer | Choice | Rationale |
| --- | --- | --- |
| Language | Swift 5.9+ | Native performance and user experience |
| UI | SwiftUI with an AppKit bridge | SwiftUI views with AppKit for the menu bar and NSStatusItem |
| Concurrency | Swift Concurrency (`async / await`, actors) | One isolated actor per tunnel |
| Persistence | SwiftData (macOS 14+) with Core Data fallback | Main entities: Tunnel, Host, Tag |
| Sensitive data | Keychain Services API | Encrypted storage for passwords and passphrases |
| Logging | `os.Logger` (Unified Logging) and a custom ring buffer | |
| Packaging | Xcode and `notarytool` | Notarization and hardened runtime |

### 3.2 SSH implementation

The design uses an embedded library by default and can fall back to a system `ssh` subprocess.

#### Engine A: embedded SSH library (default)
- Candidates include [libssh2](https://libssh2.org/) with a Swift wrapper, [SwiftSH](https://github.com/Frugghi/SwiftSH), and [NMSSH](https://github.com/NMSSH/NMSSH) (both libssh2-based).
- Provides fine control over connection lifecycle, state callbacks, and multiplexed channels.
- Reads host aliases, IdentityFile, ProxyJump, Port, and User from `~/.ssh/config` to reuse authentication settings.
- Communicates with the system ssh-agent through `SSH_AUTH_SOCK` to avoid repeated passphrase prompts.

#### Engine B: system `ssh` subprocess (fallback and advanced use)
- Handles options the library lacks, including GSSAPI, complex `Match Host` rules, and custom `ProxyCommand` settings.
- Launches `/usr/bin/ssh` using `Process` with arguments generated from the user's settings.
- Reuses the master connection with `-o ControlMaster=auto -o ControlPath=…`.
- Reads stderr to determine status from messages such as `Local forwarding listening…` and `Permission denied`.

#### Engine selection
```
User creates a tunnel
     │
     ▼
"Use system ssh" selected? ──yes──▶ Engine B
     │no
     ▼
Any options unsupported by engine A? ──yes──▶ Switch to engine B and notify the user
     │no
     ▼
Engine A
```

### 3.3 Key third-party dependencies
| Dependency | Purpose | License |
| --- | --- | --- |
| libssh2 (statically linked) | SSH2 protocol | BSD-3 |
| CryptoKit (system) | Digests and key derivation | Apple |
| SwiftLog | Logging abstraction | Apache-2.0 |
| Sparkle 2 | App updates | MIT |
| swift-argument-parser | Companion CLI in phase two | Apache-2.0 |

---

## 4. System architecture

### 4.1 Layers

```
┌─────────────────────────────────────────────────────────────┐
│                       Presentation                          │
│   SwiftUI Views │ MenuBarExtra │ Notification │ URL Handler │
└─────────────────────────────────────────────────────────────┘
                              │
┌─────────────────────────────────────────────────────────────┐
│                      Application (ViewModels)               │
│   TunnelListVM │ TunnelDetailVM │ AppSettingsVM │ LogVM     │
└─────────────────────────────────────────────────────────────┘
                              │
┌─────────────────────────────────────────────────────────────┐
│                       Domain (Core Services)                │
│  TunnelManager │ ConnectionSupervisor │ CredentialService   │
│  SSHConfigParser │ KnownHostsService  │ ReconnectPolicy     │
└─────────────────────────────────────────────────────────────┘
                              │
┌─────────────────────────────────────────────────────────────┐
│                    Infrastructure                           │
│  SSHEngineA (libssh2) │ SSHEngineB (Process /usr/bin/ssh)   │
│  KeychainStore │ SwiftDataStore │ FileLogger │ NetworkMonitor│
└─────────────────────────────────────────────────────────────┘
```

### 4.2 Proposed Swift package layout

```
MyTunnel/
├── App/                        # AppDelegate, SceneDelegate, Entry
├── UI/
│   ├── MainWindow/             # Main SwiftUI views
│   ├── MenuBar/                # NSStatusItem and popover
│   ├── TunnelEditor/           # Create and edit tunnels
│   ├── Settings/               # Preferences
│   └── Components/             # Shared controls
├── Domain/
│   ├── Models/                 # Tunnel, HostAlias, Tag, AuthMethod
│   ├── TunnelManager.swift     # Coordinates tunnel lifecycles
│   ├── ConnectionSupervisor.swift  # One actor per tunnel
│   ├── ReconnectPolicy.swift   # Exponential backoff
│   └── CredentialService.swift # Keychain access
├── SSH/
│   ├── SSHEngine.swift         # Protocol
│   ├── LibSSH2Engine.swift     # Engine A
│   ├── SystemSSHEngine.swift   # Engine B
│   ├── SSHConfigParser.swift   # Parses ~/.ssh/config
│   └── KnownHostsService.swift
├── Persistence/
│   ├── SwiftDataStore.swift
│   ├── Migrations/
│   └── ImportExport.swift
├── Platform/
│   ├── KeychainStore.swift
│   ├── NetworkMonitor.swift    # NWPathMonitor
│   ├── NotificationService.swift
│   ├── LoginItemService.swift  # SMAppService
│   └── URLSchemeHandler.swift
└── Tests/
    ├── UnitTests/
    └── IntegrationTests/
```

### 4.3 Component responsibilities

- **TunnelManager** is a singleton. It owns the `ConnectionSupervisor` instances, manages CRUD and batch start/stop, and aggregates events.
- **ConnectionSupervisor** is a per-tunnel actor that interacts with `SSHEngine`, advances the state machine, and invokes `ReconnectPolicy`.
- **SSHEngine** defines `connect / disconnect / addForward / events` for both engine implementations.
- **CredentialService** reads and writes passwords and passphrases in Keychain and presents Touch ID or password prompts as needed.
- **NetworkMonitor** observes reachability and tells `ConnectionSupervisor` when to pause or resume.

### 4.4 Per-tunnel state machine

```
        ┌──────────┐
        │  Idle    │◀────────────────────────────┐
        └────┬─────┘                             │
   user tap  │                                   │
        ▼                                        │
   ┌───────────────┐  auth ok / listen ok  ┌─────┴──────┐
   │ Connecting    │──────────────────────▶│ Connected  │
   └───────┬───────┘                       └─────┬──────┘
   error   │                                     │ error / net down
        ▼                                        ▼
   ┌───────────────┐   backoff timer      ┌────────────┐
   │ Failed        │◀─────────────────────│ Reconnecting│
   └───────┬───────┘                      └────────────┘
    user tap "Retry"
        └────────────────────────────────────▶ Connecting
```

---

## 5. Data model

### 5.1 SwiftData entities

```swift
@Model
final class Tunnel {
    @Attribute(.unique) var id: UUID
    var name: String
    var kind: TunnelKind            // .local / .remote / .dynamic
    var host: HostAlias             // Associated SSH destination
    var bindings: [ForwardBinding]  // A tunnel can have several forwarding rules
    var jumpChain: [HostAlias]      // ProxyJump chain, possibly empty
    var tags: [Tag]
    var autoStart: Bool             // Connect when the app launches
    var autoReconnect: Bool
    var maxRetries: Int             // Zero means unlimited
    var createdAt: Date
    var updatedAt: Date
}

@Model
final class HostAlias {
    @Attribute(.unique) var id: UUID
    var alias: String?              // Set for entries imported from ~/.ssh/config
    var hostname: String
    var port: Int                   // default 22
    var user: String
    var auth: AuthMethod            // enum
    var keychainRef: String?        // Keychain item name
    var identityFile: URL?          // ~/.ssh/id_ed25519
    var strictHostKeyChecking: HostKeyPolicy
}

struct ForwardBinding: Codable {
    var listenHost: String          // 127.0.0.1 / 0.0.0.0
    var listenPort: Int             // Zero requests a dynamically allocated port
    var targetHost: String          // Used by local and remote forwards only
    var targetPort: Int
}

enum TunnelKind: String, Codable {
    case local, remote, dynamic
}

enum AuthMethod: Codable {
    case password
    case publicKey(passphraseInKeychain: Bool)
    case agent                       // Use ssh-agent
    case keyboardInteractive
}

enum HostKeyPolicy: String, Codable {
    case ask, strict, acceptNew
}

@Model
final class Tag {
    @Attribute(.unique) var id: UUID
    var name: String
    var color: String                // hex
}
```

### 5.2 Storage locations
- Main database: `~/Library/Application Support/MyTunnel/store.sqlite`
- Logs: `~/Library/Logs/MyTunnel/*.log`
- Keychain service: `com.mytunnel.app`

### 5.3 Import and export format
Human-readable JSON suitable for version control:

```json
{
  "version": 1,
  "exportedAt": "2026-07-29T10:00:00Z",
  "tunnels": [
    {
      "name": "Prod MySQL",
      "kind": "local",
      "host": { "hostname": "bastion.prod.example.com", "port": 22, "user": "deploy" },
      "jumpChain": [],
      "bindings": [
        { "listenHost": "127.0.0.1", "listenPort": 3307,
          "targetHost": "mysql.internal", "targetPort": 3306 }
      ],
      "tags": ["prod", "database"],
      "autoReconnect": true
    }
  ]
}
```

> Exports omit passwords and passphrases. Enter them locally after importing.

---

## 6. UI design

### 6.1 Information architecture
```
Main window
 ├─ Sidebar: tag groups / all / connected / favorites
 ├─ Tunnel table: name, type, status, listen port, destination
 └─ Selected tunnel: right-hand details pane with connection diagram and live log

Menu bar extra
 ├─ Header: active count and start/stop all
 ├─ Groups: collapsible by tag
 ├─ Row: status indicator, name, and toggle
 └─ Footer: settings, open main window, quit

Create or edit tunnel (sheet)
 Step 1: Name, tags, and type
 Step 2: SSH destination (host, port, user, authentication)
 Step 3: Forwarding rules (local, remote, or dynamic form)
 Step 4: Advanced options (ProxyJump, keepalive, timeout)

Preferences
 ├─ General: launch at login, theme, notifications
 ├─ Network: default keepalive and reconnection policy
 ├─ Security: Touch ID and host-key policy
 └─ Advanced: SSH executable path and log level
```

### 6.2 UI sketch

```
┌───────────────────────────────────────────────────────────────┐
│ MyTunnel                                                       │
├──────────────┬────────────────────────────────────────────────┤
│ ▸ All (12)   │  ● Prod MySQL      Local   127.0.0.1:3307      │
│ ▸ Dev  (4)   │  ● Staging Redis   Local   127.0.0.1:6380      │
│ ▸ Prod (5)   │  ○ Office SOCKS    Dyn.    127.0.0.1:1080      │
│ ▸ SOCKS(2)   │  ● K8s API         Local   127.0.0.1:6443      │
│              │                                                 │
│  + New       │  ─── Detail ───────────────────────────────    │
│              │  bastion.prod → jump.prod → mysql.internal     │
│              │  Status: Connected · Uptime 02:14:33            │
│              │  Traffic: ▲ 3.4 MB  ▼ 12.1 MB                   │
│              │  [Log]                                          │
│              │  10:00 debug1: Local forwarding listening…      │
└──────────────┴────────────────────────────────────────────────┘
```

### 6.3 Interaction conventions
- Double-click a row to open its details.
- ⌘R → Reconnect
- ⌘⇧C copies the equivalent SSH command.
- Right-click for Connect, Disconnect, Edit, Duplicate, or Delete.
- Drop a `.mytunnel.json` file to import it.

### 6.4 Visual guidelines
- Follow the macOS Human Interface Guidelines.
- Use SF Symbols (`network`, `arrow.left.arrow.right`, `dot.radiowaves.left.and.right`).
- Use system green for Connected, system yellow for Connecting, system red for Failed, and the secondary color for Idle.
- Support vibrancy with `.regularMaterial`.
- Follow the system appearance.

---

## 7. Key workflows

### 7.1 Establish a local forward
```
User → Click "Connect"
  → TunnelManager.start(id)
    → ConnectionSupervisor.start()
      → CredentialService.fetch(host)     // Keychain / Touch ID
      → SSHEngine.connect(host)           // TCP + Handshake + Auth
      → SSHEngine.requestLocalForward(binding)
        → Start a local TCP listener
      → Set state to Connected and broadcast the event
  ← Update the UI indicator and increment the menu bar count
```

### 7.2 Reconnect after a disconnect
```
SSHEngine → onChannelClosed / onSocketError
  → ConnectionSupervisor.state = .reconnecting
  → ReconnectPolicy.nextDelay()   // 1s, 2s, 4s, 8s… max 60s
  → Wait for NetworkMonitor to report reachability
  → Repeat the connection flow from 7.1
  → On retry exhaustion, set state = .failed and send a notification
```

### 7.3 ProxyJump chains
Example configuration: `local → jumpA → jumpB → target`
- Engine A opens a direct-tcpip channel at each hop and the actual forwarding channel at the last hop.
- Engine B passes the chain to `ssh -J jumpA,jumpB target`.

---

## 8. Security design

| Area | Design |
| --- | --- |
| Password and passphrase storage | Keychain (`kSecClassGenericPassword`) with optional Touch ID (`SecAccessControl`) |
| Private key files | Store a path reference and leave the contents in the original file. |
| Host-key verification | Show the SHA-256 fingerprint on first connection and save it to `~/.ssh/known_hosts` after confirmation. Warn prominently if it changes. |
| Sensitive data in memory | Wrap in `SecureBytes` and zero immediately after use. |
| Sandbox | Enable App Sandbox and declare `com.apple.security.network.client`. Obtain access to `~/.ssh` with a security-scoped bookmark. |
| Notifications | Show only the tunnel name. Omit hosts and ports from Notification Center. |
| Logs | Mask usernames and hosts by default. Redact again when copying diagnostics. |
| Updates | Use Sparkle EdDSA signatures and Apple notarization. |

---

## 9. Error handling and observability

### 9.1 Error categories
| Category | Example | UI response |
| --- | --- | --- |
| Configuration | Conflicting port or missing field | Inline editor error |
| Auth | Incorrect password or rejected public key | Brief message and prompt for new credentials |
| Network | DNS failure, timeout, or reset | Switch to Reconnecting and show details in the log |
| Protocol | Changed host key or algorithm mismatch | Modal dialog requiring confirmation |
| Local | Listen port in use | Inline error highlighting the field |

### 9.2 Logging
- Three levels: `.info`, `.debug`, and `.error`.
- Per-tunnel ring buffer, 5 MB by default, with daily archiving.
- Global log window with filters and redacted export.

### 9.3 Metrics (local statistics, optionally shown in About)
- Tunnel count, active time, reconnection count, and bytes sent and received.
- Keep all data on the device. No cloud telemetry.

---

## 10. Test strategy

| Level | Tools | Coverage |
| --- | --- | --- |
| Unit | XCTest | SSHConfigParser, ReconnectPolicy, model conversions |
| Integration | XCTest and a Docker OpenSSH image | Both engines against a real sshd |
| UI | XCUITest | Create, connect, disconnect, and import |
| End-to-end | Manual scripts | Jump chains, SOCKS, and recovery after network loss |
| Static checks | SwiftLint and SwiftFormat | Style and common mistakes |
| Performance | Instruments | Actor scheduling, memory leaks, CPU sampling |

---

## 11. Packaging and distribution

- Build on Xcode Cloud or GitHub Actions (`macos-14` runner).
- Universal Binary, Apple Silicon + Intel
- Sign with Developer ID Application and submit to Apple for notarization (`notarytool submit`).
- Distribution channels:
  1. `.dmg` for drag-and-drop installation, downloaded from the website.
  2. Homebrew Cask (`brew install --cask mytunnel`)
  3. Mac App Store in phase two, subject to sandbox feasibility.
- Deliver updates through Sparkle 2 with an EdDSA-signed appcast.

---

## 12. Milestones

| Version | Estimate | Goal |
| --- | --- | --- |
| **M0 · Technical validation** | 1 week | Demonstrate local forwarding with libssh2 and dynamic forwarding with Process. |
| **M1 · MVP** | 3 weeks | Main window, local/remote/dynamic forwarding, password and public-key authentication, and manual connect/disconnect. |
| **M2 · Beta** | 3 weeks | Menu bar, reconnection, ProxyJump, ~/.ssh/config import, notifications, and logs. |
| **M3 · v1.0** | 2 weeks | Touch ID, import/export, localization, Sparkle updates, notarization, and DMG. |
| **M4 · v1.1** | 2 weeks | Companion CLI, URL scheme, and richer diagnostics. |
| **M5 · v2** | Later | SFTP panel, shared team configuration (optional iCloud Drive), and Shortcuts integration. |

---

## 13. Risks and mitigations

| Risk | Impact | Mitigation |
| --- | --- | --- |
| libssh2 lags newer OpenSSH algorithms such as ssh-ed25519-sk | Some keys fail with engine A | Fall back to engine B and update the dependency. |
| App Sandbox restricts `~/.ssh` access | Default configuration cannot be read | Document the limitation and prompt for a security-scoped bookmark. |
| Stale actor state during a network outage | Inconsistent UI | Use NetworkMonitor, explicit state transitions, and tests. |
| A changed host key may indicate interception | Serious security incident | Default to `ask`, compare old and new fingerprints, and require human confirmation. |
| Unsupported `ProxyCommand` | Connection fails | Detect the option in the UI, switch to engine B, and notify the user. |
| Apple changes notarization or sandbox policy | Release blocked | Review annual WWDC changes and exercise notarization in CI. |

---

## 14. References

- [OpenSSH Manual](https://man.openbsd.org/ssh)
- [libssh2 API](https://www.libssh2.org/docs.html)
- [Apple: Keychain Services](https://developer.apple.com/documentation/security/keychain_services)
- [Apple: SMAppService](https://developer.apple.com/documentation/servicemanagement/smappservice)
- [Apple HIG - macOS](https://developer.apple.com/design/human-interface-guidelines/macos)
- [Codinn Core Tunnel](https://codinn.com/tunnel/) (product and interaction reference)

---

## Appendix A · Directory conventions
- Repository root: `/Users/puqingrui/workspace/Projects/MyTunnel`
- Planned code locations under this directory: `MyTunnel.xcodeproj` and `Sources`.
- Design document: `DESIGN.md` (this file).
