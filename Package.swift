// swift-tools-version: 6.0

import Foundation
import PackageDescription

let rustLibrary = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
    .appendingPathComponent(".build/rust/release").path

let package = Package(
    name: "Devices",
    platforms: [.macOS(.v14)],
    products: [
        .executable(name: "devices", targets: ["DevicesCLI"]),
        .executable(name: "DevicesApp", targets: ["DevicesApp"]),
    ],
    targets: [
        .target(name: "SimulatorDisplay", cSettings: [.unsafeFlags(["-fobjc-arc"])], linkerSettings: [.linkedFramework("IOSurface")]),
        .target(name: "RustDevicesBridge"),
        .target(name: "AndroidVideo", linkerSettings: [.linkedLibrary("curl")]),
        .target(name: "DevicesCore", dependencies: ["SimulatorDisplay", "RustDevicesBridge"],
                resources: [.copy("SimulatorRunner")],
                linkerSettings: [.unsafeFlags(["-L", rustLibrary]), .linkedLibrary("devices_core")]),
        .target(name: "DevicesVideo", dependencies: ["DevicesCore", "SimulatorDisplay", "AndroidVideo"]),
        .executableTarget(name: "DevicesCLI", dependencies: ["DevicesCore", "DevicesVideo"]),
        .executableTarget(name: "DevicesApp", dependencies: ["DevicesCore", "DevicesVideo"]),
        .testTarget(name: "DevicesAppTests", dependencies: ["DevicesApp", "DevicesCore", "DevicesVideo", "AndroidVideo"]),
    ]
)
