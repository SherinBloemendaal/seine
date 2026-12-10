// swift-tools-version: 6.2
import PackageDescription

let package = Package(
    name: "Seine",
    defaultLocalization: "en",
    platforms: [.macOS(.v26)],
    products: [
        .executable(name: "Seine", targets: ["Seine"]),
        .library(name: "SeineKit", targets: ["SeineKit"]),
    ],
    dependencies: [
        // In-app updates, the same framework the sibling apps use.
        .package(url: "https://github.com/sparkle-project/Sparkle", exact: "2.10.0"),
    ],
    targets: [
        // Everything that finds devices on the network and what they offer. No UI.
        .target(name: "SeineKit"),
        .executableTarget(
            name: "Seine",
            dependencies: [
                "SeineKit",
                .product(name: "Sparkle", package: "Sparkle"),
            ],
            resources: [.process("Resources")],
            swiftSettings: [.defaultIsolation(MainActor.self)]
        ),
        .testTarget(name: "SeineKitTests", dependencies: ["SeineKit"]),
        .testTarget(
            name: "SeineTests",
            dependencies: ["Seine", "SeineKit"],
            swiftSettings: [.defaultIsolation(MainActor.self)]
        ),
    ]
)
