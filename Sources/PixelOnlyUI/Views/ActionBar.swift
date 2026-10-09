import AppKit
import SwiftUI

/// The bottom row: progress while running, otherwise list and Finder
/// buttons, and always the start button.
struct ActionBar: View {
    let queue: ScrubQueue

    var body: some View {
        HStack {
            if queue.isRunning {
                ProgressView(value: Double(queue.tally.completed), total: Double(max(queue.tally.total, 1)))
                    .frame(maxWidth: 220)
            } else {
                Button("Clear List", action: queue.clear)
                    .disabled(queue.items.isEmpty)
                if let folder = queue.outputDirectory, queue.hasSavedImages {
                    Button("Show in Finder") { NSWorkspace.shared.open(folder) }
                }
            }
            Spacer()
            Button(startButtonTitle) {
                Task { await queue.run() }
            }
            .buttonStyle(.borderedProminent)
            .keyboardShortcut(.defaultAction)
            .disabled(!queue.canStart)
        }
    }

    private var startButtonTitle: String {
        let count = queue.pendingCount
        return count > 0 ? "Clean & Save \(QueueMessages.count(count, "Image"))" : "Clean & Save"
    }
}
