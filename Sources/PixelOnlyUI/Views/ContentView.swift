import AppKit
import SwiftUI

/// The single window: drop zone, queue, output and watched folders, and the
/// start button.
public struct ContentView: View {
    @Bindable var queue: ScrubQueue

    /// Creates the window content for `queue`.
    public init(queue: ScrubQueue) {
        self.queue = queue
    }

    /// The window layout, top to bottom.
    public var body: some View {
        VStack(spacing: 16) {
            DropZone(queue: queue)
            if !queue.items.isEmpty {
                QueueList(queue: queue)
            }
            if let notice = queue.notice {
                Text(notice)
                    .font(.callout)
                    .foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
            Divider()
            outputFolderRow
            watchedFolderRow
            ActionBar(queue: queue)
        }
        .padding(20)
        // The Dock icon shows how many images are waiting, which matters most
        // when the watched folder adds them while the window is in the background.
        .onChange(of: queue.pendingCount, initial: true) { _, count in
            NSApp.dockTile.badgeLabel = count > 0 ? String(count) : nil
        }
    }

    private var outputFolderRow: some View {
        FolderRow(
            title: "Save to", systemImage: "folder", folder: queue.outputDirectory, placeholder: "No folder chosen"
        ) {
            Button("Choose…") {
                if let folder = FolderPanels.chooseOutputFolder() {
                    queue.outputDirectory = folder
                }
            }
            .disabled(queue.isRunning)
        }
    }

    private var watchedFolderRow: some View {
        VStack(alignment: .leading, spacing: 6) {
            FolderRow(title: "Watch", systemImage: "eye", folder: queue.watchedFolder, placeholder: "Off") {
                if queue.watchedFolder != nil {
                    Button("Stop Watching") { queue.watchedFolder = nil }
                }
                Button("Choose…") {
                    if let folder = FolderPanels.chooseWatchedFolder() {
                        queue.watchedFolder = folder
                    }
                }
            }
            .help("New images that appear in this folder are added to the list automatically.")
            if let conflict = queue.watchConflict {
                Label(conflict, systemImage: "exclamationmark.triangle.fill")
                    .font(.callout)
                    .foregroundStyle(.orange)
            }
        }
    }
}
