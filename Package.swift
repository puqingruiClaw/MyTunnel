// swift-tools-version: 5.9
import PackageDescription

let package = Package(
    name: "MyTunnel",
    platforms: [
        .macOS(.v13)
    ],
    products: [
        .executable(name: "MyTunnel", targets: ["MyTunnelApp"])
    ],
    dependencies: [
        .package(url: "https://github.com/apple/swift-log.git", from: "1.5.0")
    ],
    targets: [
        .executableTarget(
            name: "MyTunnelApp",
            dependencies: [
                "MyTunnelUI",
                "MyTunnelDomain",
                "MyTunnelPlatform",
                .product(name: "Logging", package: "swift-log")
            ],
            path: "Sources/App"
        ),
        .target(
            name: "MyTunnelUI",
            dependencies: ["MyTunnelDomain"],
            path: "Sources/UI"
        ),
        .target(
            name: "MyTunnelDomain",
            dependencies: [
                "MyTunnelSSH",
                "MyTunnelPersistence",
                "MyTunnelPlatform",
                .product(name: "Logging", package: "swift-log")
            ],
            path: "Sources/Domain"
        ),
        .target(
            name: "MyTunnelSSH",
            dependencies: [
                "MyTunnelPlatform",
                .product(name: "Logging", package: "swift-log")
            ],
            path: "Sources/SSH"
        ),
        .target(
            name: "MyTunnelPersistence",
            dependencies: [
                .product(name: "Logging", package: "swift-log")
            ],
            path: "Sources/Persistence"
        ),
        .target(
            name: "MyTunnelPlatform",
            dependencies: [
                .product(name: "Logging", package: "swift-log")
            ],
            path: "Sources/Platform"
        ),
        .testTarget(
            name: "MyTunnelTests",
            dependencies: [
                "MyTunnelDomain",
                "MyTunnelPlatform"
            ],
            path: "Tests/MyTunnelTests"
        )
    ]
)
