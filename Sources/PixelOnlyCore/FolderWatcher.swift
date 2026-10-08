import CoreServices
import Foundation

/// Watches a folder (and its subfolders) and reports images that appear in it.
///
/// Uses FSEvents file-level events. A file is reported only once its size has
/// stopped changing between two checks, so an image that is still being
/// copied or downloaded is not picked up half-written. Only files whose bytes
/// are JPEG, PNG or HEIC are reported; hidden files and anything inside the
/// excluded folders (typically the output folder) are ignored.
///
/// The watcher keeps itself alive while running; call `stop()` to end it.
public final class FolderWatcher: @unchecked Sendable {
    // @unchecked: every mutable property below is only touched on `queue`,
    // which is also the queue FSEvents delivers callbacks on.

    /// How long a file's size must stay unchanged before it is reported.
    public static let settleInterval: TimeInterval = 1.0

    public let folder: URL
    private let watchedPath: String
    private let excludedPaths: [String]
    private let onNewImages: @Sendable ([URL]) -> Void
    private let queue = DispatchQueue(label: "PixelOnly.FolderWatcher")

    private var stream: FSEventStreamRef?
    /// When watching began. Files whose inode last changed before this were
    /// already in the folder; FSEvents can still deliver their creation event
    /// late, so they are filtered by time as well.
    private var startTime = timespec()
    /// Files seen in events that have not been reported yet, by path.
    private var settlingFiles: [String: SettlingFile] = [:]
    private var isCheckScheduled = false

    /// - Parameters:
    ///   - folder: The folder to watch, recursively.
    ///   - excluding: Folders whose contents must never be reported.
    ///   - onNewImages: Called on a background queue with newly settled images.
    public init(folder: URL, excluding: [URL] = [], onNewImages: @escaping @Sendable ([URL]) -> Void) {
        self.folder = folder
        watchedPath = Self.canonicalPath(of: folder)
        excludedPaths = excluding.map(Self.canonicalPath(of:))
        self.onNewImages = onNewImages
    }

    /// Starts watching. Only changes made from now on are reported; images
    /// already in the folder are left alone.
    public func start() {
        queue.sync {
            guard stream == nil else { return }
            clock_gettime(CLOCK_REALTIME, &startTime)
            var context = FSEventStreamContext(
                version: 0,
                // Retained here, released in `stop()`, so callbacks never
                // reach a deallocated watcher.
                info: Unmanaged.passRetained(self).toOpaque(),
                retain: nil, release: nil, copyDescription: nil
            )
            let flags = kFSEventStreamCreateFlagUseCFTypes | kFSEventStreamCreateFlagFileEvents
                | kFSEventStreamCreateFlagNoDefer
            guard let newStream = FSEventStreamCreate(
                kCFAllocatorDefault, Self.eventCallback, &context, [watchedPath] as CFArray,
                FSEventStreamEventId(kFSEventStreamEventIdSinceNow), 0.3, FSEventStreamCreateFlags(flags)
            ) else {
                Unmanaged.passUnretained(self).release()
                return
            }
            FSEventStreamSetDispatchQueue(newStream, queue)
            FSEventStreamStart(newStream)
            stream = newStream
        }
    }

    /// Stops watching. Files still settling are dropped.
    public func stop() {
        queue.sync {
            guard let stream else { return }
            FSEventStreamStop(stream)
            FSEventStreamInvalidate(stream)
            FSEventStreamRelease(stream)
            self.stream = nil
            settlingFiles.removeAll()
            Unmanaged.passUnretained(self).release()
        }
    }

    // MARK: - Events

    private static let eventCallback: FSEventStreamCallback = { _, info, eventCount, paths, flags, _ in
        guard let info else { return }
        let watcher = Unmanaged<FolderWatcher>.fromOpaque(info).takeUnretainedValue()
        let eventPaths = Unmanaged<CFArray>.fromOpaque(paths).takeUnretainedValue() as? [String] ?? []
        let eventFlags = Array(UnsafeBufferPointer(start: flags, count: eventCount))
        watcher.handle(paths: eventPaths, flags: eventFlags)
    }

    /// Runs on `queue`.
    private func handle(paths: [String], flags: [FSEventStreamEventFlags]) {
        let interestingChanges = FSEventStreamEventFlags(
            kFSEventStreamEventFlagItemCreated | kFSEventStreamEventFlagItemRenamed
                | kFSEventStreamEventFlagItemModified
        )
        for (path, flag) in zip(paths, flags) {
            let isFile = flag & FSEventStreamEventFlags(kFSEventStreamEventFlagItemIsFile) != 0
            guard isFile, flag & interestingChanges != 0, shouldConsider(path) else { continue }
            // Every change to the file restarts its settling.
            settlingFiles[path] = SettlingFile()
        }
        scheduleCheckIfNeeded()
    }

    private func shouldConsider(_ path: String) -> Bool {
        let relativeComponents = path.dropFirst(watchedPath.count).split(separator: "/")
        if relativeComponents.contains(where: { $0.hasPrefix(".") }) {
            return false
        }
        return !excludedPaths.contains { path == $0 || path.hasPrefix($0 + "/") }
    }

    private func scheduleCheckIfNeeded() {
        guard !isCheckScheduled, !settlingFiles.isEmpty else { return }
        isCheckScheduled = true
        queue.asyncAfter(deadline: .now() + Self.settleInterval) { [weak self] in
            self?.checkSettlingFiles()
        }
    }

    /// Reports files whose size matched the previous check; keeps the others
    /// waiting. Runs on `queue`.
    private func checkSettlingFiles() {
        isCheckScheduled = false
        guard stream != nil else { return }
        var settled: [URL] = []
        for (path, file) in settlingFiles {
            guard let status = Self.fileStatus(atPath: path), Self.isAfter(status.st_ctimespec, startTime) else {
                settlingFiles[path] = nil // Deleted, moved away, or there before watching began.
                continue
            }
            let currentSize = Int(status.st_size)
            guard currentSize > 0, file.lastSeenSize == currentSize else {
                settlingFiles[path] = SettlingFile(lastSeenSize: currentSize)
                continue
            }
            settlingFiles[path] = nil
            let url = URL(fileURLWithPath: path)
            if (try? ImageFormat.detect(at: url)) != nil {
                settled.append(url)
            }
        }
        if !settled.isEmpty {
            onNewImages(settled.sorted { $0.path.localizedStandardCompare($1.path) == .orderedAscending })
        }
        scheduleCheckIfNeeded()
    }

    /// A file waiting for its size to stop changing.
    private struct SettlingFile {
        /// Size at the previous check; `nil` before the first check.
        var lastSeenSize: Int?
    }

    // MARK: - Paths

    /// `stat` of a regular file, or `nil` for anything else. The inode change
    /// time (`st_ctimespec`) is used rather than the modification date because
    /// Finder keeps the original modification date when copying, but every
    /// newly written or moved-in file gets a fresh change time.
    private static func fileStatus(atPath path: String) -> stat? {
        var status = stat()
        guard lstat(path, &status) == 0, status.st_mode & S_IFMT == S_IFREG else { return nil }
        return status
    }

    private static func isAfter(_ time: timespec, _ reference: timespec) -> Bool {
        (time.tv_sec, time.tv_nsec) > (reference.tv_sec, reference.tv_nsec)
    }

    /// The real path, as FSEvents reports it (`/var` becomes `/private/var`).
    /// `URL.resolvingSymlinksInPath()` is not used because it strips
    /// `/private` again.
    static func canonicalPath(of url: URL) -> String {
        guard let resolved = realpath(url.path, nil) else {
            return url.standardizedFileURL.path
        }
        defer { free(resolved) }
        return String(cString: resolved)
    }
}
