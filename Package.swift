// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "jugi",
    platforms: [.macOS(.v14)],
    dependencies: [
        .package(url: "https://github.com/apple/swift-argument-parser", exact: "1.8.2"),
    ],
    targets: [
        .target(name: "JugiCore"),
        .executableTarget(
            name: "jugi",
            dependencies: [
                "JugiCore",
                .product(name: "ArgumentParser", package: "swift-argument-parser"),
            ]
        ),
        .target(name: "JugiMenuCore", dependencies: ["JugiCore"], path: "Sources/JugiMenu/Core"),
        .executableTarget(name: "JugiMenu", dependencies: ["JugiCore", "JugiMenuCore"], path: "Sources/JugiMenu/App"),
        .testTarget(name: "JugiCoreTests", dependencies: ["JugiCore"]),
        .testTarget(name: "JugiMenuTests", dependencies: ["JugiCore", "JugiMenuCore"]),
    ],
    swiftLanguageModes: [.v6]
)
