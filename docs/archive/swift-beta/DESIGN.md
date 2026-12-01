# MyTunnel 设计文档

> 设计文档归档于 Swift Beta 阶段。现行应用架构见[工程入口](../../../AGENTS.md)。

> 一款面向 macOS 的原生 SSH 端口转发管理工具，对标 [Core Tunnel](https://codinn.com/tunnel/)。
> 目标：让开发者、运维人员在本机以图形化、"点一下即通"的方式，管理与远端服务器之间的 Local / Remote / Dynamic(SOCKS) / Jump Host 端口转发。

---

## 1. 项目概述

### 1.1 背景与动机
在日常研发中，开发者经常需要通过 SSH 隧道访问远端数据库、内网 Web 服务、K8s API Server 等资源。命令行方式（`ssh -L`、`ssh -R`、`ssh -D`、`ssh -J`）存在以下痛点：

- 命令冗长、参数难记
- 多条隧道并行时终端窗口散乱，重启繁琐
- 断线不会自动重连，需要手工排查
- 团队成员之间难以共享隧道配置
- 不易与 macOS 通知中心 / 菜单栏 / Touch ID 等系统能力集成

**MyTunnel** 将这些能力封装成一个原生 macOS App，提供：

- 可视化配置 SSH 隧道
- 一键连接 / 断开、断线自动重连
- 菜单栏常驻，快捷启停
- 与系统 Keychain、ssh-agent、`~/.ssh/config` 无缝集成
- 可导入 / 导出配置文件，便于团队共享

### 1.2 目标用户
| 用户画像 | 典型场景 |
| --- | --- |
| 后端 / 运维工程师 | 需要经常连接内网数据库、Redis、K8s |
| 前端 / 全栈工程师 | 需要访问后端灰度环境或调试预发 |
| 安全 / 渗透测试人员 | 使用 SOCKS5 动态转发进行内网穿透 |
| DevOps / SRE | 通过跳板机批量访问生产环境 |

### 1.3 非目标（Out of Scope）
- 不做完整的 SSH 终端仿真（不是 Terminal 替代品）
- 不做 SFTP 文件传输 UI（一期）
- 不做跨平台版本（一期只支持 macOS 14+）
- 不做 VPN 层 / TUN 设备的接管

---

## 2. 需求分析

### 2.1 功能需求（Functional）

#### F1 隧道类型
- **F1.1 Local Forward (`-L`)**：`本地端口 → 远端主机:端口`
- **F1.2 Remote Forward (`-R`)**：`远端端口 → 本地主机:端口`
- **F1.3 Dynamic Forward (`-D`, SOCKS5)**：本地 SOCKS5 代理
- **F1.4 Jump Host / ProxyJump (`-J`)**：支持多级跳板机链

#### F2 连接管理
- F2.1 一键连接 / 断开单条隧道
- F2.2 批量启停（按 Tag / 分组）
- F2.3 断线自动重连（指数退避，可配置最大重试）
- F2.4 心跳保活（`ServerAliveInterval` / `ServerAliveCountMax`）
- F2.5 连接状态实时展示（Idle / Connecting / Connected / Reconnecting / Failed）

#### F3 认证
- F3.1 密码认证（存 Keychain，可选 Touch ID 解锁）
- F3.2 公钥认证（读取 `~/.ssh/id_*`，支持 passphrase）
- F3.3 ssh-agent 转发（读取 `SSH_AUTH_SOCK`）
- F3.4 Keyboard-Interactive（2FA / OTP）
- F3.5 Host Key 校验（首次询问、写入 `~/.ssh/known_hosts`）

#### F4 配置管理
- F4.1 图形化增删改查隧道条目
- F4.2 导入 / 导出 JSON 配置
- F4.3 从 `~/.ssh/config` 导入 Host 别名
- F4.4 Tag / 分组
- F4.5 全局搜索

#### F5 系统集成
- F5.1 菜单栏（Menu Bar）常驻，展示活跃隧道数、状态灯
- F5.2 Dock 应用主窗口
- F5.3 macOS 原生通知（连接成功 / 失败 / 重连）
- F5.4 URL Scheme：`mytunnel://connect?id=xxx`
- F5.5 CLI 伴随命令 `mytunnelctl`（可选，二期）
- F5.6 登录时自动启动（LaunchAgent）
- F5.7 深浅色主题跟随系统

#### F6 日志与可观测
- F6.1 每条隧道独立日志（Ring Buffer + 落盘）
- F6.2 全局日志窗口，可过滤按级别 / 隧道
- F6.3 复制诊断信息（脱敏后）用于 issue 上报

### 2.2 非功能需求（Non-Functional）

| 维度 | 指标 |
| --- | --- |
| 性能 | 单实例支持 ≥ 50 条并行隧道，静默态 CPU < 1%，内存 < 100MB |
| 启动 | 冷启动到菜单栏可见 < 800ms |
| 稳定 | MTBF > 30 天；断线重连成功率 > 99%（网络恢复后） |
| 安全 | 私钥 / 密码走 Keychain；不落盘明文；沙盒化 |
| 兼容 | macOS 14 Sonoma+，Universal Binary（Intel + Apple Silicon） |
| 可访问性 | 支持 VoiceOver、动态字号 |
| 国际化 | 首版：简体中文 + English |

---

## 3. 技术选型

### 3.1 语言与框架
| 层次 | 选型 | 说明 |
| --- | --- | --- |
| 语言 | Swift 5.9+ | 原生、性能与体验最佳 |
| UI | SwiftUI + AppKit 桥接 | SwiftUI 主体，菜单栏 / NSStatusItem 用 AppKit |
| 并发 | Swift Concurrency (`async / await`, Actor) | 每条隧道一个 Actor，天然隔离 |
| 持久化 | SwiftData（macOS 14+）/ Core Data 回落 | 主表：Tunnel、Host、Tag |
| 敏感数据 | Keychain Services API | 密码、passphrase 加密存储 |
| 日志 | `os.Logger` (Unified Logging) + 自研 RingBuffer | |
| 打包 | Xcode + `notarytool` | 公证 & 加固 |

### 3.2 SSH 底层：混合方案

采用「**默认内置库，可选降级为系统 `ssh` 子进程**」的双引擎架构：

#### 引擎 A：内置 SSH 库（默认）
- 候选：[libssh2](https://libssh2.org/) via Swift wrapper，或 [SwiftSH](https://github.com/Frugghi/SwiftSH) / [NMSSH](https://github.com/NMSSH/NMSSH)（基于 libssh2）
- 优势：精细控制连接生命周期、状态回调、多路复用 channel
- 认证信息复用：主动读取 `~/.ssh/config`（Host 别名、IdentityFile、ProxyJump、Port、User）
- 通过 `SSH_AUTH_SOCK` 与系统 ssh-agent 通信，无需重复输入 passphrase

#### 引擎 B：系统 `ssh` 子进程（兜底 / 高级）
- 场景：用户使用了内置库不支持的特殊选项（如 GSSAPI、复杂 `Match Host` 规则、自定义 `ProxyCommand`）
- 通过 `Process` 启动 `/usr/bin/ssh`，参数按用户配置生成
- 用 `-o ControlMaster=auto -o ControlPath=…` 复用主连接
- 通过 stderr 解析状态（`Local forwarding listening…` / `Permission denied` 等）

#### 引擎路由策略
```
用户创建隧道
     │
     ▼
是否勾选"使用系统 ssh"？──是──▶ 引擎 B
     │否
     ▼
配置是否包含引擎 A 不支持的项？──是──▶ 自动切换到引擎 B（并提示）
     │否
     ▼
引擎 A
```

### 3.3 关键第三方依赖
| 依赖 | 用途 | License |
| --- | --- | --- |
| libssh2（静态链接） | SSH2 协议实现 | BSD-3 |
| CryptoKit（系统） | 摘要、密钥派生 | Apple |
| SwiftLog | 日志抽象 | Apache-2.0 |
| Sparkle 2 | App 自动更新 | MIT |
| swift-argument-parser | 伴随 CLI（二期） | Apache-2.0 |

---

## 4. 系统架构

### 4.1 分层架构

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

### 4.2 模块划分（Swift Package 目录建议）

```
MyTunnel/
├── App/                        # AppDelegate、SceneDelegate、Entry
├── UI/
│   ├── MainWindow/             # 主窗口 SwiftUI 视图
│   ├── MenuBar/                # NSStatusItem + 弹出面板
│   ├── TunnelEditor/           # 新建 / 编辑隧道
│   ├── Settings/               # 偏好设置
│   └── Components/             # 通用控件
├── Domain/
│   ├── Models/                 # Tunnel、HostAlias、Tag、AuthMethod
│   ├── TunnelManager.swift     # 生命周期总控
│   ├── ConnectionSupervisor.swift  # 每条隧道一个 Actor
│   ├── ReconnectPolicy.swift   # 指数退避
│   └── CredentialService.swift # Keychain 交互
├── SSH/
│   ├── SSHEngine.swift         # 协议
│   ├── LibSSH2Engine.swift     # 引擎 A
│   ├── SystemSSHEngine.swift   # 引擎 B
│   ├── SSHConfigParser.swift   # ~/.ssh/config 解析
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

### 4.3 关键组件职责

- **TunnelManager**：单例。持有所有 `ConnectionSupervisor`，负责 CRUD、批量启停、事件汇总。
- **ConnectionSupervisor**：Actor。每条隧道一个实例；负责与 `SSHEngine` 交互、状态机流转、触发 `ReconnectPolicy`。
- **SSHEngine**：协议，抽象出 `connect / disconnect / addForward / events` 四类操作，两套实现（A/B）。
- **CredentialService**：从 Keychain 读写密码 / passphrase；在需要时弹出 Touch ID / Password Prompt。
- **NetworkMonitor**：监听网络可达性变化，联动 `ConnectionSupervisor` 触发重连或暂停。

### 4.4 状态机（单条隧道）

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

## 5. 数据模型

### 5.1 实体设计（SwiftData）

```swift
@Model
final class Tunnel {
    @Attribute(.unique) var id: UUID
    var name: String
    var kind: TunnelKind            // .local / .remote / .dynamic
    var host: HostAlias             // 关联 SSH 目标
    var bindings: [ForwardBinding]  // 一个隧道可包含多条 forwarding rule
    var jumpChain: [HostAlias]      // ProxyJump 链，可空
    var tags: [Tag]
    var autoStart: Bool             // 应用启动时是否自动连接
    var autoReconnect: Bool
    var maxRetries: Int             // 0 表示无限
    var createdAt: Date
    var updatedAt: Date
}

@Model
final class HostAlias {
    @Attribute(.unique) var id: UUID
    var alias: String?              // 如果来自 ~/.ssh/config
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
    var listenPort: Int             // 0 表示随机
    var targetHost: String          // 仅 Local / Remote 有效
    var targetPort: Int
}

enum TunnelKind: String, Codable {
    case local, remote, dynamic
}

enum AuthMethod: Codable {
    case password
    case publicKey(passphraseInKeychain: Bool)
    case agent                       // 走 ssh-agent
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

### 5.2 存储位置
- 主数据库：`~/Library/Application Support/MyTunnel/store.sqlite`
- 日志：`~/Library/Logs/MyTunnel/*.log`
- Keychain Service 名：`com.mytunnel.app`

### 5.3 导入 / 导出格式
JSON（人类可读，Git 友好）：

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

> 敏感字段（密码 / passphrase）**不**参与导出；导入方需在本地重新填入。

---

## 6. UI 设计

### 6.1 信息架构
```
主窗口 (Main Window)
 ├─ 侧边栏：Tag 分组 / 全部 / 已连接 / 收藏
 ├─ 列表：Tunnel 表格（名称、类型、状态、监听端口、目标）
 └─ 详情：选中隧道 → 右侧详情面板（连接图 + 实时日志）

菜单栏 (Menu Bar Extra)
 ├─ 头部：活跃 X 条 / 全部启停
 ├─ 分组列表：按 Tag 折叠
 ├─ 每项：状态灯 + 名称 + toggle
 └─ 底部：设置 / 打开主窗口 / 退出

新建 / 编辑隧道 (Sheet)
 步骤 1：基础信息（名称、Tag、类型）
 步骤 2：SSH 目标（Host / Port / User / 认证）
 步骤 3：转发规则（Local/Remote/Dynamic 对应表单）
 步骤 4：高级（ProxyJump、KeepAlive、超时）

偏好设置
 ├─ 通用：登录启动、主题、通知
 ├─ 网络：默认 KeepAlive、重连策略
 ├─ 安全：Touch ID、Host Key 策略
 └─ 高级：ssh 二进制路径、日志级别
```

### 6.2 UI 草图（ASCII 示意）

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

### 6.3 交互约定
- 双击行 → 打开详情
- ⌘R → Reconnect
- ⌘⇧C → 复制 SSH 等价命令行
- 右键行 → 快捷菜单（连接 / 断开 / 编辑 / 复制 / 删除）
- 拖入 `.mytunnel.json` → 触发导入

### 6.4 视觉规范
- 遵循 macOS Human Interface Guidelines
- 采用 SF Symbols（`network`, `arrow.left.arrow.right`, `dot.radiowaves.left.and.right`）
- 状态色：Connected = System Green，Connecting = System Yellow，Failed = System Red，Idle = Secondary
- 支持 Vibrancy 材质（`.regularMaterial`）
- 深浅色跟随系统

---

## 7. 关键流程

### 7.1 建立一条 Local Forward
```
User → Click "Connect"
  → TunnelManager.start(id)
    → ConnectionSupervisor.start()
      → CredentialService.fetch(host)     // Keychain / Touch ID
      → SSHEngine.connect(host)           // TCP + Handshake + Auth
      → SSHEngine.requestLocalForward(binding)
        → 内部启动本地 TCP listener
      → 状态 = Connected → 广播事件
  ← UI 更新状态灯 / 菜单栏计数 +1
```

### 7.2 断线自动重连
```
SSHEngine → onChannelClosed / onSocketError
  → ConnectionSupervisor.state = .reconnecting
  → ReconnectPolicy.nextDelay()   // 1s, 2s, 4s, 8s… max 60s
  → 等待 NetworkMonitor 报告可达
  → 重新执行 7.1 中的 connect 流程
  → 最大重试次数用尽 → state = .failed，弹通知
```

### 7.3 ProxyJump 链
用户配置：`local → jumpA → jumpB → target`
- 引擎 A：libssh2 逐跳建立 direct-tcpip channel，最后一跳发起真正的 forwarding channel
- 引擎 B：直接透传给 `ssh -J jumpA,jumpB target`

---

## 8. 安全设计

| 项 | 方案 |
| --- | --- |
| 密码 / passphrase 存储 | Keychain（`kSecClassGenericPassword`），可选启用 Touch ID (`SecAccessControl`) |
| 私钥文件 | 只保存路径引用，不复制文件内容 |
| Host Key 校验 | 首次连接弹窗展示指纹（SHA256），用户确认后写入 `~/.ssh/known_hosts`；后续变更强提示 |
| 内存中的敏感数据 | 使用 `SecureBytes` 包装；使用完立即清零 |
| 沙盒 | App Sandbox 开启，声明 `com.apple.security.network.client`；对 `~/.ssh` 目录使用 Security-Scoped Bookmark 授权 |
| 通知渠道 | 不在通知中心正文里泄漏 host/port，只显示隧道名 |
| 日志 | 默认脱敏（用户名、host 打码），"复制诊断信息"时再次脱敏 |
| 更新 | Sparkle 使用 EdDSA 签名，Apple 公证 |

---

## 9. 错误处理与可观测

### 9.1 错误分类
| 类别 | 示例 | UI 呈现 |
| --- | --- | --- |
| Configuration | 端口冲突、字段缺失 | 编辑器内联报错 |
| Auth | 密码错误、公钥被拒 | Toast + 引导重新输入 |
| Network | DNS 失败、超时、Reset | 状态变 Reconnecting，日志详情 |
| Protocol | Host Key 变更、Algo 不匹配 | 阻塞式弹窗，用户确认 |
| Local | 监听端口被占用 | Inline 报错并高亮字段 |

### 9.2 日志
- 三级：`.info` / `.debug` / `.error`
- 每条隧道 RingBuffer（默认 5MB / 每日归档）
- 全局日志窗口：可过滤、可导出（自动脱敏）

### 9.3 指标（本地统计，可选发送到 About 页面）
- 隧道数量、活跃时长、重连次数、上下行字节数
- 不做云端遥测；一切数据留在本机

---

## 10. 测试策略

| 层级 | 工具 | 覆盖点 |
| --- | --- | --- |
| 单元测试 | XCTest | SSHConfigParser、ReconnectPolicy、Model 转换 |
| 集成测试 | XCTest + Docker OpenSSH 测试镜像 | 引擎 A/B 与真实 sshd 交互 |
| UI 测试 | XCUITest | 关键流：新建 / 连接 / 断开 / 导入 |
| 端到端 | 手动脚本 | 跳板链、SOCKS、断网恢复 |
| 静态检查 | SwiftLint、SwiftFormat | 代码风格与常见坑 |
| 性能 | Instruments | Actor 调度、内存泄漏、CPU 采样 |

---

## 11. 打包与分发

- Xcode Cloud 或 GitHub Actions（`macos-14` runner）构建
- Universal Binary，Apple Silicon + Intel
- 代码签名（Developer ID Application）+ Apple Notarization（`notarytool submit`）
- 分发形态：
  1. `.dmg`（拖拽安装，官网下载）
  2. Homebrew Cask（`brew install --cask mytunnel`）
  3. 二期：Mac App Store（Sandbox 限制内评估可行性）
- 更新：Sparkle 2 + EdDSA 签名 appcast

---

## 12. 里程碑（Milestones）

| 版本 | 时间预估 | 目标 |
| --- | --- | --- |
| **M0 · 技术验证** | 1 周 | 用 libssh2 起 Local Forward 打通，用 Process 起 Dynamic Forward 打通 |
| **M1 · MVP** | 3 周 | 主窗口 + Local/Remote/Dynamic + 密码 & 公钥认证 + 手动连接/断开 |
| **M2 · Beta** | 3 周 | 菜单栏、断线重连、ProxyJump、~/.ssh/config 导入、通知、日志 |
| **M3 · v1.0** | 2 周 | Touch ID、导入导出、国际化、Sparkle 更新、公证 & DMG |
| **M4 · v1.1** | 2 周 | 伴随 CLI、URL Scheme、更丰富的诊断视图 |
| **M5 · v2** | 后续 | SFTP 面板、团队配置同步（可选 iCloud Drive）、快捷指令 (Shortcuts) 集成 |

---

## 13. 风险与对策

| 风险 | 影响 | 对策 |
| --- | --- | --- |
| libssh2 对 OpenSSH 新算法（如 ssh-ed25519-sk）支持滞后 | 部分密钥无法用引擎 A | 自动切换引擎 B；升级依赖 |
| App Sandbox 访问 `~/.ssh` 受限 | 无法读取默认配置 | 引导用户授予 Security-Scoped Bookmark；文档说明 |
| 断网期间 Actor 状态残留 | UI 显示错乱 | NetworkMonitor + 状态机严格枚举，写测试覆盖 |
| Host Key 变化被 MITM 利用 | 严重安全事件 | 默认 `ask`，强制人工确认，展示新旧指纹对比 |
| 用户配置了不支持的 `ProxyCommand` | 无法连接 | UI 检测到该字段时自动切换到引擎 B 并提示 |
| Apple 公证 / 沙盒策略变化 | 发版被卡 | 关注每年 WWDC 变更，CI 常态化跑公证 |

---

## 14. 参考资料

- [OpenSSH Manual](https://man.openbsd.org/ssh)
- [libssh2 API](https://www.libssh2.org/docs.html)
- [Apple: Keychain Services](https://developer.apple.com/documentation/security/keychain_services)
- [Apple: SMAppService](https://developer.apple.com/documentation/servicemanagement/smappservice)
- [Apple HIG - macOS](https://developer.apple.com/design/human-interface-guidelines/macos)
- [Codinn Core Tunnel](https://codinn.com/tunnel/)（形态与体验参考）

---

## 附录 A · 目录约定
- 项目仓库根：`/Users/puqingrui/workspace/Projects/MyTunnel`
- 后续代码将放置于该目录下的 `MyTunnel.xcodeproj` / `Sources` 中
- 设计文档位置：`DESIGN.md`（当前文件）
