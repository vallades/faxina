// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "Faxina",
    platforms: [.macOS(.v14)],
    products: [
        .library(name: "FaxinaCore", targets: ["FaxinaCore"]),
        .executable(name: "FaxinaApp", targets: ["FaxinaApp"]),
        .executable(name: "faxina", targets: ["faxina"]),
    ],
    dependencies: [
        .package(url: "https://github.com/apple/swift-argument-parser.git", from: "1.5.0")
    ],
    targets: [
        .target(
            name: "FaxinaCore",
            resources: [.copy("Resources/default.json"), .copy("Resources/caches.json")]
        ),
        .executableTarget(
            name: "faxina",
            dependencies: [
                "FaxinaCore", "FaxinaMCP",
                .product(name: "ArgumentParser", package: "swift-argument-parser"),
            ]
        ),
        .target(name: "FaxinaMCP", dependencies: ["FaxinaCore"]),
        .target(
            name: "FaxinaUI",
            dependencies: ["FaxinaCore"],
            resources: [
                .copy("Resources/art-broom.png"), .copy("Resources/art-clean.png"),
                .copy("Resources/art-history.png"), .copy("Resources/art-nothing.png"),
            ]
        ),
        .executableTarget(name: "FaxinaApp", dependencies: ["FaxinaUI"]),
        .testTarget(name: "FaxinaCoreTests", dependencies: ["FaxinaCore"]),
        .testTarget(name: "FaxinaMCPTests", dependencies: ["FaxinaMCP", "FaxinaCore", "faxina"]),
        .testTarget(name: "FaxinaUITests", dependencies: ["FaxinaUI", "FaxinaCore"]),
    ]
)
