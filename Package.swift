// swift-tools-version: 6.2
import PackageDescription

let package = Package(
    name: "Requeue",
    platforms: [.macOS(.v26)],
    targets: [
        .target(name: "RequeueCore", path: "Core", linkerSettings: [.linkedLibrary("sqlite3")]),
        .testTarget(name: "RequeueTests", dependencies: ["RequeueCore"], path: "Tests"),
    ],
    swiftLanguageModes: [.v5]
)
