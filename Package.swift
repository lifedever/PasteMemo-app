// swift-tools-version: 6.0

import PackageDescription

let package = Package(
    name: "PasteMemo",
    defaultLocalization: "en",
    platforms: [.macOS(.v14)],
    targets: [
        .executableTarget(
            name: "PasteMemo",
            path: "Sources",
            exclude: ["MCPProxy"],
            resources: [
                .process("Localization"),
                .copy("Resources"),
            ]
        ),
        .executableTarget(
            name: "pastememo-mcp",
            path: "Sources/MCPProxy"
        ),
        .testTarget(
            name: "PasteMemoTests",
            dependencies: ["PasteMemo"],
            path: "Tests"
        ),
    ]
)
