import Foundation

/// One image waiting in, or already through, the cleaning queue.
struct QueueItem: Identifiable, Equatable, Sendable {
    /// What has happened to the image so far.
    enum Status: Equatable, Sendable {
        case pending
        case processing
        /// Cleaned and written to this file.
        case saved(URL)
        /// Could not be cleaned; the message is shown in the row.
        case failed(String)

        /// Whether the image still waits for, or failed, cleaning. Only such
        /// rows are removed when their file disappears.
        var isUncleaned: Bool {
            switch self {
            case .pending, .failed: true
            case .processing, .saved: false
            }
        }

        var isSaved: Bool {
            if case .saved = self { true } else { false }
        }
    }

    /// How the image got into the list.
    enum Origin: Equatable, Sendable {
        /// Dropped onto the window or picked in the open panel.
        case user
        /// Reported by the folder watcher.
        case watchedFolder
    }

    let id = UUID()
    /// Canonical file URL (see `URL.canonicalFileURL`).
    let sourceURL: URL
    let origin: Origin
    var status: Status = .pending
}

/// Progress and outcome counts of one cleaning run.
struct RunTally: Equatable, Sendable {
    var total = 0
    var saved = 0
    var failed = 0
    /// Watched-folder images that disappeared before the run reached them.
    var vanished = 0

    var completed: Int { saved + failed + vanished }
}
