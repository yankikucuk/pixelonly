import SwiftUI

/// The queued images. Rows can be removed with their × button, the Delete
/// key or the context menu, except while a run is in progress.
struct QueueList: View {
    let queue: ScrubQueue
    @State private var selection = Set<QueueItem.ID>()

    var body: some View {
        List(queue.items, selection: $selection) { item in
            QueueRow(item: item, canRemove: !queue.isRunning) {
                queue.remove([item.id])
            }
        }
        .listStyle(.bordered(alternatesRowBackgrounds: true))
        .onDeleteCommand { queue.remove(selection) }
        .contextMenu(forSelectionType: QueueItem.ID.self) { ids in
            Button("Remove from List") { queue.remove(ids) }
                .disabled(queue.isRunning)
        }
    }
}

/// A queue row: source file name, what happened to it, and a remove button.
struct QueueRow: View {
    let item: QueueItem
    let canRemove: Bool
    let onRemove: () -> Void

    var body: some View {
        HStack(spacing: 10) {
            statusIcon
                .frame(width: 18)
            Text(item.sourceURL.lastPathComponent)
                .lineLimit(1)
                .truncationMode(.middle)
                .help(item.sourceURL.path(percentEncoded: false))
            Spacer()
            statusText
            Button(action: onRemove) {
                Image(systemName: "xmark.circle.fill")
                    .foregroundStyle(.tertiary)
            }
            .buttonStyle(.borderless)
            .help("Remove from list")
            .disabled(!canRemove)
        }
    }

    @ViewBuilder private var statusIcon: some View {
        switch item.status {
        case .pending:
            Image(systemName: "circle").foregroundStyle(.tertiary)
        case .processing:
            ProgressView().controlSize(.small)
        case .saved:
            Image(systemName: "checkmark.circle.fill").foregroundStyle(.green)
        case .failed:
            Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(.orange)
        }
    }

    @ViewBuilder private var statusText: some View {
        switch item.status {
        case .pending, .processing:
            EmptyView()
        case .saved(let destination):
            Text("→ \(destination.lastPathComponent)")
                .foregroundStyle(.secondary)
                .monospacedDigit()
        case .failed(let reason):
            Text(reason)
                .foregroundStyle(.orange)
                .lineLimit(1)
                .help(reason)
        }
    }
}
