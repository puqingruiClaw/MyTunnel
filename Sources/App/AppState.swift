import Foundation
import Combine
import MyTunnelDomain

@MainActor
public final class AppState: ObservableObject {
    @Published public var tunnels: [TunnelStub] = TunnelStub.sample
    @Published public var selection: TunnelStub.ID?

    public init() {}

    public var activeCount: Int {
        tunnels.filter { $0.status == .connected }.count
    }
}
