// swift-tools-version: 6.2
import PackageDescription

let package = Package(
    name: "StarFox",
    platforms: [.macOS(.v26)],
    targets: [
        .executableTarget(
            name: "StarFox",
            path: "Sources/StarFox",
            resources: [.copy("Resources/Ships")],
            swiftSettings: [.swiftLanguageMode(.v5)]
        ),
        .testTarget(name: "StarFoxTests", dependencies: ["StarFox"])
    ]
)
