import Foundation
import Logging

/// MyTunnelSSH 模块公开入口。
/// - 通过 [`makeLibSSH2Engine`](x-source-tag://makeLibSSH2Engine) 拿到 Sprint S1 T1.2 的 Spike 引擎（引擎 A）。
/// - 通过 [`makeSystemSSHEngine`](x-source-tag://makeSystemSSHEngine) 拿到 Sprint S1 T1.3 的 Spike 引擎（引擎 B）。
/// - 未来会承载引擎选择器（依据配置自动切换）。
public enum MyTunnelSSH {
    public static let moduleName = "MyTunnelSSH"
    public static let logger = Logger(label: "com.mytunnel.ssh")

    /// - Tag: makeLibSSH2Engine
    public static func makeLibSSH2Engine() -> SSHEngine {
        LibSSH2Engine()
    }

    /// - Tag: makeSystemSSHEngine
    public static func makeSystemSSHEngine(
        options: SystemSSHEngine.Options = .init()
    ) -> SSHEngine {
        SystemSSHEngine(options: options)
    }
}
