// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "ChePPTXMCP",
    platforms: [.macOS(.v15)],
    dependencies: [
        .package(url: "https://github.com/PsychQuant/che-mcp-kit-swift.git", .upToNextMinor(from: "0.3.0")),
        .package(url: "https://github.com/PsychQuant/pptx-swift.git", from: "0.6.0"),
    ],
    targets: [
        .executableTarget(
            name: "ChePPTXMCP",
            dependencies: [
                .product(name: "CheMCPKit", package: "che-mcp-kit-swift"),
                .product(name: "PPTXSwift", package: "pptx-swift"),
            ]
        ),
        .testTarget(
            name: "ChePPTXMCPTests",
            dependencies: [
                "ChePPTXMCP",
                .product(name: "CheMCPKit", package: "che-mcp-kit-swift"),
                .product(name: "PPTXSwift", package: "pptx-swift"),
            ]
        ),
    ]
)
