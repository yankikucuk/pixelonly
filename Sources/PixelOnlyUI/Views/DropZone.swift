import SwiftUI

/// The dashed area images and folders are dropped onto, with a button that
/// opens the file picker instead.
struct DropZone: View {
    let queue: ScrubQueue
    @State private var isTargeted = false

    var body: some View {
        VStack(spacing: 10) {
            Image(systemName: "photo.badge.checkmark")
                .font(.system(size: 34, weight: .light))
                .foregroundStyle(isTargeted ? Color.accentColor : .secondary)
            Text("Drop JPG, PNG or HEIC files or folders here")
                .font(.headline)
            Text("Every bit of EXIF, GPS, XMP, IPTC and other metadata is removed. Originals are never changed.")
                .font(.callout)
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
            Button("Choose Files…") {
                let urls = FolderPanels.chooseImages()
                if !urls.isEmpty {
                    Task { await queue.add(urls) }
                }
            }
            .disabled(queue.isRunning)
        }
        .padding(24)
        .frame(maxWidth: .infinity, minHeight: queue.items.isEmpty ? 260 : 170)
        .background(
            RoundedRectangle(cornerRadius: 14)
                .fill(isTargeted ? Color.accentColor.opacity(0.12) : Color.secondary.opacity(0.06))
        )
        .overlay(
            RoundedRectangle(cornerRadius: 14)
                .strokeBorder(
                    isTargeted ? Color.accentColor : Color.secondary.opacity(0.4),
                    style: StrokeStyle(lineWidth: 1.5, dash: [6, 4])
                )
        )
        .dropDestination(for: URL.self) { urls, _ in
            guard !queue.isRunning else { return false }
            Task { await queue.add(urls) }
            return true
        } isTargeted: {
            isTargeted = $0
        }
    }
}
