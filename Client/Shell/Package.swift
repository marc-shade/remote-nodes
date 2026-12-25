// swift-tools-version: 6.1
import PackageDescription

let package = Package(
    name: "NodeSSH",
    platforms: [.macOS(.v15)],
    products: [.library(name: "NodeSSH", targets: ["NodeSSH"])],
    dependencies: [
        .package(url: "https://github.com/apple/swift-nio-ssh.git", exact: "0.15.5"),
        .package(url: "https://github.com/apple/swift-nio.git", exact: "2.106.1")
    ],
    targets: [
        .target(name: "NodeSSH", dependencies: [
            .product(name: "NIOSSH", package: "swift-nio-ssh"),
            .product(name: "NIOCore", package: "swift-nio"),
            .product(name: "NIOPosix", package: "swift-nio")
        ]),
        .executableTarget(name: "TunnelTiming", dependencies: ["NodeSSH"], path: "Benchmarks"),
        .testTarget(name: "NodeSSHTests", dependencies: [
            "NodeSSH", .product(name: "NIOSSH", package: "swift-nio-ssh"),
            .product(name: "NIOCore", package: "swift-nio"),
            .product(name: "NIOPosix", package: "swift-nio")
        ])
    ]
)
