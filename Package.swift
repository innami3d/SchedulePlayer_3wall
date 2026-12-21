// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "GeoBoxPlayer",
    platforms: [.macOS(.v14)],
    products: [.executable(name: "GeoBoxPlayer", targets: ["GeoBoxPlayer"])],
    targets: [
        .target(name: "PlayerCore"),
        .target(name: "AudioGain", linkerSettings: [.linkedFramework("MediaToolbox")]),
        .executableTarget(name: "GeoBoxPlayer", dependencies: ["PlayerCore", "AudioGain"]),
        .testTarget(name: "PlayerCoreTests", dependencies: ["PlayerCore"]),
        .testTarget(name: "PlayerAppTests", dependencies: ["GeoBoxPlayer", "PlayerCore"])
    ],
    swiftLanguageModes: [.v5]
)
