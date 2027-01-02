// swift-tools-version: 6.0

import PackageDescription

let package = Package(
    name: "PasteMemo",
    defaultLocalization: "en",
    platforms: [.macOS(.v14)],
    dependencies: [
        .package(url: "https://github.com/apple/swift-certificates.git", exact: "1.21.2"),
    ],
    targets: [
        .target(name: "UpdateKit", path: "UpdateKit"),
        .executableTarget(
            name: "PasteMemo",
            dependencies: ["UpdateKit", .product(name: "X509", package: "swift-certificates")],
            path: "Sources",
            exclude: ["MCPProxy"],
            resources: [
                .process("Localization"),
                .copy("Resources"),
            ]
        ),
        .executableTarget(
            name: "pastememo-update", dependencies: ["UpdateKit"], path: "UpdateHelper"
        ),
        .executableTarget(
            name: "pastememo-mcp",
            path: "Sources/MCPProxy"
        ),
        .testTarget(
            name: "PasteMemoTests",
            dependencies: ["PasteMemo", "UpdateKit"],
            path: "Tests"
        ),
    ]
)
