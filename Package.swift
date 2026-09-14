// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "amphora",
    platforms: [.macOS(.v14)],
    products: [
        .executable(name: "amphora", targets: ["amphora"]),
        .executable(name: "AmphoraApp", targets: ["AmphoraApp"]),
        .library(name: "AmphoraKit", targets: ["AmphoraKit"]),
    ],
    dependencies: [
        .package(url: "https://github.com/apple/swift-argument-parser", from: "1.5.0"),
        .package(url: "https://github.com/jpsim/Yams", from: "6.0.0"),
    ],
    targets: [
        .target(
            name: "AmphoraKit",
            dependencies: [.product(name: "Yams", package: "Yams")]
        ),
        .executableTarget(
            name: "amphora",
            dependencies: [
                "AmphoraKit",
                .product(name: "ArgumentParser", package: "swift-argument-parser"),
            ]
        ),
        .executableTarget(
            name: "AmphoraApp",
            dependencies: ["AmphoraKit"],
            // Copied into the .app by scripts/build-app.sh, where Bundle.main finds them.
            exclude: ["Resources"]
        ),
        .testTarget(
            name: "AmphoraKitTests",
            dependencies: ["AmphoraKit"],
            resources: [.copy("Fixtures")]
        ),
    ]
)
