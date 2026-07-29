import Foundation

public struct TunnelStub: Identifiable, Hashable {
    public enum Status: String {
        case idle
        case connecting
        case connected
        case reconnecting
        case failed
    }

    public enum Kind: String {
        case local
        case remote
        case dynamic
    }

    public let id: UUID
    public var name: String
    public var kind: Kind
    public var listen: String
    public var target: String
    public var status: Status

    public init(
        id: UUID = UUID(),
        name: String,
        kind: Kind,
        listen: String,
        target: String,
        status: Status = .idle
    ) {
        self.id = id
        self.name = name
        self.kind = kind
        self.listen = listen
        self.target = target
        self.status = status
    }
}

public extension TunnelStub {
    static let sample: [TunnelStub] = [
        TunnelStub(
            name: "Prod MySQL",
            kind: .local,
            listen: "127.0.0.1:3307",
            target: "mysql.internal:3306",
            status: .idle
        ),
        TunnelStub(
            name: "Office SOCKS",
            kind: .dynamic,
            listen: "127.0.0.1:1080",
            target: "-",
            status: .idle
        )
    ]
}
