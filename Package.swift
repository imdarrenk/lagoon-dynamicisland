// swift-tools-version: 5.9
import PackageDescription

let package = Package(
    name: "DynamicLake",
    platforms: [.macOS("26.0")],
    products: [
        .executable(name: "DynamicLake", targets: ["DynamicLake"])
    ],
    targets: [
        .executableTarget(
            name: "DynamicLake",
            path: "Sources/DynamicLake",
            swiftSettings: [
                .unsafeFlags(["-Osize"], .when(configuration: .release))
            ],
            linkerSettings: [
                .linkedFramework("AppKit"),
                .linkedFramework("SwiftUI"),
                .linkedFramework("ServiceManagement"),
                .linkedFramework("AVKit"),
                .linkedFramework("QuickLookThumbnailing"),
                .linkedFramework("Carbon"),
                .linkedFramework("CoreAudio"),
                .linkedFramework("AudioToolbox"),
                .linkedFramework("IOKit"),
                .linkedFramework("IOBluetooth"),
                .linkedFramework("CoreBluetooth"),
                .linkedFramework("ApplicationServices")
            ]
        )
    ],
    swiftLanguageVersions: [.v5]
)
