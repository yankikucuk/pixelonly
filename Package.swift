// swift-tools-version: 6.2
import PackageDescription

let package = Package(
    name: "PixelOnly",
    platforms: [.macOS("27.0")],
    products: [
        .executable(name: "PixelOnly", targets: ["PixelOnly"]),
        .library(name: "PixelOnlyCore", targets: ["PixelOnlyCore"]),
    ],
    targets: [
        // Everything that touches image bytes and the file system. No UI.
        .target(name: "PixelOnlyCore"),
        // The queue model and SwiftUI views. A library so the model is testable.
        .target(name: "PixelOnlyUI", dependencies: ["PixelOnlyCore"]),
        // The app entry point only. Packaged into PixelOnly.app by scripts/build-app.sh.
        .executableTarget(name: "PixelOnly", dependencies: ["PixelOnlyUI"]),
        .testTarget(name: "PixelOnlyCoreTests", dependencies: ["PixelOnlyCore"]),
        .testTarget(name: "PixelOnlyUITests", dependencies: ["PixelOnlyUI", "PixelOnlyCore"]),
    ]
)
