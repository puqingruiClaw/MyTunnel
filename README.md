# MyTunnel

> 一款面向 macOS 的原生 SSH 端口转发管理工具。当前处于 **Beta β（Sprint S5 已完成）**。

安装、创建隧道与故障排查请参阅 [MyTunnel 用户指南](docs/USER_GUIDE.md)。

## 项目状态

| 阶段 | 状态 |
| --- | --- |
| S0 · 环境与脚手架 | ✅ 完成 |
| S1 · M0 技术验证 | ✅ 完成（T1.1-T1.4 含运行时验证；见 [PLAN.md](PLAN.md) & [CHANGELOG.md](CHANGELOG.md)） |
| S2-S3 · MVP | ✅ 完成 |
| S4-S5 · Beta | ✅ 完成 |
| S6-S7 · v1.0 | ⏳ 未开始 |

详细计划见 [PLAN.md](./PLAN.md)，设计见 [DESIGN.md](./DESIGN.md)，架构决策见 [docs/adr/](./docs/adr/000-index.md)。

## 快速开始

### 环境要求
- macOS 14 Sonoma 及以上
- **Xcode 15+**（必需 — 提供 XCTest 与 App Bundling；Command Line Tools 只能编译库，不能跑测试和 App）
- Swift 5.9+

### 编译与运行

```bash
# 拉取依赖
swift package resolve

# 编译（Command Line Tools 也可）
swift build

# 运行 —— 需 Xcode 或经 xcodebuild 打成 .app
swift run MyTunnel
```

### 用 Xcode 打开
```bash
open Package.swift
```
Xcode 会把 SwiftPM 包识别为工程，选 `MyTunnel` scheme 后 `⌘R` 即可运行。

### 运行测试
```bash
swift test
```

### 测试用 sshd 靶机（S1 起）
后续 SSH Spike / 端到端测试需要一个隔离的 sshd 服务器。我们用 Docker 在本地起，**产物 App 与 Docker 无关**。

前置：安装并启动 [Docker Desktop](https://www.docker.com/products/docker-desktop/)。

```bash
make sshd-up      # 启动 sshd + target-http 容器，等待 healthy
make sshd-smoke   # ssh 冒烟：应输出 "hello-from-mytunnel-test"
make sshd-logs    # 跟随 sshd 日志
make sshd-down    # 停止并清理
```

底层等价命令见 [scripts/test-sshd.sh](./scripts/test-sshd.sh) 与 [docker-compose.test.yml](./docker-compose.test.yml)。测试固件（预置密钥、host key、known_hosts）在 [Tests/Fixtures/](./Tests/Fixtures/README.md)。

### Lint
```bash
brew install swiftlint swiftformat   # 首次
swiftlint lint --strict
swiftformat --lint .
```

## 目录结构

```
Sources/
├── App/           # 应用入口、AppDelegate、AppState
├── UI/            # SwiftUI 视图（MainWindow / MenuBar / ...）
├── Domain/        # 领域模型、TunnelManager、Supervisor（S2+ 填充）
├── SSH/           # SSH 引擎抽象与实现（S1 填充）
├── Persistence/   # SwiftData 存储（S2 填充）
├── Platform/      # Keychain、NetworkMonitor 等（S2+ 填充）
Tests/
└── MyTunnelTests/
```

模块划分严格对应 [DESIGN.md 4.2](./DESIGN.md#42-模块划分swift-package-目录建议)。

## 后续里程碑

参见 [PLAN.md · Sprint 1](./PLAN.md)。
