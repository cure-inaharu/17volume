// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "SeventeenVolume",
    platforms: [
        .macOS(.v14)
    ],
    products: [
        .executable(name: "SeventeenVolume", targets: ["SeventeenVolume"])
    ],
    targets: [
        .executableTarget(
            name: "SeventeenVolume",
            path: "Sources/SeventeenVolume",
            linkerSettings: [
                .linkedFramework("CoreAudio"),
                .linkedFramework("AudioToolbox"),
                .linkedFramework("AppKit"),
                .linkedFramework("SwiftUI"),
                .linkedFramework("ServiceManagement")
            ]
        )
    ]
)
