import CoreGraphics
import Foundation
import ImageIO
import PixelOnlyCore
import Testing
import UniformTypeIdentifiers

@testable import PixelOnlyUI

/// Behaviour of the queue model, run against real temporary folders and an
/// isolated settings suite.
@MainActor
@Suite(.serialized)
final class ScrubQueueTests {
    private let workspace: URL
    private let output: URL
    private let defaultsSuite = "PixelOnlyUITests-\(UUID().uuidString)"
    private let defaults: UserDefaults

    init() throws {
        workspace = try FileManager.default.url(
            for: .itemReplacementDirectory, in: .userDomainMask,
            appropriateFor: FileManager.default.temporaryDirectory, create: true
        ).canonicalFileURL
        output = workspace.appendingPathComponent("clean", isDirectory: true)
        try FileManager.default.createDirectory(at: output, withIntermediateDirectories: true)
        defaults = UserDefaults(suiteName: defaultsSuite)!
    }

    deinit {
        try? FileManager.default.removeItem(at: workspace)
        UserDefaults().removePersistentDomain(forName: defaultsSuite)
    }

    private func makeQueue() -> ScrubQueue {
        ScrubQueue(preferences: FolderPreferences(defaults: defaults))
    }

    // MARK: - Adding

    @Test func addsImagesOnceAndReportsDuplicatesAndSkippedFiles() async throws {
        let queue = makeQueue()
        let photo = try writeImage("photo.jpg")
        try Data("notes".utf8).write(to: workspace.appendingPathComponent("notes.txt"))

        await queue.add([photo, workspace.appendingPathComponent("notes.txt")])
        await queue.add([photo])

        #expect(queue.items.map(\.sourceURL.lastPathComponent) == ["photo.jpg"])
        #expect(queue.items.first?.origin == .user)
        #expect(queue.notice == "Added 0 images. 1 image already in the list.")
    }

    @Test func removeAndClearEditTheList() async throws {
        let queue = makeQueue()
        await queue.add([try writeImage("a.png", type: .png), try writeImage("b.png", type: .png)])

        queue.remove([queue.items[0].id])
        #expect(queue.items.map(\.sourceURL.lastPathComponent) == ["b.png"])

        queue.clear()
        #expect(queue.items.isEmpty)
        #expect(queue.notice == nil)
    }

    // MARK: - Running

    @Test func runSavesSequentialCleanCopies() async throws {
        let queue = makeQueue()
        queue.outputDirectory = output
        await queue.add([try writeImage("b.heic", type: .heic), try writeImage("a.jpg")])
        #expect(queue.canStart)

        await queue.run()

        let saved = queue.items.compactMap { item -> String? in
            if case .saved(let url) = item.status { url.lastPathComponent } else { nil }
        }
        #expect(saved == ["IMG_0001.jpg", "IMG_0002.heic"], "Finder name order: a.jpg before b.heic")
        #expect(queue.notice == "Saved 2 clean images.")
        #expect(queue.tally == RunTally(total: 2, saved: 2))
        #expect(!queue.isRunning)
        #expect(!queue.canStart, "nothing left to clean")
    }

    @Test func listCannotBeEditedOrRestartedWhileRunning() async throws {
        let queue = makeQueue()
        queue.outputDirectory = output
        await queue.add([try writeImage("a.jpg"), try writeImage("b.jpg")])

        let run = Task { await queue.run() }
        await Task.yield()  // The run starts and hands the work off the main actor.
        #expect(queue.isRunning)
        #expect(!queue.canStart)

        queue.clear()
        queue.remove(Set(queue.items.map(\.id)))
        #expect(queue.items.count == 2, "edits are ignored during a run")

        await run.value
        #expect(!queue.isRunning)
        #expect(queue.items.allSatisfy { $0.status.isSaved })
    }

    @Test func cannotStartWithoutAnOutputFolder() async throws {
        let queue = makeQueue()
        await queue.add([try writeImage("a.jpg")])

        #expect(!queue.canStart)
        await queue.run()
        #expect(queue.items.first?.status == .pending)
    }

    @Test func unreadableImageFailsWithoutStoppingTheRun() async throws {
        let queue = makeQueue()
        queue.outputDirectory = output
        // Starts like a JPEG, so it is queued, but cannot be decoded.
        let broken = workspace.appendingPathComponent("broken.jpg")
        try Data([0xFF, 0xD8, 0xFF, 0xE0, 0x00, 0x02]).write(to: broken)
        await queue.add([broken, try writeImage("good.jpg")])

        await queue.run()

        guard case .failed = queue.items.first(where: { $0.sourceURL == broken })?.status else {
            Issue.record("broken image should fail")
            return
        }
        #expect(queue.notice == "Saved 1 clean image, 1 failed.")
    }

    @Test func missingOutputFolderIsReported() async throws {
        let queue = makeQueue()
        let doomed = workspace.appendingPathComponent("doomed", isDirectory: true)
        try FileManager.default.createDirectory(at: doomed, withIntermediateDirectories: true)
        queue.outputDirectory = doomed
        await queue.add([try writeImage("a.jpg")])
        try FileManager.default.removeItem(at: doomed)

        await queue.run()

        #expect(queue.notice?.hasPrefix("Cannot read the output folder") == true)
        #expect(queue.items.first?.status == .pending, "the image can be cleaned once the folder is fixed")
    }

    // MARK: - Watched folder reports

    @Test func watcherImagesAreAddedWithTheirOrigin() throws {
        let queue = makeQueue()
        let photo = try writeImage("new.jpg")

        queue.handle(.imagesAppeared([photo]))

        #expect(queue.items.map(\.origin) == [.watchedFolder])
        #expect(queue.notice == "Added 1 new image from the watched folder.")
    }

    @Test func vanishedWatcherImagesAreRemovedButNothingElse() async throws {
        let queue = makeQueue()
        queue.outputDirectory = output
        let album = workspace.appendingPathComponent("album", isDirectory: true)
        try FileManager.default.createDirectory(at: album, withIntermediateDirectories: true)
        let cleaned = try writeImage("album/cleaned.jpg")
        queue.handle(.imagesAppeared([cleaned]))
        await queue.run()  // `cleaned` is now saved.
        let deleted = try writeImage("album/deleted.jpg")
        let kept = try writeImage("album/kept.jpg")
        let userAdded = try writeImage("album/mine.jpg")
        queue.handle(.imagesAppeared([deleted, kept]))
        await queue.add([userAdded])

        for file in [cleaned, deleted, userAdded] {
            try FileManager.default.removeItem(at: file)
        }
        queue.handle(.itemsMayHaveDisappeared([album]))

        let remaining = queue.items.map(\.sourceURL.lastPathComponent).sorted()
        #expect(remaining == ["cleaned.jpg", "kept.jpg", "mine.jpg"])
        #expect(queue.notice == "Removed 1 image deleted or moved out of the watched folder.")
    }

    @Test func watcherImageDeletedBeforeTheRunReachesItIsDroppedNotFailed() async throws {
        let queue = makeQueue()
        queue.outputDirectory = output
        let photo = try writeImage("soon-gone.jpg")
        queue.handle(.imagesAppeared([photo]))
        try FileManager.default.removeItem(at: photo)

        await queue.run()

        #expect(queue.items.isEmpty)
        #expect(queue.tally == RunTally(total: 1, vanished: 1))
        #expect(queue.notice == "Saved 0 clean images, 1 removed because it was deleted from the watched folder.")
    }

    // MARK: - Folders

    @Test func warnsWhenTheWatchedFolderIsInsideTheOutputFolder() throws {
        let queue = makeQueue()
        queue.outputDirectory = output
        let inside = output.appendingPathComponent("inbox", isDirectory: true)
        try FileManager.default.createDirectory(at: inside, withIntermediateDirectories: true)

        queue.watchedFolder = inside
        #expect(queue.watchConflict != nil)

        queue.watchedFolder = output
        #expect(queue.watchConflict != nil)

        queue.watchedFolder = workspace
        #expect(queue.watchConflict == nil, "the output folder may sit inside the watched folder")
        queue.watchedFolder = nil
    }

    @Test func foldersAreRememberedAndMissingOnesForgotten() throws {
        let watched = workspace.appendingPathComponent("inbox", isDirectory: true)
        try FileManager.default.createDirectory(at: watched, withIntermediateDirectories: true)
        let first = makeQueue()
        first.outputDirectory = output
        first.watchedFolder = watched
        first.watchedFolder = nil
        first.watchedFolder = watched

        let second = makeQueue()
        #expect(second.outputDirectory?.path == output.path)
        #expect(second.watchedFolder?.path == watched.path)

        second.watchedFolder = nil
        try FileManager.default.removeItem(at: output)
        let third = makeQueue()
        #expect(third.outputDirectory == nil, "a deleted folder is not restored")
        #expect(third.watchedFolder == nil)
    }

    // MARK: - End to end

    @Test func watchedFolderAddsAndRemovesImagesOnItsOwn() async throws {
        let inbox = workspace.appendingPathComponent("inbox", isDirectory: true)
        try FileManager.default.createDirectory(at: inbox, withIntermediateDirectories: true)
        let queue = makeQueue()
        queue.watchedFolder = inbox
        defer { queue.watchedFolder = nil }
        try await Task.sleep(for: .milliseconds(500))

        let photo = try writeImage("inbox/arrived.png", type: .png)
        try await waitUntil { queue.items.count == 1 }
        #expect(queue.items.first?.origin == .watchedFolder)

        try FileManager.default.removeItem(at: photo)
        try await waitUntil { queue.items.isEmpty }
    }

    // MARK: - Helpers

    /// Writes a small image at `relativePath` inside the workspace.
    @discardableResult
    private func writeImage(_ relativePath: String, type: UTType = .jpeg) throws -> URL {
        let url = workspace.appendingPathComponent(relativePath)
        let context = CGContext(
            data: nil, width: 16, height: 12, bitsPerComponent: 8, bytesPerRow: 0,
            space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue
        )!
        context.setFillColor(CGColor(srgbRed: 0.2, green: 0.5, blue: 0.9, alpha: 1))
        context.fill(CGRect(x: 0, y: 0, width: 16, height: 12))
        let destination = try #require(
            CGImageDestinationCreateWithURL(url as CFURL, type.identifier as CFString, 1, nil))
        CGImageDestinationAddImage(destination, context.makeImage()!, nil)
        #expect(CGImageDestinationFinalize(destination))
        return url.canonicalFileURL
    }

    private func waitUntil(timeout: Duration = .seconds(10), _ condition: () -> Bool) async throws {
        let deadline = ContinuousClock.now + timeout
        while !condition() {
            guard ContinuousClock.now < deadline else {
                Issue.record("timed out")
                return
            }
            try await Task.sleep(for: .milliseconds(100))
        }
    }
}

@Suite struct QueueMessagesTests {
    @Test func pluralises() {
        #expect(QueueMessages.count(1, "image") == "1 image")
        #expect(QueueMessages.count(0, "image") == "0 images")
        #expect(
            QueueMessages.added(2, duplicates: 0, skipped: 1)
                == "Added 2 images. Skipped 1 file that is not JPEG, PNG or HEIC.")
    }

    @Test func summarisesRuns() {
        #expect(QueueMessages.runSummary(RunTally(total: 1, saved: 1)) == "Saved 1 clean image.")
        #expect(
            QueueMessages.runSummary(RunTally(total: 5, saved: 2, failed: 1, vanished: 2))
                == "Saved 2 clean images, 1 failed, 2 removed because they were deleted from the watched folder."
        )
    }
}
