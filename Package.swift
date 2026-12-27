// swift-tools-version: 6.0

import PackageDescription

let package = Package(
    name: "Saum",
    defaultLocalization: "en",
    platforms: [
        .macOS(.v14)
    ],
    products: [
        .library(name: "SaumSMC", targets: ["SaumSMC"]),
        .library(name: "SaumCore", targets: ["SaumCore"]),
        .executable(name: "Saum", targets: ["Saum"]),
        .executable(name: "saum-smc", targets: ["saum-smc"])
    ],
    targets: [
        .target(
            name: "SaumSMC",
            linkerSettings: [
                .linkedFramework("IOKit"),
                .linkedFramework("Security")
            ]
        ),
        .target(
            name: "SaumSMART",
            linkerSettings: [.linkedFramework("IOKit"), .linkedFramework("CoreFoundation")]
        ),
        .target(
            name: "SaumCore",
            dependencies: ["SaumSMC", "SaumSMART"],
            resources: [
                .process("Resources")
            ],
            linkerSettings: [
                .linkedLibrary("sqlite3"),
                .linkedFramework("DiskArbitration"),
                .linkedFramework("IOKit"),
                .linkedFramework("AppKit")
            ]
        ),
        .executableTarget(
            name: "Saum",
            dependencies: ["SaumCore"],
            resources: [
                .copy("Resources/AirPodsModels")
            ],
            linkerSettings: [
                .linkedFramework("ScreenCaptureKit"),
                .linkedFramework("AVFoundation"),
                .linkedFramework("CoreAudio"),
                .linkedFramework("CoreMedia"),
                .linkedFramework("CoreVideo"),
                .linkedFramework("ImageIO"),
                .linkedFramework("ApplicationServices"),
                .linkedFramework("EventKit"),
                .linkedFramework("CoreLocation"),
                .linkedFramework("Network"),
                .linkedFramework("QuickLookThumbnailing"),
                .linkedFramework("Vision"),
                .linkedFramework("VisionKit"),
                .linkedFramework("ServiceManagement"),
                .linkedLibrary("sqlite3")
            ]
        ),
        .executableTarget(
            name: "saum-smc",
            dependencies: ["SaumSMC"],
            linkerSettings: [
                .linkedFramework("IOKit")
            ]
        ),
        .testTarget(
            name: "SaumCoreTests",
            dependencies: ["SaumCore", "SaumSMC"]
        )
    ]
)
