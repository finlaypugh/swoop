// swift-tools-version:5.10
import PackageDescription

let package = Package(
    name: "Swoop",
    platforms: [.macOS(.v14)],
    targets: [
        // Contract module shared by every other module. Foundation only.
        .target(name: "SwoopShared", path: "Sources/Shared"),
        .target(name: "SwoopDesign", path: "Sources/Design"),
        .target(name: "SwoopCore", dependencies: ["SwoopShared"], path: "Sources/Core"),
        .target(name: "SwoopBrain", dependencies: ["SwoopShared"], path: "Sources/Brain"),
        .target(name: "SwoopSeeing", dependencies: ["SwoopShared"], path: "Sources/Seeing"),
        .target(name: "SwoopActing", dependencies: ["SwoopShared"], path: "Sources/Acting"),
        .target(name: "SwoopInterface", dependencies: ["SwoopShared", "SwoopDesign"], path: "Sources/Interface"),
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
            path: "Sources/App"
        ),
        .testTarget(name: "SharedTests", dependencies: ["SwoopShared"], path: "Tests/SharedTests"),
        .testTarget(name: "DesignTests", dependencies: ["SwoopDesign", "SwoopShared"], path: "Tests/DesignTests"),
        .testTarget(name: "CoreTests", dependencies: ["SwoopCore", "SwoopShared"], path: "Tests/CoreTests"),
        .testTarget(name: "BrainTests", dependencies: ["SwoopBrain", "SwoopShared"], path: "Tests/BrainTests"),
        .testTarget(name: "SeeingTests", dependencies: ["SwoopSeeing", "SwoopShared"], path: "Tests/SeeingTests"),
        .testTarget(name: "ActingTests", dependencies: ["SwoopActing", "SwoopShared"], path: "Tests/ActingTests"),
        .testTarget(name: "InterfaceTests", dependencies: ["SwoopInterface", "SwoopShared"], path: "Tests/InterfaceTests"),
        .testTarget(name: "AppTests", dependencies: ["Swoop", "SwoopShared"], path: "Tests/AppTests"),
    ]
)
