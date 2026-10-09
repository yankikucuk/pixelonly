import Foundation
import Observation
import PixelOnlyCore

/// The app's state: queued images, the output and watched folders, and the
/// cleaning run.
///
/// Everything here runs on the main actor; file-system work (scanning dropped
/// folders, decoding, redrawing, encoding, writing) runs in `@concurrent`
/// helpers and only results come back. `add(_:)` and `run()` are `async` so
/// callers, including tests, can wait for them to finish.
@MainActor
@Observable
public final class ScrubQueue {
    private(set) var items: [QueueItem] = []
    private(set) var isRunning = false
    /// Progress of the current or last run.
    private(set) var tally = RunTally()
    /// Short message about the last add, removal or run, shown under the list.
    private(set) var notice: String?

    /// Where cleaned images are saved. Remembered between launches.
    var outputDirectory: URL? {
        didSet {
            preferences.outputFolder = outputDirectory
            // The output folder is excluded from watching, so restart with the new one.
            restartWatcher()
        }
    }

    /// Folder whose new images are added to the list automatically; `nil`
    /// means watching is off. Remembered between launches.
    var watchedFolder: URL? {
        didSet {
            preferences.watchedFolder = watchedFolder
            restartWatcher()
        }
    }

    @ObservationIgnored private let preferences: FolderPreferences
    @ObservationIgnored private var watcher: FolderWatcher?
    /// Items handed to the current run; watcher removals leave these alone.
    @ObservationIgnored private var runItemIDs = Set<QueueItem.ID>()

    /// Creates the queue, restores the remembered folders and starts
    /// watching if a watched folder was set.
    public init(preferences: FolderPreferences = FolderPreferences()) {
        self.preferences = preferences
        outputDirectory = preferences.outputFolder
        watchedFolder = preferences.watchedFolder
        // Assignments in init do not run `didSet`, so start watching here.
        restartWatcher()
    }

    isolated deinit {
        watcher?.stop()
    }

    // MARK: - Derived state

    var pendingCount: Int { items.count { $0.status == .pending } }
    var hasSavedImages: Bool { items.contains { $0.status.isSaved } }
    var canStart: Bool { !isRunning && pendingCount > 0 && outputDirectory != nil }

    /// Explains why watching cannot work with the chosen folders, if it can't.
    ///
    /// The output folder is excluded from watching so the app's own `IMG_`
    /// files never come back into the list. If the watched folder is the
    /// output folder or lies inside it, every new image would be ignored.
    var watchConflict: String? {
        guard let watchedFolder, let outputDirectory else { return nil }
        let isInsideOutput = watchedFolder.canonicalFileURL.isAtOrBelow(outputDirectory.canonicalFileURL)
        return isInsideOutput ? QueueMessages.watchConflict : nil
    }

    // MARK: - Editing the list

    /// Adds dropped or picked files and folders, ignoring duplicates.
    /// Folders are scanned off the main actor so large ones do not freeze
    /// the window.
    func add(_ urls: [URL]) async {
        let collection = await Self.collect(urls)
        let addedCount = append(collection.images, origin: .user)
        notice = QueueMessages.added(
            addedCount,
            duplicates: collection.images.count - addedCount,
            skipped: collection.skippedCount
        )
    }

    /// Removes rows. Ignored while a run is in progress.
    func remove(_ ids: Set<QueueItem.ID>) {
        guard !isRunning else { return }
        items.removeAll { ids.contains($0.id) }
    }

    /// Empties the list. Ignored while a run is in progress.
    func clear() {
        guard !isRunning else { return }
        items.removeAll()
        notice = nil
    }

    /// Appends images not already in the list; returns how many were new.
    private func append(_ images: [URL], origin: QueueItem.Origin) -> Int {
        var queuedPaths = Set(items.map(\.sourceURL.path))
        let newImages = images.filter { queuedPaths.insert($0.path).inserted }
        items.append(contentsOf: newImages.map { QueueItem(sourceURL: $0, origin: origin) })
        return newImages.count
    }

    // MARK: - Watched folder

    /// Applies one report from the folder watcher.
    func handle(_ change: FolderWatcher.Change) {
        switch change {
        case .imagesAppeared(let images):
            let addedCount = append(images, origin: .watchedFolder)
            if addedCount > 0 {
                notice = QueueMessages.addedFromWatchedFolder(addedCount)
            }
        case .itemsMayHaveDisappeared(let paths):
            removeVanishedImages(under: paths)
        }
    }

    /// Removes images the watcher added that have since been deleted or moved
    /// out of the watched folder.
    ///
    /// Only rows that have not been cleaned are removed: images the user
    /// added stay, and saved rows stay because their clean copy still exists.
    /// Rows in a running job are left to the job (see `update(_:to:)`). The
    /// file system is checked again because a path in a report may have been
    /// re-created since.
    private func removeVanishedImages(under paths: [URL]) {
        let vanishedIDs = Set(
            items.filter { item in
                item.origin == .watchedFolder
                    && item.status.isUncleaned
                    && !runItemIDs.contains(item.id)
                    && paths.contains { item.sourceURL.isAtOrBelow($0) }
                    && !FileManager.default.fileExists(atPath: item.sourceURL.path)
            }.map(\.id)
        )
        guard !vanishedIDs.isEmpty else { return }
        items.removeAll { vanishedIDs.contains($0.id) }
        notice = QueueMessages.removedVanished(vanishedIDs.count)
    }

    private func restartWatcher() {
        watcher?.stop()
        watcher = nil
        guard let watchedFolder else { return }
        let newWatcher = FolderWatcher(
            folder: watchedFolder,
            excluding: outputDirectory.map { [$0] } ?? []
        ) { [weak self] change in
            Task { @MainActor in self?.handle(change) }
        }
        newWatcher.start()
        watcher = newWatcher
    }

    // MARK: - Running

    /// Cleans every pending image into the output folder, in list order, and
    /// returns when the run is over. Does nothing if a run cannot start.
    func run() async {
        guard canStart, let outputDirectory else { return }
        let work = items.filter { $0.status == .pending }.map { WorkItem(id: $0.id, url: $0.sourceURL) }
        isRunning = true
        runItemIDs = Set(work.map(\.id))
        tally = RunTally(total: work.count)
        notice = nil

        let folderError = await Self.process(work, into: outputDirectory) { id, status in
            self.update(id, to: status)
        }

        isRunning = false
        runItemIDs.removeAll()
        notice = folderError ?? QueueMessages.runSummary(tally)
    }

    private func update(_ id: QueueItem.ID, to status: QueueItem.Status) {
        guard let index = items.firstIndex(where: { $0.id == id }) else { return }
        switch status {
        case .pending, .processing:
            items[index].status = status
        case .saved:
            items[index].status = status
            tally.saved += 1
        case .failed:
            // A watched-folder image deleted while waiting in this run is
            // dropped from the list rather than shown as an error.
            let item = items[index]
            if item.origin == .watchedFolder, !FileManager.default.fileExists(atPath: item.sourceURL.path) {
                items.remove(at: index)
                tally.vanished += 1
            } else {
                items[index].status = status
                tally.failed += 1
            }
        }
    }

    // MARK: - Background work

    private struct WorkItem: Sendable {
        let id: QueueItem.ID
        let url: URL
    }

    @concurrent
    private nonisolated static func collect(_ urls: [URL]) async -> ImageCollector.Collection {
        ImageCollector.collect(from: urls)
    }

    /// Cleans `work` in order, reporting each status change. Returns an error
    /// message only when the output folder cannot be read; per-image failures
    /// are reported as statuses.
    @concurrent
    private nonisolated static func process(
        _ work: [WorkItem],
        into outputDirectory: URL,
        report: @escaping @MainActor (QueueItem.ID, QueueItem.Status) -> Void
    ) async -> String? {
        var namer: SequentialNamer
        do {
            namer = try SequentialNamer(outputDirectory: outputDirectory)
        } catch {
            return QueueMessages.outputFolderUnreadable(error)
        }
        for item in work {
            await report(item.id, .processing)
            do {
                let destination = try Scrubber.cleanAndSave(item.url, namer: &namer)
                await report(item.id, .saved(destination))
            } catch {
                await report(item.id, .failed(error.localizedDescription))
            }
        }
        return nil
    }
}
