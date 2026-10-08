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
/// The heavy work (decode, redraw, encode, write) runs off the main actor in
/// `process(_:into:report:)`; only status updates come back to the main actor.
@MainActor
@Observable
final class ScrubQueue {
    private static let outputFolderDefaultsKey = "outputFolderPath"
    private static let watchedFolderDefaultsKey = "watchedFolderPath"

    private(set) var items: [QueueItem] = []
    private(set) var isRunning = false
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
    var finishedCount: Int { items.count { $0.status != .pending && $0.status != .processing } }
    var canStart: Bool { !isRunning && pendingCount > 0 && outputDirectory != nil }

    init() {
        outputDirectory = Self.savedFolder(forKey: Self.outputFolderDefaultsKey)
        watchedFolder = Self.savedFolder(forKey: Self.watchedFolderDefaultsKey)
        // Assignments in init do not run `didSet`, so start watching here.
        restartWatcher()
    }

    /// Adds dropped or picked files and folders, ignoring duplicates.
    func add(_ urls: [URL]) {
        let collection = ImageCollector.collect(from: urls)
        let addedCount = append(collection.images)

        var parts = ["Added \(addedCount) image\(addedCount == 1 ? "" : "s")."]
        if collection.skippedCount > 0 {
            parts.append("Skipped \(collection.skippedCount) file\(collection.skippedCount == 1 ? "" : "s") that \(collection.skippedCount == 1 ? "is" : "are") not JPEG, PNG or HEIC.")
        }
        notice = parts.joined(separator: " ")
    }

    /// Adds images reported by the folder watcher.
    private func addFromWatchedFolder(_ urls: [URL]) {
        let addedCount = append(ImageCollector.collect(from: urls).images)
        guard addedCount > 0 else { return }
        notice = "Added \(addedCount) new image\(addedCount == 1 ? "" : "s") from the watched folder."
    }

    /// Appends images not already in the list; returns how many were new.
    private func append(_ images: [URL]) -> Int {
        let alreadyQueued = Set(items.map(\.sourceURL))
        let newImages = images.filter { !alreadyQueued.contains($0) }
        items.append(contentsOf: newImages.map { QueueItem(sourceURL: $0) })
        return newImages.count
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

    /// Cleans every pending image into the output folder, in list order.
    func start() {
        guard canStart, let outputDirectory else { return }
        let work = items.filter { $0.status == .pending }.map { (id: $0.id, url: $0.sourceURL) }
        isRunning = true
        notice = nil
        Task {
            let summary = await Self.process(work, into: outputDirectory) { id, status in
                self.update(id, to: status)
            }
            isRunning = false
            notice = summary
        }
    }

    // MARK: - Watching

    private func restartWatcher() {
        watcher?.stop()
        watcher = nil
        guard let watchedFolder else { return }
        let newWatcher = FolderWatcher(
            folder: watchedFolder,
            excluding: outputDirectory.map { [$0] } ?? []
        ) { [weak self] urls in
            Task { @MainActor in self?.addFromWatchedFolder(urls) }
        }
        newWatcher.start()
        watcher = newWatcher
    }

    private static func savedFolder(forKey key: String) -> URL? {
        guard let path = UserDefaults.standard.string(forKey: key),
              FileManager.default.fileExists(atPath: path) else { return nil }
        return URL(fileURLWithPath: path, isDirectory: true)
    }

    private func update(_ id: QueueItem.ID, to status: QueueItem.Status) {
        guard let index = items.firstIndex(where: { $0.id == id }) else { return }
        items[index].status = status
    }

    /// Runs on the cooperative pool so the window stays responsive.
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
                let accessed = item.url.startAccessingSecurityScopedResource()
                defer { if accessed { item.url.stopAccessingSecurityScopedResource() } }
                let destination = try Scrubber.cleanAndSave(item.url, namer: &namer)
                savedCount += 1
                await report(item.id, .saved(destination))
            } catch {
                failedCount += 1
                await report(item.id, .failed(error.localizedDescription))
            }
        }
        let failedPart = failedCount > 0 ? ", \(failedCount) failed" : ""
        return "Saved \(savedCount) clean image\(savedCount == 1 ? "" : "s")\(failedPart)."
    }
}
