// swift-tools-version: 6.2
import PackageDescription

let package = Package(
    name: "RootshellEffects",
    defaultLocalization: "en",
    platforms: [.iOS(.v18), .macCatalyst(.v18), .visionOS(.v2)],
    products: [.library(name: "RootshellEffects", targets: ["RootshellEffects"])],
    targets: [
        .target(
            name: "RootshellEffects",
            resources: [.process("Resources")],
            swiftSettings: [.defaultIsolation(MainActor.self)]
        ),
        .testTarget(name: "RootshellEffectsTests", dependencies: ["RootshellEffects"]),
    ],
    swiftLanguageModes: [.v5]
)
