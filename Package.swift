// swift-tools-version: 6.2
import Foundation
import PackageDescription

// Only the App Store build has the plan, so only that build needs RevenueCat.
let store = ProcessInfo.processInfo.environment["REQUEUE_STORE"] != nil

let package = Package(
    name: "Requeue",
    platforms: [.macOS(.v26)],
    dependencies: store ? [.package(url: "https://github.com/RevenueCat/purchases-ios-spm.git", exact: "5.114.0")] : [],
    targets: [
        .target(name: "RequeueCore", path: "Core", linkerSettings: [.linkedLibrary("sqlite3")]),
        .executableTarget(
            name: "Requeue",
            dependencies: ["RequeueCore"] + (store ? [.product(name: "RevenueCat", package: "purchases-ios-spm")] : []),
            path: "App", exclude: ["Info.plist", "AppIcon.icns", "PrivacyInfo.xcprivacy", "Store.entitlements"],
            swiftSettings: store ? [.define("STORE")] : []),
        .testTarget(name: "RequeueTests", dependencies: ["Requeue", "RequeueCore"], path: "Tests"),
    ],
    swiftLanguageModes: [.v5]
)
