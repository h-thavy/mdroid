// swift-tools-version:5.9
import PackageDescription

let package = Package(
    name: "Mdroid",
    platforms: [.macOS(.v14)],
    targets: [
        .executableTarget(
            name: "Mdroid",
            path: "Sources/Mdroid",
            linkerSettings: [
                .linkedFramework("AppKit"),
                .linkedFramework("SwiftUI"),
                .linkedFramework("AVFoundation"),
                .linkedFramework("CoreMedia"),
                .linkedFramework("CoreMediaIO"),
                .linkedFramework("IOKit"),
            ]
        )
    ],
    swiftLanguageVersions: [.v5]
)
