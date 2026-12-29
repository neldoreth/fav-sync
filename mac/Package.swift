// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "FavSync",
    platforms: [.macOS(.v14)],
    targets: [
        .target(name: "FavSyncCore", swiftSettings: [.swiftLanguageMode(.v5)]),
        .executableTarget(name: "FavSync", dependencies: ["FavSyncCore"], swiftSettings: [.swiftLanguageMode(.v5)]),
        .testTarget(name: "FavSyncCoreTests", dependencies: ["FavSyncCore"], swiftSettings: [.swiftLanguageMode(.v5)]),
    ]
)
