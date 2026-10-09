import Foundation
import Synchronization
import Testing

@testable import PixelOnlyCore

/// Runs against the real file system, so each test waits a few seconds for
/// FSEvents and the settle interval.
@Suite(.serialized)
struct FolderWatcherTests {
    /// Collects every report from a watcher.
    final class Reports: Sendable {
        private let appeared = Mutex<[String]>([])
        private let disappeared = Mutex<[URL]>([])
        /// File names of reported new images.
        var all: [String] { appeared.withLock { $0 } }
        /// Paths reported as possibly gone.
        var gone: [URL] { disappeared.withLock { $0 } }

        func record(_ change: FolderWatcher.Change) {
            switch change {
            case .imagesAppeared(let urls):
                appeared.withLock { $0.append(contentsOf: urls.map(\.lastPathComponent)) }
            case .itemsMayHaveDisappeared(let urls):
                disappeared.withLock { $0.append(contentsOf: urls) }
            }
        }

        /// Whether `url` is covered by a reported disappearance.
        func reportsGone(_ url: URL) -> Bool {
            gone.contains { url.isAtOrBelow($0) }
        }
    }

    @Test func reportsNewImagesButNotExistingOnesOrOtherFiles() async throws {
        let folder = try temporaryFolder()
        defer { try? FileManager.default.removeItem(at: folder) }
        let output = folder.appendingPathComponent("clean", isDirectory: true)
        let nested = folder.appendingPathComponent("nested", isDirectory: true)
        for directory in [output, nested] {
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        }
        let jpeg = Fixtures.encode(Fixtures.quadrantImage(), as: .jpeg)
        try jpeg.write(to: folder.appendingPathComponent("already-there.jpg"))

        let reports = Reports()
        let watcher = FolderWatcher(folder: folder, excluding: [output]) { reports.record($0) }
        watcher.start()
        defer { watcher.stop() }
        try await Task.sleep(for: .milliseconds(500))

        try jpeg.write(to: folder.appendingPathComponent("new.jpg"))
        try jpeg.write(to: nested.appendingPathComponent("deep.jpg"))
        try jpeg.write(to: output.appendingPathComponent("IMG_0001.jpg"))
        try jpeg.write(to: folder.appendingPathComponent(".hidden.jpg"))
        try Data("not an image".utf8).write(to: folder.appendingPathComponent("notes.txt"))

        try await waitUntil { reports.all.count >= 2 }
        try await Task.sleep(for: .seconds(1))  // Give stray reports time to show up.
        #expect(reports.all.sorted() == ["deep.jpg", "new.jpg"])
    }

    @Test func waitsUntilAFileStopsGrowing() async throws {
        let folder = try temporaryFolder()
        defer { try? FileManager.default.removeItem(at: folder) }
        let reports = Reports()
        let watcher = FolderWatcher(folder: folder) { reports.record($0) }
        watcher.start()
        defer { watcher.stop() }
        try await Task.sleep(for: .milliseconds(500))

        // Write the image in pieces, slower than the settle interval allows.
        let jpeg = Fixtures.encode(Fixtures.quadrantImage(), as: .jpeg)
        let url = folder.appendingPathComponent("slow.jpg")
        let half = jpeg.count / 2
        try jpeg.prefix(half).write(to: url)
        for _ in 0..<3 {
            try await Task.sleep(for: .milliseconds(600))
            #expect(reports.all.isEmpty, "reported while still being written")
            let handle = try FileHandle(forWritingTo: url)
            try handle.seekToEnd()
            try handle.write(contentsOf: Data([0]))
            try handle.close()
        }
        try jpeg.write(to: url)

        try await waitUntil { !reports.all.isEmpty }
        #expect(reports.all == ["slow.jpg"])
    }

    @Test func reportsOldFilesMovedIn() async throws {
        let folder = try temporaryFolder()
        let elsewhere = try temporaryFolder()
        defer {
            try? FileManager.default.removeItem(at: folder)
            try? FileManager.default.removeItem(at: elsewhere)
        }
        // A photo from years ago, as when dragging within Finder on one disk.
        let original = elsewhere.appendingPathComponent("2019.heic")
        try Fixtures.encode(Fixtures.quadrantImage(), as: .heic).write(to: original)
        try FileManager.default.setAttributes(
            [.modificationDate: Date(timeIntervalSince1970: 1_560_000_000)],
            ofItemAtPath: original.path)
        let reports = Reports()
        let watcher = FolderWatcher(folder: folder) { reports.record($0) }
        watcher.start()
        defer { watcher.stop() }
        try await Task.sleep(for: .milliseconds(500))

        try FileManager.default.moveItem(at: original, to: folder.appendingPathComponent("2019.heic"))

        try await waitUntil { !reports.all.isEmpty }
        #expect(reports.all == ["2019.heic"])
    }

    @Test func reportsImagesInsideAFolderMovedIn() async throws {
        let folder = try temporaryFolder()
        let elsewhere = try temporaryFolder()
        defer {
            try? FileManager.default.removeItem(at: folder)
            try? FileManager.default.removeItem(at: elsewhere)
        }
        let album = elsewhere.appendingPathComponent("album", isDirectory: true)
        try FileManager.default.createDirectory(
            at: album.appendingPathComponent("day 2"), withIntermediateDirectories: true)
        let jpeg = Fixtures.encode(Fixtures.quadrantImage(), as: .jpeg)
        try jpeg.write(to: album.appendingPathComponent("one.jpg"))
        try jpeg.write(to: album.appendingPathComponent("day 2/two.jpg"))
        let reports = Reports()
        let watcher = FolderWatcher(folder: folder) { reports.record($0) }
        watcher.start()
        defer { watcher.stop() }
        try await Task.sleep(for: .milliseconds(500))

        // Moving a folder produces one event for the folder, none for its files.
        try FileManager.default.moveItem(at: album, to: folder.appendingPathComponent("album"))

        try await waitUntil { reports.all.count >= 2 }
        #expect(reports.all.sorted() == ["one.jpg", "two.jpg"])
    }

    @Test func renamingAFolderThatWasAlreadyThereReportsNothing() async throws {
        let folder = try temporaryFolder()
        defer { try? FileManager.default.removeItem(at: folder) }
        let old = folder.appendingPathComponent("2019", isDirectory: true)
        try FileManager.default.createDirectory(at: old, withIntermediateDirectories: true)
        try Fixtures.encode(Fixtures.quadrantImage(), as: .jpeg).write(to: old.appendingPathComponent("old.jpg"))
        let reports = Reports()
        let watcher = FolderWatcher(folder: folder) { reports.record($0) }
        watcher.start()
        defer { watcher.stop() }
        try await Task.sleep(for: .milliseconds(500))

        try FileManager.default.moveItem(at: old, to: folder.appendingPathComponent("2019 summer"))

        try await Task.sleep(for: .seconds(3))
        #expect(reports.all.isEmpty)
    }

    @Test(arguments: ["deleted", "moved away", "folder moved away"])
    func reportsImagesThatDisappear(how: String) async throws {
        let folder = try temporaryFolder()
        let elsewhere = try temporaryFolder()
        defer {
            try? FileManager.default.removeItem(at: folder)
            try? FileManager.default.removeItem(at: elsewhere)
        }
        let album = folder.appendingPathComponent("album", isDirectory: true)
        try FileManager.default.createDirectory(at: album, withIntermediateDirectories: true)
        let reports = Reports()
        let watcher = FolderWatcher(folder: folder) { reports.record($0) }
        watcher.start()
        defer { watcher.stop() }
        try await Task.sleep(for: .milliseconds(500))
        let image = album.appendingPathComponent("photo.jpg")
        try Fixtures.encode(Fixtures.quadrantImage(), as: .jpeg).write(to: image)
        try await waitUntil { reports.all == ["photo.jpg"] }

        switch how {
        case "deleted":
            try FileManager.default.removeItem(at: image)
        case "moved away":  // Finder's Move to Trash is the same kind of move.
            try FileManager.default.moveItem(at: image, to: elsewhere.appendingPathComponent("photo.jpg"))
        default:
            try FileManager.default.moveItem(at: album, to: elsewhere.appendingPathComponent("album"))
        }

        let canonicalImage = folder.canonicalFileURL
            .appendingPathComponent("album/photo.jpg")
        try await waitUntil { reports.reportsGone(canonicalImage) }
    }

    @Test func doesNotReportImagesThatStayAsGone() async throws {
        let folder = try temporaryFolder()
        defer { try? FileManager.default.removeItem(at: folder) }
        let reports = Reports()
        let watcher = FolderWatcher(folder: folder) { reports.record($0) }
        watcher.start()
        defer { watcher.stop() }
        try await Task.sleep(for: .milliseconds(500))
        let kept = folder.appendingPathComponent("kept.png")
        let other = folder.appendingPathComponent("other.png")
        let png = Fixtures.encode(Fixtures.quadrantImage(), as: .png)
        try png.write(to: kept)
        try png.write(to: other)
        try await waitUntil { reports.all.count == 2 }

        try FileManager.default.removeItem(at: other)

        try await waitUntil { !reports.gone.isEmpty }
        try await Task.sleep(for: .seconds(1))
        let canonicalKept = kept.canonicalFileURL
        #expect(!reports.reportsGone(canonicalKept))
    }

    @Test func emptyFileStopsBeingCheckedUntilItIsWritten() async throws {
        let folder = try temporaryFolder()
        defer { try? FileManager.default.removeItem(at: folder) }
        let reports = Reports()
        let watcher = FolderWatcher(folder: folder) { reports.record($0) }
        watcher.start()
        defer { watcher.stop() }
        try await Task.sleep(for: .milliseconds(500))

        // An empty placeholder, as left by a cancelled download.
        let placeholder = folder.appendingPathComponent("download.jpg")
        try Data().write(to: placeholder)
        try await waitUntil { watcher.settlingFileCount == 1 }
        try await waitUntil(timeout: .seconds(5)) { watcher.settlingFileCount == 0 }
        #expect(reports.all.isEmpty)

        // Writing the real bytes later is still noticed.
        try Fixtures.encode(Fixtures.quadrantImage(), as: .jpeg).write(to: placeholder)
        try await waitUntil { reports.all == ["download.jpg"] }
    }

    @Test func stopsReportingAfterStop() async throws {
        let folder = try temporaryFolder()
        defer { try? FileManager.default.removeItem(at: folder) }
        let reports = Reports()
        let watcher = FolderWatcher(folder: folder) { reports.record($0) }
        watcher.start()
        try await Task.sleep(for: .milliseconds(500))
        watcher.stop()

        try Fixtures.encode(Fixtures.quadrantImage(), as: .png).write(to: folder.appendingPathComponent("late.png"))
        try await Task.sleep(for: .seconds(3))
        #expect(reports.all.isEmpty)
    }

    @Test(
        arguments: [
            ("/a/b/photo.jpg", "/a/b/photo.jpg", true), ("/a/b/photo.jpg", "/a/b", true),
            ("/a/b/photo.jpg", "/a", true),
            ("/a/bc/photo.jpg", "/a/b", false), ("/a/b", "/a/b/photo.jpg", false),
        ] as [(String, String, Bool)])
    func matchesPathsAtOrBelowAnAncestor(path: String, ancestor: String, expected: Bool) {
        #expect(URL(fileURLWithPath: path).isAtOrBelow(URL(fileURLWithPath: ancestor)) == expected)
    }

    private func waitUntil(timeout: Duration = .seconds(10), _ condition: () -> Bool) async throws {
        let deadline = ContinuousClock.now + timeout
        while !condition() {
            guard ContinuousClock.now < deadline else {
                Issue.record("timed out waiting for the watcher")
                return
            }
            try await Task.sleep(for: .milliseconds(100))
        }
    }
}
