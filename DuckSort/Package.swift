// swift-tools-version: 6.0

import PackageDescription

let package = Package(
    name: "DuckSort",
    platforms: [
        .macOS("27.0")
    ],
    products: [
        .executable(name: "DuckSort", targets: ["DuckSort"])
    ],
    dependencies: [
        .package(url: "https://github.com/facebook/zstd.git", exact: "1.6.0")
    ],
    targets: [
        .executableTarget(
            name: "DuckSort",
            dependencies: [.product(name: "libzstd", package: "zstd")],
            path: "DuckSort",
            exclude: ["Info.plist"],
            resources: [
                .process("Resources")
            ]
        ),
        .testTarget(
            name: "DuckSortTests",
            dependencies: ["DuckSort"],
            path: "Tests/DuckSortTests"
        )
    ]
)
