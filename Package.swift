// swift-tools-version: 5.9
import PackageDescription

let package = Package(
    name: "MyTunnel",
    platforms: [
        .macOS(.v14)
    ],
    products: [
        .executable(name: "MyTunnel", targets: ["MyTunnelApp"])
    ],
    dependencies: [
        .package(url: "https://github.com/apple/swift-log.git", from: "1.5.0"),
        // ADR-001: SSH 引擎 A · libssh2 via SwiftPM binaryTarget
        // Tag pinned exactly (not semver-compatible; see ADR-001 §5 "上游事实修正")
        .package(
            url: "https://github.com/DimaRU/Libssh2Prebuild.git",
            exact: "1.11.0-OpenSSL-1-1-1w"
        )
    ],
    targets: [
        .executableTarget(
            name: "MyTunnelApp",
            dependencies: [
                "MyTunnelUI",
                "MyTunnelDomain",
                "MyTunnelPlatform",
                "MyTunnelSSH",
                .product(name: "Logging", package: "swift-log")
            ],
            path: "Sources/App"
        ),
        .target(
            name: "MyTunnelUI",
            dependencies: ["MyTunnelDomain", "MyTunnelPlatform"],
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
                .product(name: "Logging", package: "swift-log"),
                .product(name: "CSSH", package: "Libssh2Prebuild")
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
                "MyTunnelPlatform",
                "MyTunnelSSH",
                "MyTunnelUI"
            ],
            path: "Tests/MyTunnelTests"
        )
    ]
)
