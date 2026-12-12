// swift-tools-version:5.9
import PackageDescription

let package = Package(
    name: "Vitals",
    platforms: [.macOS(.v14)],
    targets: [
        .target(name: "SMCKit", path: "Sources/SMCKit"),
        .executableTarget(name: "Vitals", dependencies: ["SMCKit"], path: "Sources/Vitals"),
        // Small tool installed as root (with the user's approval) to change fan speeds.
        .executableTarget(name: "VitalsFanHelper", dependencies: ["SMCKit"], path: "Sources/VitalsFanHelper"),
        // Tests use fixtures and a recording helper. No live fan commands.
        .testTarget(name: "VitalsTests", dependencies: ["Vitals", "SMCKit"], path: "Tests/VitalsTests"),
    ]
)
