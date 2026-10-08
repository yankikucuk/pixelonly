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
        // Everything that touches image bytes. No UI, fully unit tested.
        .target(name: "PixelOnlyCore"),
        // The SwiftUI desktop app. Packaged into PixelOnly.app by scripts/build-app.sh.
        .executableTarget(name: "PixelOnly", dependencies: ["PixelOnlyCore"]),
        .testTarget(name: "PixelOnlyCoreTests", dependencies: ["PixelOnlyCore"]),
    ]
)
