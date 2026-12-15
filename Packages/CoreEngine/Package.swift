// swift-tools-version: 6.2
import PackageDescription

let package = Package(
    name: "CoreEngine",
    platforms: [.macOS(.v26)],
    products: [
        .library(name: "CoreEngine", targets: ["CoreEngine"]),
        .executable(name: "orderly-cli", targets: ["CoreCLI"]),
    ],
    targets: [
        .target(
            name: "CoreEngine",
            linkerSettings: [.linkedLibrary("sqlite3")]
        ),
        .executableTarget(
            name: "CoreCLI",
            dependencies: ["CoreEngine"]
        ),
        .testTarget(
            name: "CoreEngineTests",
            dependencies: ["CoreEngine"]
        ),
    ]
)
