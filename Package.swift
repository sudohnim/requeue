// swift-tools-version: 6.2
import PackageDescription

let package = Package(
    name: "Requeue",
    platforms: [.macOS(.v26)],
    targets: [
        .target(name: "RequeueCore", path: "Core", linkerSettings: [.linkedLibrary("sqlite3")]),
        .executableTarget(
            name: "Requeue", dependencies: ["RequeueCore"], path: "App",
            exclude: ["Info.plist", "AppIcon.icns"]),
        .testTarget(name: "RequeueTests", dependencies: ["Requeue", "RequeueCore"], path: "Tests"),
    ],
    swiftLanguageModes: [.v5]
)
