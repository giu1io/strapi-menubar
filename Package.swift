// swift-tools-version: 5.9
import PackageDescription

let package = Package(
    name: "StrapiMenuBar",
    platforms: [
        .macOS(.v13)
    ],
    dependencies: [
        // Sparkle powers in-app auto-updates from the GitHub-releases appcast.
        // Only the real app links it; the Core library and the demo build stay
        // dependency-free so tests and screenshots don't pull in the framework.
        .package(url: "https://github.com/sparkle-project/Sparkle", from: "2.6.0")
    ],
    targets: [
        // Shared code: models, services, store, and the SwiftUI views. Both the
        // real app and the demo/screenshot build depend on this library; each
        // provides only its own @main entry point.
        .target(
            name: "StrapiMenuBarCore",
            path: "Sources/StrapiMenuBarCore"
        ),
        // The real menu-bar app. Links Sparkle for auto-updates.
        .executableTarget(
            name: "StrapiMenuBar",
            dependencies: [
                "StrapiMenuBarCore",
                .product(name: "Sparkle", package: "Sparkle")
            ],
            path: "Sources/StrapiMenuBar"
        ),
        // Boots the real UI with fixed sample data for screenshots — no live
        // process scanning. Run with `swift run StrapiMenuBarDemo`.
        .executableTarget(
            name: "StrapiMenuBarDemo",
            dependencies: ["StrapiMenuBarCore"],
            path: "Sources/StrapiMenuBarDemo"
        ),
        .testTarget(
            name: "StrapiMenuBarTests",
            dependencies: ["StrapiMenuBarCore"],
            path: "Tests/StrapiMenuBarTests"
        )
    ]
)
