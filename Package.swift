// swift-tools-version: 5.10
import PackageDescription
import Foundation

let cltTestingPlugin = "/Library/Developer/CommandLineTools/usr/lib/swift/host/plugins/testing/libTestingMacros.dylib"
let testSwiftSettings: [SwiftSetting] = FileManager.default.fileExists(atPath: cltTestingPlugin)
    ? [.unsafeFlags(["-load-resolved-plugin", "\(cltTestingPlugin)##TestingMacros"])]
    : []

let package = Package(
    name: "CritMonitor",
    platforms: [
        .macOS(.v14)
    ],
    products: [
        .library(name: "CritMonitorCore", targets: ["CritMonitorCore"]),
        .executable(name: "CritMonitor", targets: ["CritMonitor"])
    ],
    targets: [
        .target(
            name: "CritMonitorCore",
            path: "Sources/CritMonitorCore",
            linkerSettings: [
                .linkedFramework("AppKit"),
                .linkedFramework("IOKit"),
                .linkedFramework("UserNotifications"),
                .linkedFramework("ServiceManagement")
            ]
        ),
        .executableTarget(
            name: "CritMonitor",
            dependencies: ["CritMonitorCore"],
            path: "Sources/CritMonitor",
            linkerSettings: [
                .linkedFramework("AppKit"),
                .linkedFramework("SwiftUI"),
                .linkedFramework("Charts")
            ]
        ),
        .testTarget(
            name: "CritMonitorTests",
            dependencies: ["CritMonitorCore"],
            path: "Tests/CritMonitorTests",
            swiftSettings: testSwiftSettings
        )
    ]
)
