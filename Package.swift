// swift-tools-version: 6.0

import PackageDescription

let package = Package(
    name: "WindowSwitch",
    platforms: [
        .macOS(.v14)
    ],
    products: [
        .executable(
            name: "WindowSwitch",
            targets: ["WindowSwitch"]
        )
    ],
    targets: [
        .executableTarget(
            name: "WindowSwitch",
            path: "Sources/WindowSwitch",
            linkerSettings: [
                .linkedFramework("AppKit"),
                .linkedFramework("SwiftUI"),
                .linkedFramework("ScreenCaptureKit"),
                .linkedFramework("ApplicationServices"),
                .linkedFramework("CoreGraphics"),
                .linkedFramework("ServiceManagement"),
                .linkedFramework("Carbon")
            ]
        ),
        .testTarget(name: "WindowSwitchTests", dependencies: ["WindowSwitch"])
    ]
)
