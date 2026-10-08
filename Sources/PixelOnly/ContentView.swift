import AppKit
import SwiftUI
import UniformTypeIdentifiers

/// The single window: drop zone, queue, output and watched folders, and the
/// start button.
struct ContentView: View {
    @Bindable var queue: ScrubQueue
    @State private var selection = Set<QueueItem.ID>()
    @State private var isDropTargeted = false

    var body: some View {
        VStack(spacing: 16) {
            dropZone
            if !queue.items.isEmpty {
                queueList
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
            actionRow
        }
        .padding(20)
        // The Dock icon shows how many images are waiting, which matters most
        // when the watched folder adds them while the window is in the background.
        .onChange(of: queue.pendingCount, initial: true) { _, count in
            NSApp.dockTile.badgeLabel = count > 0 ? String(count) : nil
        }
    }

    // MARK: - Sections

    private var dropZone: some View {
        VStack(spacing: 10) {
            Image(systemName: "photo.badge.checkmark")
                .font(.system(size: 34, weight: .light))
                .foregroundStyle(isDropTargeted ? Color.accentColor : .secondary)
            Text("Drop JPG, PNG or HEIC files or folders here")
                .font(.headline)
            Text("Every bit of EXIF, GPS, XMP, IPTC and other metadata is removed. Originals are never changed.")
                .font(.callout)
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
            Button("Choose Files…", action: chooseFiles)
                .disabled(queue.isRunning)
        }
        .padding(24)
        .frame(maxWidth: .infinity, minHeight: queue.items.isEmpty ? 260 : 170)
        .background(
            RoundedRectangle(cornerRadius: 14)
                .fill(isDropTargeted ? Color.accentColor.opacity(0.12) : Color.secondary.opacity(0.06))
        )
        .overlay(
            RoundedRectangle(cornerRadius: 14)
                .strokeBorder(isDropTargeted ? Color.accentColor : Color.secondary.opacity(0.4),
                              style: StrokeStyle(lineWidth: 1.5, dash: [6, 4]))
        )
        .dropDestination(for: URL.self) { urls, _ in
            guard !queue.isRunning else { return false }
            queue.add(urls)
            return true
        } isTargeted: { isDropTargeted = $0 }
    }

    private var queueList: some View {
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

    private var outputFolderRow: some View {
        HStack {
            Label("Save to", systemImage: "folder")
                .foregroundStyle(.secondary)
            if let folder = queue.outputDirectory {
                Text(folder.path(percentEncoded: false))
                    .lineLimit(1)
                    .truncationMode(.middle)
                    .help(folder.path(percentEncoded: false))
            } else {
                Text("No folder chosen")
                    .foregroundStyle(.tertiary)
            }
            Spacer()
            Button("Choose…", action: chooseOutputFolder)
                .disabled(queue.isRunning)
        }
    }

    private var watchedFolderRow: some View {
        VStack(alignment: .leading, spacing: 6) {
            watchedFolderPicker
            if let conflict = queue.watchConflict {
                Label(conflict, systemImage: "exclamationmark.triangle.fill")
                    .font(.callout)
                    .foregroundStyle(.orange)
            }
        }
    }

    private var watchedFolderPicker: some View {
        HStack {
            Label("Watch", systemImage: "eye")
                .foregroundStyle(.secondary)
                .help("New images that appear in this folder are added to the list automatically.")
            if let folder = queue.watchedFolder {
                Text(folder.path(percentEncoded: false))
                    .lineLimit(1)
                    .truncationMode(.middle)
                    .help(folder.path(percentEncoded: false))
            } else {
                Text("Off")
                    .foregroundStyle(.tertiary)
            }
            Spacer()
            if queue.watchedFolder != nil {
                Button("Stop Watching") { queue.watchedFolder = nil }
            }
            Button("Choose…", action: chooseWatchedFolder)
        }
    }

    private var actionRow: some View {
        HStack {
            if queue.isRunning {
                ProgressView(value: Double(queue.runCompleted), total: Double(max(queue.runTotal, 1)))
                    .frame(maxWidth: 220)
            } else {
                Button("Clear List", action: queue.clear)
                    .disabled(queue.items.isEmpty)
                if let folder = queue.outputDirectory, queue.hasSavedImages {
                    Button("Show in Finder") { NSWorkspace.shared.open(folder) }
                }
            }
            Spacer()
            Button(startButtonTitle, action: queue.start)
                .buttonStyle(.borderedProminent)
                .keyboardShortcut(.defaultAction)
                .disabled(!queue.canStart)
        }
    }

    private var startButtonTitle: String {
        let count = queue.pendingCount
        return count > 0 ? "Clean & Save \(count) Image\(count == 1 ? "" : "s")" : "Clean & Save"
    }

    // MARK: - Panels

    private func chooseFiles() {
        let panel = NSOpenPanel()
        panel.allowsMultipleSelection = true
        panel.canChooseDirectories = true
        panel.canChooseFiles = true
        panel.allowedContentTypes = [.jpeg, .png, .heic, .heif, .folder]
        panel.message = "Choose images, or folders that contain images."
        if panel.runModal() == .OK {
            queue.add(panel.urls)
        }
    }

    private func chooseWatchedFolder() {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.prompt = "Watch Folder"
        panel.message = "New JPG, PNG or HEIC images that appear in this folder are added to the list."
        if panel.runModal() == .OK, let folder = panel.url {
            queue.watchedFolder = folder
        }
    }

    private func chooseOutputFolder() {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.canCreateDirectories = true
        panel.prompt = "Use Folder"
        panel.message = "Clean images are saved here as IMG_0001, IMG_0002, …"
        if panel.runModal() == .OK, let folder = panel.url {
            queue.outputDirectory = folder
        }
    }
}

/// A queue row: source file name, what happened to it, and a remove button.
private struct QueueRow: View {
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
