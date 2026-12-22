// swift-tools-version:5.10
import PackageDescription

// Full data-race checking for every target. The Swift 6 compiler reports what it finds as warnings,
// and CI treats every warning as an error.
let strict: [SwiftSetting] = [.enableExperimentalFeature("StrictConcurrency")]

let package = Package(
    name: "Swoop",
    platforms: [.macOS(.v14)],
    targets: [
        // The contract between the modules. Every module except Design depends on it. Foundation only.
        .target(name: "SwoopShared", path: "Sources/Shared", swiftSettings: strict),
        .target(name: "SwoopDesign", path: "Sources/Design", swiftSettings: strict),
        .target(name: "SwoopCore", dependencies: ["SwoopShared"], path: "Sources/Core", swiftSettings: strict),
        .target(name: "SwoopBrain", dependencies: ["SwoopShared"], path: "Sources/Brain", swiftSettings: strict),
        .target(name: "SwoopSeeing", dependencies: ["SwoopShared"], path: "Sources/Seeing", swiftSettings: strict),
        .target(name: "SwoopActing", dependencies: ["SwoopShared"], path: "Sources/Acting", swiftSettings: strict),
        .target(name: "SwoopInterface", dependencies: ["SwoopShared", "SwoopDesign"], path: "Sources/Interface", swiftSettings: strict),
        .executableTarget(
            name: "Swoop",
            dependencies: [
                "SwoopShared",
                "SwoopDesign",
                "SwoopCore",
                "SwoopBrain",
                "SwoopSeeing",
                "SwoopActing",
                "SwoopInterface",
            ],
            path: "Sources/App",
            swiftSettings: strict
        ),
        .testTarget(name: "SharedTests", dependencies: ["SwoopShared"], path: "Tests/SharedTests", swiftSettings: strict),
        .testTarget(name: "DesignTests", dependencies: ["SwoopDesign", "SwoopShared"], path: "Tests/DesignTests", swiftSettings: strict),
        .testTarget(name: "CoreTests", dependencies: ["SwoopCore", "SwoopShared"], path: "Tests/CoreTests", swiftSettings: strict),
        .testTarget(name: "BrainTests", dependencies: ["SwoopBrain", "SwoopShared"], path: "Tests/BrainTests", swiftSettings: strict),
        .testTarget(name: "SeeingTests", dependencies: ["SwoopSeeing", "SwoopShared"], path: "Tests/SeeingTests", swiftSettings: strict),
        .testTarget(name: "ActingTests", dependencies: ["SwoopActing", "SwoopShared"], path: "Tests/ActingTests", swiftSettings: strict),
        .testTarget(name: "InterfaceTests", dependencies: ["SwoopInterface", "SwoopShared"], path: "Tests/InterfaceTests", swiftSettings: strict),
        .testTarget(name: "AppTests", dependencies: ["Swoop", "SwoopShared"], path: "Tests/AppTests", swiftSettings: strict),
    ]
)
