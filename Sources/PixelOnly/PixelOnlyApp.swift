import SwiftUI

/// PixelOnly: drop JPEG, PNG or HEIC images in, get copies that hold nothing
/// but pixels, named IMG_0001, IMG_0002, … in a folder of your choice.
@main
struct PixelOnlyApp: App {
    @State private var queue = ScrubQueue()

    var body: some Scene {
        Window("PixelOnly", id: "main") {
            ContentView(queue: queue)
                .frame(minWidth: 520, minHeight: 480)
        }
        .defaultSize(width: 600, height: 560)
        .windowResizability(.contentMinSize)
    }
}
