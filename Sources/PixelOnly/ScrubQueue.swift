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

    let id = UUID()
    let sourceURL: URL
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
            let addedCount = append(collection.images)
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
        let addedCount = append(images)
        guard addedCount > 0 else { return }
        notice = "Added \(Self.count(addedCount, "new image")) from the watched folder."
    }

    /// Appends images not already in the list; returns how many were new.
    private func append(_ images: [URL]) -> Int {
        let alreadyQueued = Set(items.map(\.sourceURL))
        let newImages = images.filter { !alreadyQueued.contains($0) }
        items.append(contentsOf: newImages.map { QueueItem(sourceURL: $0) })
        return newImages.count
    }

    // MARK: - Running

    /// Cleans every pending image into the output folder, in list order.
    func start() {
        guard canStart, let outputDirectory else { return }
        let work = items.filter { $0.status == .pending }.map { (id: $0.id, url: $0.sourceURL) }
        isRunning = true
        runTotal = work.count
        runCompleted = 0
        notice = nil
        Task {
            let summary = await Self.process(work, into: outputDirectory) { id, status in
                self.update(id, to: status)
            }
            isRunning = false
            notice = summary
        }
    }

    private func update(_ id: QueueItem.ID, to status: QueueItem.Status) {
        guard let index = items.firstIndex(where: { $0.id == id }) else { return }
        items[index].status = status
        if case .saved = status { runCompleted += 1 }
        if case .failed = status { runCompleted += 1 }
    }

    // MARK: - Watching

    private func restartWatcher() {
        watcher?.stop()
        watcher = nil
        guard let watchedFolder else { return }
        let newWatcher = FolderWatcher(
            folder: watchedFolder,
            excluding: outputDirectory.map { [$0] } ?? []
        ) { [weak self] images in
            Task { @MainActor in self?.addFromWatchedFolder(images) }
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

    @concurrent
    private nonisolated static func process(
        _ work: [(id: UUID, url: URL)],
        into outputDirectory: URL,
        report: @escaping @MainActor (UUID, QueueItem.Status) -> Void
    ) async -> String {
        var namer: SequentialNamer
        do {
            namer = try SequentialNamer(outputDirectory: outputDirectory)
        } catch {
            return "Cannot read the output folder: \(error.localizedDescription)"
        }
        var savedCount = 0
        var failedCount = 0
        for item in work {
            await report(item.id, .processing)
            do {
                let destination = try Scrubber.cleanAndSave(item.url, namer: &namer)
                savedCount += 1
                await report(item.id, .saved(destination))
            } catch {
                failedCount += 1
                await report(item.id, .failed(error.localizedDescription))
            }
        }
        let failedPart = failedCount > 0 ? ", \(failedCount) failed" : ""
        return "Saved \(count(savedCount, "clean image"))\(failedPart)."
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

    /// "1 image", "3 images".
    private nonisolated static func count(_ number: Int, _ noun: String) -> String {
        "\(number) \(noun)\(number == 1 ? "" : "s")"
    }
}
