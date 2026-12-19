// swift-tools-version: 6.0
import PackageDescription
import Foundation

let rustLibrary = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
    .appendingPathComponent(".build/macmon/release/libpulse_macmon.a").path

let package = Package(
    name: "PulseBar",
    platforms: [.macOS(.v14)],
    products: [
        .executable(name: "PulseBar", targets: ["PulseBar"]),
        .executable(name: "PulseBarFanHelper", targets: ["PulseBarFanHelper"]),
        .library(name: "MonitorCore", targets: ["MonitorCore"])
    ],
    targets: [
        .target(name: "SystemBridge", publicHeadersPath: "include", linkerSettings: [.linkedFramework("IOKit"), .linkedFramework("SystemConfiguration"), .linkedLibrary("curl")]),
        .target(name: "ProcessBridge", publicHeadersPath: "include", linkerSettings: [.linkedLibrary("proc")]),
        .target(name: "MonitorCore", dependencies: ["SystemBridge", "ProcessBridge"], linkerSettings: [.linkedFramework("AppKit"), .linkedFramework("IOKit"), .linkedLibrary("IOReport"), .unsafeFlags([rustLibrary])]),
        .target(name: "FanControlIPC", linkerSettings: [.linkedFramework("ServiceManagement"), .linkedFramework("Security")]),
        .target(name: "FanControlBridge", publicHeadersPath: "include", linkerSettings: [.linkedFramework("IOKit")]),
        .executableTarget(name: "PulseBarFanHelper", dependencies: ["FanControlIPC", "FanControlBridge"], linkerSettings: [.linkedFramework("Security"), .linkedFramework("SystemConfiguration")]),
        .executableTarget(name: "PulseBar", dependencies: ["SystemBridge", "MonitorCore", "FanControlIPC"], linkerSettings: [.linkedFramework("AppKit"), .linkedFramework("SwiftUI")]),
        .testTarget(name: "MonitorCoreTests", dependencies: ["MonitorCore"]),
        .testTarget(name: "PulseBarUITests", dependencies: ["PulseBar", "FanControlIPC"])
    ],
    swiftLanguageModes: [.v5]
)
