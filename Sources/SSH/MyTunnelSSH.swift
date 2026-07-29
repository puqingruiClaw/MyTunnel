import Foundation
import Logging

/// MyTunnelSSH 模块公开入口。
/// - 通过 [`makeLibSSH2Engine`](x-source-tag://makeLibSSH2Engine) 拿到 Sprint S1 T1.2 的 Spike 引擎。
/// - 未来加入引擎 B 时，本文件会承载 `makeSystemSSHEngine()` 与选择器。
public enum MyTunnelSSH {
    public static let moduleName = "MyTunnelSSH"
    public static let logger = Logger(label: "com.mytunnel.ssh")

    /// - Tag: makeLibSSH2Engine
    public static func makeLibSSH2Engine() -> SSHEngine {
        LibSSH2Engine()
    }
}
