// swift-tools-version: 6.0

import PackageDescription

let package = Package(
    name: "SysPulse",
    defaultLocalization: "en",
    platforms: [
        .macOS(.v14)
    ],
    products: [
        .library(name: "SysPulseSMC", targets: ["SysPulseSMC"]),
        .library(name: "SysPulseCore", targets: ["SysPulseCore"]),
        .executable(name: "SysPulse", targets: ["SysPulse"]),
        .executable(name: "syspulse-smc", targets: ["syspulse-smc"])
    ],
    targets: [
        .target(
            name: "SysPulseSMC",
            linkerSettings: [
                .linkedFramework("IOKit"),
                .linkedFramework("Security")
            ]
        ),
        .target(
            name: "SysPulseCore",
            dependencies: ["SysPulseSMC"],
            resources: [
                .process("Resources")
            ],
            linkerSettings: [
                .linkedFramework("IOKit"),
                .linkedFramework("AppKit"),
                .linkedFramework("ServiceManagement")
            ]
        ),
        .executableTarget(
            name: "SysPulse",
            dependencies: ["SysPulseCore"],
            linkerSettings: [
                .linkedFramework("ScreenCaptureKit"),
                .linkedFramework("ApplicationServices"),
                .linkedFramework("EventKit"),
                .linkedFramework("CoreLocation"),
                .linkedFramework("Network"),
                .linkedFramework("QuickLookThumbnailing"),
                .linkedLibrary("sqlite3")
            ]
        ),
        .executableTarget(
            name: "syspulse-smc",
            dependencies: ["SysPulseSMC"],
            linkerSettings: [
                .linkedFramework("IOKit")
            ]
        ),
        .testTarget(
            name: "SysPulseCoreTests",
            dependencies: ["SysPulseCore", "SysPulseSMC"]
        )
    ]
)
