import Foundation
import Testing
import UniformTypeIdentifiers

@testable import PixelOnlyCore

struct SequentialNamerTests {
    @Test func startsAtOneInAnEmptyFolder() throws {
        let folder = try temporaryFolder()
        defer { try? FileManager.default.removeItem(at: folder) }
        var namer = try SequentialNamer(outputDirectory: folder)

        #expect(namer.reserveNextURL(for: .jpeg).lastPathComponent == "IMG_0001.jpg")
        #expect(namer.reserveNextURL(for: .heic).lastPathComponent == "IMG_0002.heic")
        #expect(namer.reserveNextURL(for: .png).lastPathComponent == "IMG_0003.png")
    }

    @Test func continuesAfterTheHighestExistingNumber() throws {
        let folder = try temporaryFolder()
        defer { try? FileManager.default.removeItem(at: folder) }
        for name in ["IMG_0002.png", "IMG_0041.HEIC", "IMG_12.jpg", "IMG_ABCD.jpg", "notes.txt"] {
            try Data().write(to: folder.appendingPathComponent(name))
        }
        var namer = try SequentialNamer(outputDirectory: folder)

        #expect(namer.reserveNextURL(for: .jpeg).lastPathComponent == "IMG_0042.jpg")
    }

    @Test func growsPastFourDigits() throws {
        let folder = try temporaryFolder()
        defer { try? FileManager.default.removeItem(at: folder) }
        try Data().write(to: folder.appendingPathComponent("IMG_9999.jpg"))
        var namer = try SequentialNamer(outputDirectory: folder)

        #expect(namer.reserveNextURL(for: .jpeg).lastPathComponent == "IMG_10000.jpg")
    }

    @Test func ignoresAbsurdlyLargeNumbersInsteadOfOverflowing() throws {
        let folder = try temporaryFolder()
        defer { try? FileManager.default.removeItem(at: folder) }
        try Data().write(to: folder.appendingPathComponent("IMG_9223372036854775807.jpg"))
        try Data().write(to: folder.appendingPathComponent("IMG_0005.jpg"))
        var namer = try SequentialNamer(outputDirectory: folder)

        #expect(namer.reserveNextURL(for: .jpeg).lastPathComponent == "IMG_0006.jpg")
    }

    @Test func skipsNamesThatAppearAfterTheScan() throws {
        let folder = try temporaryFolder()
        defer { try? FileManager.default.removeItem(at: folder) }
        var namer = try SequentialNamer(outputDirectory: folder)
        try Data().write(to: folder.appendingPathComponent("IMG_0001.png"))

        #expect(namer.reserveNextURL(for: .png).lastPathComponent == "IMG_0002.png")
    }

    @Test(
        arguments: [
            ("IMG_0007.jpg", 7), ("IMG_0100", 100), ("IMG_.jpg", nil), ("img_0001.jpg", nil),
            ("IMG_00a1.jpg", nil), ("IMG_٣.jpg", nil), ("DSC_0001.jpg", nil),
            ("IMG_999999999.jpg", 999_999_999), ("IMG_9223372036854775807.jpg", nil),
        ] as [(String, Int?)])
    func parsesSequenceNumbers(fileName: String, expected: Int?) {
        #expect(SequentialNamer.sequenceNumber(inFileName: fileName) == expected)
    }
}

struct ImageFormatTests {
    @Test func detectsByContentNotExtension() throws {
        let folder = try temporaryFolder()
        defer { try? FileManager.default.removeItem(at: folder) }
        let heicNamedJPG = folder.appendingPathComponent("photo.jpg")
        try Fixtures.encode(Fixtures.quadrantImage(), as: .heic).write(to: heicNamedJPG)

        #expect(try ImageFormat.detect(at: heicNamedJPG) == .heic)
    }

    @Test(arguments: [(UTType.jpeg, ImageFormat.jpeg), (.png, .png), (.heic, .heic)])
    func detectsEachSupportedFormat(type: UTType, expected: ImageFormat) {
        let data = Fixtures.encode(Fixtures.quadrantImage(), as: type)
        #expect(ImageFormat.detect(header: data.prefix(64)) == expected)
    }

    @Test func rejectsOtherFormats() {
        let tiff = Fixtures.encode(Fixtures.quadrantImage(), as: .tiff)
        #expect(ImageFormat.detect(header: tiff.prefix(64)) == nil)
        #expect(ImageFormat.detect(header: Data("GIF89a".utf8)) == nil)
        #expect(ImageFormat.detect(header: Data()) == nil)
    }
}

struct ImageCollectorTests {
    @Test func expandsFoldersSkipsOtherFilesAndSortsByName() throws {
        let folder = try temporaryFolder()
        defer { try? FileManager.default.removeItem(at: folder) }
        let nested = folder.appendingPathComponent("trip", isDirectory: true)
        try FileManager.default.createDirectory(at: nested, withIntermediateDirectories: true)
        let jpeg = Fixtures.encode(Fixtures.quadrantImage(), as: .jpeg)
        try jpeg.write(to: nested.appendingPathComponent("photo 10.jpg"))
        try jpeg.write(to: nested.appendingPathComponent("photo 2.jpg"))
        try jpeg.write(to: nested.appendingPathComponent(".hidden.jpg"))
        try Data("text".utf8).write(to: nested.appendingPathComponent("readme.txt"))
        let loose = folder.appendingPathComponent("loose.png")
        try Fixtures.encode(Fixtures.quadrantImage(), as: .png).write(to: loose)

        let collection = ImageCollector.collect(from: [nested, loose])

        #expect(collection.images.map(\.lastPathComponent) == ["loose.png", "photo 2.jpg", "photo 10.jpg"])
        #expect(collection.skippedCount == 1)
    }

    @Test func listsAFileOnceWhenItIsAlsoInsideADroppedFolder() throws {
        let folder = try temporaryFolder()
        defer { try? FileManager.default.removeItem(at: folder) }
        let image = folder.appendingPathComponent("photo.png")
        try Fixtures.encode(Fixtures.quadrantImage(), as: .png).write(to: image)

        let collection = ImageCollector.collect(from: [folder, image, image])

        #expect(collection.images.map(\.lastPathComponent) == ["photo.png"])
    }
}
