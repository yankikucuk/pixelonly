import CoreServices
import Foundation

/// Watches a folder (and its subfolders) and reports images that appear in it
/// and files or folders that disappear from it.
///
/// Uses FSEvents file-level events. A file is reported only once its size has
/// stopped changing between two checks, so an image that is still being
/// copied or downloaded is not picked up half-written. Only files whose bytes
/// are JPEG, PNG or HEIC are reported; hidden files and anything inside the
/// excluded folders (typically the output folder) are ignored.
///
/// "New" means the file's inode changed after watching began, which covers
/// saving, copying, downloading and moving a file in. A whole folder moved in
/// is the exception: FSEvents reports only the folder, and its files keep
/// their old change times, so the images inside a folder that was not there
/// when watching began are reported on the folder's behalf. Folders that were
/// there from the start are remembered by identity, so merely renaming one
/// reports nothing. Renaming or editing a single image does count as new.
///
/// Disappearances (deleted, moved away, moved to the Trash) are reported
/// right away, without settling, as paths that may no longer exist. A folder
/// path stands for everything that was below it.
///
/// The watcher keeps itself alive while running; call `stop()` to end it.
public final class FolderWatcher: @unchecked Sendable {
    // @unchecked: every mutable property below is only touched on `queue`,
    // which is also the queue FSEvents delivers callbacks on.

    /// How long a file's size must stay unchanged before it is reported.
    public static let settleInterval: TimeInterval = 1.0

    /// What the watcher reports.
    public enum Change: Sendable, Equatable {
        /// New images that have finished arriving.
        case imagesAppeared([URL])
        /// Files or folders that may no longer exist. Receivers should check
        /// whether what they track at or below these paths is still there:
        /// FSEvents can merge a deletion with a re-creation, and after lost
        /// events only the enclosing folder is known.
        case itemsMayHaveDisappeared([URL])
    }

    /// The folder being watched, as passed to `init`.
    public let folder: URL
    private let watchedPath: String
    private let excludedPaths: [String]
    private let onChange: @Sendable (Change) -> Void
    private let queue = DispatchQueue(label: "PixelOnly.FolderWatcher")

    private var stream: FSEventStreamRef?
    /// When watching began. Files whose inode last changed before this were
    /// already in the folder; FSEvents can still deliver their creation event
    /// late, so they are filtered by time as well.
    private var startTime = timespec()
    /// Files seen in events that have not been reported yet, by path.
    private var settlingFiles: [String: SettlingFile] = [:]
    /// Folders inside the watched folder that are already accounted for:
    /// those present when watching began and those handled since.
    private var knownFolders = Set<FileIdentity>()
    private var isCheckScheduled = false

    /// - Parameters:
    ///   - folder: The folder to watch, recursively.
    ///   - excluding: Folders whose contents must never be reported.
    ///   - onChange: Called on a background queue for every change.
    public init(folder: URL, excluding: [URL] = [], onChange: @escaping @Sendable (Change) -> Void) {
        self.folder = folder
        watchedPath = folder.canonicalFileURL.path
        excludedPaths = excluding.map(\.canonicalFileURL.path)
        self.onChange = onChange
    }

    /// Starts watching. Only changes made from now on are reported; images
    /// already in the folder are left alone.
    ///
    /// Must not be called from inside `onChange`, which runs on the watcher's
    /// own queue; hop to another queue or actor first.
    public func start() {
        dispatchPrecondition(condition: .notOnQueue(queue))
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
            let flags =
                kFSEventStreamCreateFlagUseCFTypes | kFSEventStreamCreateFlagFileEvents
                | kFSEventStreamCreateFlagNoDefer
            guard
                let newStream = FSEventStreamCreate(
                    kCFAllocatorDefault, Self.eventCallback, &context, [watchedPath] as CFArray,
                    FSEventStreamEventId(kFSEventStreamEventIdSinceNow), 0.3, FSEventStreamCreateFlags(flags)
                )
            else {
                Unmanaged.passUnretained(self).release()
                return
            }
            FSEventStreamSetDispatchQueue(newStream, queue)
            // Queued before the stream starts, so it runs before any event.
            queue.async { self.rememberExistingFolders() }
            FSEventStreamStart(newStream)
            stream = newStream
        }
    }

    /// Stops watching. Files still settling are dropped. Same calling rule
    /// as `start()`.
    public func stop() {
        dispatchPrecondition(condition: .notOnQueue(queue))
        queue.sync {
            guard let stream else { return }
            FSEventStreamStop(stream)
            FSEventStreamInvalidate(stream)
            FSEventStreamRelease(stream)
            self.stream = nil
            settlingFiles.removeAll()
            knownFolders.removeAll()
            Unmanaged.passUnretained(self).release()
        }
    }

    /// How many files are waiting for their size to settle. For tests.
    var settlingFileCount: Int {
        dispatchPrecondition(condition: .notOnQueue(queue))
        return queue.sync { settlingFiles.count }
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
        let lostEvents = FSEventStreamEventFlags(
            kFSEventStreamEventFlagMustScanSubDirs | kFSEventStreamEventFlagUserDropped
                | kFSEventStreamEventFlagKernelDropped
        )
        let removals = FSEventStreamEventFlags(
            kFSEventStreamEventFlagItemRemoved | kFSEventStreamEventFlagItemRenamed
        )
        var disappeared: [URL] = []
        for (reportedPath, flag) in zip(paths, flags) {
            let path =
                reportedPath.count > 1 && reportedPath.hasSuffix("/") ? String(reportedPath.dropLast()) : reportedPath
            let isWatchedFolder = path == watchedPath
            guard isWatchedFolder || shouldConsider(path) else { continue }
            if flag & lostEvents != 0 {
                // FSEvents could not keep up and lists only the folder to
                // rescan. The change-time check still filters old files.
                enqueueFiles(inside: path, vouchedNewByFolder: false)
                disappeared.append(URL(fileURLWithPath: path))
            } else if isWatchedFolder {
                continue  // Changes to the folder itself carry nothing to report.
            } else if flag & removals != 0, Self.status(atPath: path) == nil {
                // Deleted, or the old name of something renamed or moved away
                // (moving to the Trash is a rename too).
                disappeared.append(URL(fileURLWithPath: path))
            } else if flag & interestingChanges == 0 {
                continue
            } else if flag & FSEventStreamEventFlags(kFSEventStreamEventFlagItemIsFile) != 0 {
                // Every change to the file restarts its settling.
                settlingFiles[path] = SettlingFile()
            } else if flag & FSEventStreamEventFlags(kFSEventStreamEventFlagItemIsDir) != 0 {
                handleFolderEvent(at: path)
            }
        }
        if !disappeared.isEmpty {
            onChange(.itemsMayHaveDisappeared(disappeared))
        }
        scheduleCheckIfNeeded()
    }

    /// A folder was created, renamed or moved in. Only a folder that appeared
    /// after watching began has its images reported; see the type comment.
    private func handleFolderEvent(at path: String) {
        guard let status = Self.status(atPath: path), Self.isDirectory(status),
            Self.isAfter(status.st_ctimespec, startTime),
            !knownFolders.contains(FileIdentity(status))
        else { return }
        enqueueFiles(inside: path, vouchedNewByFolder: true)
    }

    /// Queues every visible file below `folderPath` for settling and records
    /// the folders found there as known.
    private func enqueueFiles(inside folderPath: String, vouchedNewByFolder: Bool) {
        let folderURL = URL(fileURLWithPath: folderPath, isDirectory: true)
        if let status = Self.status(atPath: folderPath), Self.isDirectory(status) {
            knownFolders.insert(FileIdentity(status))
        }
        for url in Self.visibleItems(inside: folderURL) {
            let path = url.path
            guard shouldConsider(path), let status = Self.status(atPath: path) else { continue }
            if Self.isDirectory(status) {
                knownFolders.insert(FileIdentity(status))
            } else if Self.isRegularFile(status) {
                settlingFiles[path] = SettlingFile(vouchedNewByFolder: vouchedNewByFolder)
            }
        }
    }

    /// Records every folder already inside the watched folder. Runs on
    /// `queue` once, right after watching begins.
    private func rememberExistingFolders() {
        if let status = Self.status(atPath: watchedPath) {
            knownFolders.insert(FileIdentity(status))
        }
        for url in Self.visibleItems(inside: URL(fileURLWithPath: watchedPath, isDirectory: true)) {
            if let status = Self.status(atPath: url.path), Self.isDirectory(status) {
                knownFolders.insert(FileIdentity(status))
            }
        }
    }

    private func shouldConsider(_ path: String) -> Bool {
        // FSEvents can report the watched folder itself, or its old path
        // after it was renamed; only paths inside it are of interest.
        guard path.hasPrefix(watchedPath + "/") else { return false }
        let relativeComponents = path.dropFirst(watchedPath.count + 1).split(separator: "/")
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
            guard let status = Self.status(atPath: path), Self.isRegularFile(status),
                file.vouchedNewByFolder || Self.isAfter(status.st_ctimespec, startTime)
            else {
                settlingFiles[path] = nil  // Deleted, moved away, or there before watching began.
                continue
            }
            let currentSize = Int(status.st_size)
            guard file.lastSeenSize == currentSize else {
                settlingFiles[path] = SettlingFile(
                    lastSeenSize: currentSize,
                    vouchedNewByFolder: file.vouchedNewByFolder)
                continue
            }
            // Settled. An empty file (a placeholder or a cancelled download)
            // is dropped rather than polled forever; writing to it later
            // produces a new event and it is considered again.
            settlingFiles[path] = nil
            guard currentSize > 0 else { continue }
            let url = URL(fileURLWithPath: path)
            if (try? ImageFormat.detect(at: url)) != nil {
                settled.append(url)
            }
        }
        if !settled.isEmpty {
            onChange(.imagesAppeared(settled.sorted { $0.path.localizedStandardCompare($1.path) == .orderedAscending }))
        }
        scheduleCheckIfNeeded()
    }

    /// A file waiting for its size to stop changing.
    private struct SettlingFile {
        /// Size at the previous check; `nil` before the first check.
        var lastSeenSize: Int?
        /// The file arrived inside a folder that was moved in, so its own
        /// (old) change time must not be used to judge whether it is new.
        var vouchedNewByFolder = false
    }

    /// Identifies a file or folder independently of its name.
    private struct FileIdentity: Hashable {
        let device: dev_t
        let inode: ino_t

        init(_ status: stat) {
            device = status.st_dev
            inode = status.st_ino
        }
    }

    // MARK: - Paths

    /// `lstat` of a path, or `nil` if it does not exist. The inode change time
    /// (`st_ctimespec`) is used rather than the modification date because
    /// Finder keeps the original modification date when copying, but every
    /// newly written or moved-in file gets a fresh change time.
    private static func status(atPath path: String) -> stat? {
        var status = stat()
        return lstat(path, &status) == 0 ? status : nil
    }

    private static func isRegularFile(_ status: stat) -> Bool {
        status.st_mode & S_IFMT == S_IFREG
    }

    private static func isDirectory(_ status: stat) -> Bool {
        status.st_mode & S_IFMT == S_IFDIR
    }

    /// Everything below `folder`, skipping hidden items and package contents.
    private static func visibleItems(inside folder: URL) -> [URL] {
        let enumerator = FileManager.default.enumerator(
            at: folder, includingPropertiesForKeys: nil,
            options: [.skipsHiddenFiles, .skipsPackageDescendants]
        )
        return enumerator?.compactMap { $0 as? URL } ?? []
    }

    private static func isAfter(_ time: timespec, _ reference: timespec) -> Bool {
        (time.tv_sec, time.tv_nsec) > (reference.tv_sec, reference.tv_nsec)
    }
}
