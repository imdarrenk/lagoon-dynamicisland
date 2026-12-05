// swift-tools-version: 5.9
import PackageDescription

let package = Package(
    name: "Lagoon",
    platforms: [.macOS("26.0")],
    products: [
        .executable(name: "Lagoon", targets: ["Lagoon"])
    ],
    targets: [
        .executableTarget(
            name: "Lagoon",
            path: "Sources/Lagoon",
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
