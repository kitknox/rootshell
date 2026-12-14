// swift-tools-version: 6.2
import PackageDescription

let package = Package(
    name: "RootshellEffects",
    platforms: [.iOS(.v18), .macCatalyst(.v18), .visionOS(.v2)],
    products: [.library(name: "RootshellEffects", targets: ["RootshellEffects"])],
    targets: [
        .target(
            name: "RootshellEffects",
            swiftSettings: [.defaultIsolation(MainActor.self)]
        ),
        .testTarget(name: "RootshellEffectsTests", dependencies: ["RootshellEffects"]),
    ],
    swiftLanguageModes: [.v5]
)
