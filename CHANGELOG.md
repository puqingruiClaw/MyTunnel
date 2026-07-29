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

### Verified (2026-07-29)
在本机 Xcode 26.6 (Build 17F113) / Swift 6.3.3 / arm64 macOS 26 环境下：

| 验证项 | 命令 | 结果 |
| --- | --- | --- |
| 冷启动全量编译 | `swift build --disable-sandbox` | ✅ Build complete! (9.99s) |
| 单元测试 | `swift test --disable-sandbox` | ✅ 3/3 tests passed (0.002s) |
| App 启动 | `swift run --disable-sandbox MyTunnel` | ✅ AppDelegate 日志 "MyTunnel launched" |
| 运行时资源 | `ps` 观测 | CPU 0.0% / RSS 85 MB（达到设计文档非功能指标） |


[Unreleased]: https://github.com/your-org/MyTunnel/compare/main...HEAD
