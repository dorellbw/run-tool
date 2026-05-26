// swift-tools-version: 5.9
import PackageDescription

let package = Package(
    name: "RunTool",
    platforms: [.macOS(.v13)],
    targets: [
        .executableTarget(
            name: "RunTool",
            path: "Sources/RunTool",
            resources: [
                .copy("Resources")
            ]
        )
    ]
)
