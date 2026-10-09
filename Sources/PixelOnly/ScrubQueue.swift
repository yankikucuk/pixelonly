import Foundation
import Observation
import PixelOnlyCore

/// One image waiting in, or already through, the cleaning queue.
struct QueueItem: Identifiable, Equatable {
    enum Status: Equatable, Sendable {
        case pending
        case processing
        case saved(URL)
        case failed(String)
    }

    /// How the image got into the list.
    enum Origin: Equatable, Sendable {
        /// Dropped onto the window or picked in the open panel.
        case user
        /// Reported by the folder watcher.
        case watchedFolder
    }

    let id = UUID()
    let sourceURL: URL
    let origin: Origin
    var status: Status = .pending
}

/// UI state: the queued images, the output and watched folders, and the
/// running job.
///
/// File-system work (scanning dropped folders, decoding, redrawing, encoding,
/// writing) runs off the main actor in `@concurrent` helpers; only results and
/// status updates come back to the main actor.
@MainActor
@Observable
final class ScrubQueue {
    private static let outputFolderDefaultsKey = "outputFolderPath"
    private static let watchedFolderDefaultsKey = "watchedFolderPath"

    private(set) var items: [QueueItem] = []
    private(set) var isRunning = false
    /// Number of images in the current run, and how many of them are done.
    private(set) var runTotal = 0
    private(set) var runCompleted = 0
    /// Outcome counts of the current run, for the summary message.
    @ObservationIgnored private var runSaved = 0
    @ObservationIgnored private var runFailed = 0
    @ObservationIgnored private var runVanished = 0
    /// Items handed to the current run; the watcher leaves these alone.
    @ObservationIgnored private var runItemIDs = Set<QueueItem.ID>()
    /// Short message about the last add or run, shown under the list.
    private(set) var notice: String?

    /// Remembered between launches.
    var outputDirectory: URL? {
        didSet {
            UserDefaults.standard.set(outputDirectory?.path, forKey: Self.outputFolderDefaultsKey)
            // The output folder is excluded from watching, so restart with the new one.
            restartWatcher()
        }
    }

    /// Folder whose new images are added to the list automatically.
    /// Remembered between launches; `nil` means watching is off.
    var watchedFolder: URL? {
        didSet {
            UserDefaults.standard.set(watchedFolder?.path, forKey: Self.watchedFolderDefaultsKey)
            restartWatcher()
        }
    }

    @ObservationIgnored private var watcher: FolderWatcher?

    var pendingCount: Int { items.count { $0.status == .pending } }
    var hasSavedImages: Bool {
        items.contains { if case .saved = $0.status { true } else { false } }
    }
    var canStart: Bool { !isRunning && pendingCount > 0 && outputDirectory != nil }

    /// Explains why watching cannot work with the chosen folders, if it can't.
    ///
    /// The output folder is excluded from watching so the app's own `IMG_`
    /// files never come back into the list. If the watched folder is the
    /// output folder or lies inside it, every new image would be ignored.
    var watchConflict: String? {
        guard let watchedFolder, let outputDirectory else { return nil }
        let watchedPath = watchedFolder.resolvingSymlinksInPath().path
        let outputPath = outputDirectory.resolvingSymlinksInPath().path
        guard watchedPath == outputPath || watchedPath.hasPrefix(outputPath + "/") else { return nil }
        return "The watched folder is the output folder or inside it, so nothing new will be added. Choose a different folder for one of them."
    }

    init() {
        outputDirectory = Self.savedFolder(forKey: Self.outputFolderDefaultsKey)
        watchedFolder = Self.savedFolder(forKey: Self.watchedFolderDefaultsKey)
        // Assignments in init do not run `didSet`, so start watching here.
        restartWatcher()
    }

    // MARK: - Editing the list

    /// Adds dropped or picked files and folders, ignoring duplicates.
    /// Folders are scanned in the background so large ones do not freeze the window.
    func add(_ urls: [URL]) {
        Task {
            let collection = await Self.collect(urls)
            let addedCount = append(collection.images, origin: .user)
            notice = Self.addNotice(added: addedCount,
                                    duplicates: collection.images.count - addedCount,
                                    skipped: collection.skippedCount)
        }
    }

    func remove(_ ids: Set<QueueItem.ID>) {
        guard !isRunning else { return }
        items.removeAll { ids.contains($0.id) }
    }

    func clear() {
        guard !isRunning else { return }
        items.removeAll()
        notice = nil
    }

    /// Adds images reported by the folder watcher, which has already checked
    /// that they are JPEG, PNG or HEIC.
    private func addFromWatchedFolder(_ images: [URL]) {
        let addedCount = append(images, origin: .watchedFolder)
        guard addedCount > 0 else { return }
        notice = "Added \(Self.count(addedCount, "new image")) from the watched folder."
    }

    /// Removes images the watcher added that have since been deleted or moved
    /// out of the watched folder.
    ///
    /// Only rows that have not been cleaned are removed: images the user
    /// added stay, and saved rows stay because their clean copy still exists.
    /// Rows in a running job are left to the job (see `update(_:to:)`).
    private func removeVanishedImages(under paths: [URL]) {
        let vanishedIDs = items.filter { item in
            item.origin == .watchedFolder
                && (item.status == .pending || Self.isFailed(item.status))
                && !runItemIDs.contains(item.id)
                && paths.contains { FolderWatcher.url(item.sourceURL, isAtOrBelow: $0) }
                && !FileManager.default.fileExists(atPath: item.sourceURL.path)
        }.map(\.id)
        guard !vanishedIDs.isEmpty else { return }
        items.removeAll { vanishedIDs.contains($0.id) }
        notice = "Removed \(Self.count(vanishedIDs.count, "image")) deleted or moved out of the watched folder."
    }

    /// Appends images not already in the list; returns how many were new.
    private func append(_ images: [URL], origin: QueueItem.Origin) -> Int {
        let alreadyQueued = Set(items.map(\.sourceURL))
        let newImages = images.filter { !alreadyQueued.contains($0) }
        items.append(contentsOf: newImages.map { QueueItem(sourceURL: $0, origin: origin) })
        return newImages.count
    }

    // MARK: - Running

    /// Cleans every pending image into the output folder, in list order.
    func start() {
        guard canStart, let outputDirectory else { return }
        let work = items.filter { $0.status == .pending }.map { (id: $0.id, url: $0.sourceURL) }
        isRunning = true
        runItemIDs = Set(work.map(\.id))
        runTotal = work.count
        (runCompleted, runSaved, runFailed, runVanished) = (0, 0, 0, 0)
        notice = nil
        Task {
            let folderError = await Self.process(work, into: outputDirectory) { id, status in
                self.update(id, to: status)
            }
            isRunning = false
            runItemIDs.removeAll()
            notice = folderError ?? runSummary()
        }
    }

    private func update(_ id: QueueItem.ID, to status: QueueItem.Status) {
        guard let index = items.firstIndex(where: { $0.id == id }) else { return }
        switch status {
        case .pending, .processing:
            items[index].status = status
        case .saved:
            items[index].status = status
            runCompleted += 1
            runSaved += 1
        case .failed:
            runCompleted += 1
            // A watched-folder image deleted while waiting in this run is
            // dropped from the list rather than shown as an error.
            if items[index].origin == .watchedFolder,
               !FileManager.default.fileExists(atPath: items[index].sourceURL.path) {
                items.remove(at: index)
                runVanished += 1
            } else {
                items[index].status = status
                runFailed += 1
            }
        }
    }

    private func runSummary() -> String {
        var summary = "Saved \(Self.count(runSaved, "clean image"))"
        if runFailed > 0 {
            summary += ", \(runFailed) failed"
        }
        if runVanished > 0 {
            summary += ", \(runVanished) removed because \(runVanished == 1 ? "it was" : "they were") deleted from the watched folder"
        }
        return summary + "."
    }

    // MARK: - Watching

    private func restartWatcher() {
        watcher?.stop()
        watcher = nil
        guard let watchedFolder else { return }
        let newWatcher = FolderWatcher(
            folder: watchedFolder,
            excluding: outputDirectory.map { [$0] } ?? []
        ) { [weak self] change in
            Task { @MainActor in
                switch change {
                case .imagesAppeared(let images): self?.addFromWatchedFolder(images)
                case .itemsMayHaveDisappeared(let paths): self?.removeVanishedImages(under: paths)
                }
            }
        }
        newWatcher.start()
        watcher = newWatcher
    }

    private static func savedFolder(forKey key: String) -> URL? {
        guard let path = UserDefaults.standard.string(forKey: key),
              FileManager.default.fileExists(atPath: path) else { return nil }
        return URL(fileURLWithPath: path, isDirectory: true)
    }

    // MARK: - Background work

    @concurrent
    private nonisolated static func collect(_ urls: [URL]) async -> ImageCollector.Collection {
        ImageCollector.collect(from: urls)
    }

    /// Cleans `work` in order, off the main actor, reporting each status
    /// change. Returns an error message only when the output folder cannot be
    /// read; per-image failures are reported as statuses.
    @concurrent
    private nonisolated static func process(
        _ work: [(id: UUID, url: URL)],
        into outputDirectory: URL,
        report: @escaping @MainActor (UUID, QueueItem.Status) -> Void
    ) async -> String? {
        var namer: SequentialNamer
        do {
            namer = try SequentialNamer(outputDirectory: outputDirectory)
        } catch {
            return "Cannot read the output folder: \(error.localizedDescription)"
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

    // MARK: - Messages

    private nonisolated static func addNotice(added: Int, duplicates: Int, skipped: Int) -> String {
        var parts = ["Added \(count(added, "image"))."]
        if duplicates > 0 {
            parts.append("\(count(duplicates, "image")) already in the list.")
        }
        if skipped > 0 {
            parts.append("Skipped \(count(skipped, "file")) that \(skipped == 1 ? "is" : "are") not JPEG, PNG or HEIC.")
        }
        return parts.joined(separator: " ")
    }

    private nonisolated static func isFailed(_ status: QueueItem.Status) -> Bool {
        if case .failed = status { true } else { false }
    }

    /// "1 image", "3 images".
    private nonisolated static func count(_ number: Int, _ noun: String) -> String {
        "\(number) \(noun)\(number == 1 ? "" : "s")"
    }
}
