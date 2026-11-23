// swift-tools-version: 6.0

import PackageDescription

let package = Package(
    name: "SysPulse",
    defaultLocalization: "en",
    platforms: [
        .macOS(.v14)
    ],
    products: [
        .library(name: "SysPulseCore", targets: ["SysPulseCore"]),
        .executable(name: "SysPulse", targets: ["SysPulse"]),
        .executable(name: "syspulse-smc", targets: ["syspulse-smc"])
    ],
    targets: [
        .target(
            name: "SysPulseCore",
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
            dependencies: ["SysPulseCore"]
        ),
        .executableTarget(
            name: "syspulse-smc",
            dependencies: ["SysPulseCore"],
            linkerSettings: [
                .linkedFramework("IOKit")
            ]
        ),
        .testTarget(
            name: "SysPulseCoreTests",
            dependencies: ["SysPulseCore"]
        )
    ]
)
