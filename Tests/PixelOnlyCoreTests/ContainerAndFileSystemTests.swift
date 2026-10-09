import CoreGraphics
import Darwin
import Foundation
import ImageIO
import Testing

@testable import PixelOnlyCore

/// Byte-level checks of the container sanitizers on hand-built streams,
/// including malformed ones.
struct JPEGSanitizerTests {
    /// A structurally complete JPEG stream (not decodable, which the sanitizer
    /// does not need) with metadata, fill bytes, restart markers, stuffed
    /// zero bytes and data hidden after the end marker.
    static let entropyData: [UInt8] = [0x12, 0xFF, 0x00, 0x34, 0xFF, 0xD0, 0x56, 0xFF, 0xD1, 0x78]

    static var handBuiltStream: Data {
        var bytes: [UInt8] = []
        bytes += [0xFF, 0xD8]
        bytes += segment(0xE1, Array("Exif\0\0SECRET".utf8))  // EXIF
        bytes += segment(0xFE, Array("SECRET comment".utf8))  // comment
        bytes += segment(0xE2, Array("ICC_PROFILE\0".utf8) + [1, 1])  // colour profile
        bytes += segment(0xE2, Array("MPF\0".utf8) + [0, 0])  // multi-picture index
        bytes += [0xFF]  // a fill byte before the next marker
        bytes += segment(0xDB, [0x00] + Array(repeating: 1, count: 64))  // quantisation table
        bytes += segment(0xC0, [8, 0, 1, 0, 1, 1, 1, 0x11, 0])  // start of frame
        bytes += segment(0xDD, [0x00, 0x04])  // restart interval
        bytes += segment(0xDA, [1, 1, 0, 0, 63, 0])  // start of scan
        bytes += entropyData
        bytes += [0xFF, 0xD9]  // end of image
        bytes += Array("SECRET trailer".utf8)
        return Data(bytes)
    }

    static func segment(_ marker: UInt8, _ payload: [UInt8]) -> [UInt8] {
        let length = payload.count + 2
        return [0xFF, marker, UInt8(length >> 8), UInt8(length & 0xFF)] + payload
    }

    @Test func keepsOnlyDecodingSegmentsAndTheScanBytesVerbatim() throws {
        let cleaned = try JPEGSanitizer.sanitize(Self.handBuiltStream)

        let markers = try JPEGSanitizer.segments(of: cleaned).map(\.marker)
        #expect(markers == [0xE2, 0xDB, 0xC0, 0xDD, 0xDA])
        #expect(try JPEGSanitizer.segments(of: cleaned).first?.identifier == "ICC_PROFILE")
        #expect(!cleaned.contains(ascii: "SECRET"))
        #expect(!cleaned.contains(ascii: "MPF"))
        #expect(cleaned.range(of: Data(Self.entropyData)) != nil, "compressed data is copied untouched")
        #expect(cleaned.suffix(2) == Data([0xFF, 0xD9]))
    }

    @Test func worksOnASliceOfALargerBuffer() throws {
        var padded = Data([0xAA, 0xBB])
        padded.append(Self.handBuiltStream)
        let slice = padded.dropFirst(2)

        #expect(try JPEGSanitizer.sanitize(slice) == JPEGSanitizer.sanitize(Self.handBuiltStream))
    }

    static let malformedStreams: [(name: String, data: Data)] = {
        let startOfImage: [UInt8] = [0xFF, 0xD8]
        let unterminated: [UInt8] = startOfImage + segment(0xDB, [0, 1, 2])
        return [
            ("no start marker", Data([0x00, 0x01, 0x02, 0x03])),
            ("truncated segment", Data([0xFF, 0xD8, 0xFF, 0xE1, 0x00, 0x40, 0x01])),
            ("no end marker", Data(unterminated)),
            ("garbage between segments", Data([0xFF, 0xD8, 0x42, 0x42])),
        ]
    }()

    @Test(arguments: malformedStreams)
    func rejectsMalformedStreams(name: String, data: Data) {
        #expect(throws: ScrubError.self, "\(name)") { try JPEGSanitizer.sanitize(data) }
    }

    @Test func handlesProgressiveJPEG() throws {
        let progressive = Fixtures.encode(
            Fixtures.quadrantImage(), as: .jpeg,
            properties: [kCGImagePropertyJFIFDictionary: [kCGImagePropertyJFIFIsProgressive: true]]
        )
        let scans = try JPEGSanitizer.segments(of: progressive).filter { $0.marker == 0xDA }
        #expect(scans.count > 1, "fixture must really be progressive")

        let cleaned = try Scrubber.cleanImage(data: progressive)

        #expect(Fixtures.pixels(of: cleaned.data).width == 64)
    }
}

struct PNGSanitizerTests {
    static let malformedStreams: [(name: String, data: Data)] = {
        let signature: [UInt8] = PNGSanitizer.signature
        let truncatedHeader: [UInt8] = [0, 0, 0, 40] + Array("IHDR".utf8) + [1, 2, 3]
        let lonelyText: [UInt8] = [0, 0, 0, 0] + Array("tEXt".utf8) + [0, 0, 0, 0]
        return [
            ("no signature", Data("not a png".utf8)),
            ("truncated chunk", Data(signature + truncatedHeader)),
            ("no IEND", Data(signature + lonelyText)),
        ]
    }()

    @Test(arguments: malformedStreams)
    func rejectsMalformedStreams(name: String, data: Data) {
        #expect(throws: ScrubError.self, "\(name)") { try PNGSanitizer.sanitize(data) }
    }
}

struct HEICBrandTests {
    private func ftyp(major: String, compatible: [String]) -> Data {
        let brands = ([major, "\0\0\0\0"] + compatible).flatMap { Array($0.utf8) }
        let size = 8 + brands.count
        return Data([0, 0, 0, UInt8(size)] + Array("ftyp".utf8) + brands)
    }

    @Test func recognisesHEICByMajorOrCompatibleBrand() {
        #expect(ImageFormat.detect(header: ftyp(major: "heic", compatible: ["mif1"])) == .heic)
        #expect(ImageFormat.detect(header: ftyp(major: "mif1", compatible: ["miaf", "heic"])) == .heic)
    }

    @Test func doesNotMistakeAVIFForHEIC() {
        #expect(ImageFormat.detect(header: ftyp(major: "avif", compatible: ["mif1", "miaf"])) == nil)
        #expect(ImageFormat.detect(header: ftyp(major: "mif1", compatible: ["avif"])) == nil)
    }
}

/// The colour profile rules from docs/decisions/0001-redraw-pixels.md.
struct ColourProfileTests {
    @Test(arguments: [
        (CGColorSpace.sRGB as String, "sRGB IEC61966-2.1"),
        (CGColorSpace.displayP3 as String, "Display P3"),
        // Wide gamut, but not one of the two standard profiles: becomes P3.
        (CGColorSpace.adobeRGB1998 as String, "Display P3"),
    ])
    func replacesTheProfileWithAStandardOneOfTheSameGamut(sourceSpace: String, expectedProfile: String) throws {
        let context = CGContext(
            data: nil, width: 8, height: 8, bitsPerComponent: 8, bytesPerRow: 0,
            space: CGColorSpace(name: sourceSpace as CFString)!, bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue
        )!
        context.setFillColor(red: 0.8, green: 0.3, blue: 0.1, alpha: 1)
        context.fill(CGRect(x: 0, y: 0, width: 8, height: 8))
        let source = Fixtures.encode(context.makeImage()!, as: .png)

        let cleaned = try Scrubber.cleanImage(data: source)

        #expect(try profileName(of: cleaned.data) == expectedProfile)
    }

    @Test func grayscaleStaysGrayscale() throws {
        let context = CGContext(
            data: nil, width: 8, height: 8, bitsPerComponent: 8, bytesPerRow: 0,
            space: CGColorSpace(name: CGColorSpace.genericGrayGamma2_2)!, bitmapInfo: CGImageAlphaInfo.none.rawValue
        )!
        context.setFillColor(gray: 0.5, alpha: 1)
        context.fill(CGRect(x: 0, y: 0, width: 8, height: 8))
        let source = Fixtures.encode(context.makeImage()!, as: .jpeg)

        let cleaned = try Scrubber.cleanImage(data: source)

        let image = try #require(
            CGImageSourceCreateWithData(cleaned.data as CFData, nil)
                .flatMap { CGImageSourceCreateImageAtIndex($0, 0, nil) })
        #expect(image.colorSpace?.model == .monochrome)
    }

    private func profileName(of data: Data) throws -> String? {
        let source = try #require(CGImageSourceCreateWithData(data as CFData, nil))
        let properties = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any]
        return properties?[kCGImagePropertyProfileName] as? String
    }
}

struct FileSystemTests {
    @Test func removesExtendedAttributes() throws {
        let folder = try temporaryFolder()
        defer { try? FileManager.default.removeItem(at: folder) }
        let file = folder.appendingPathComponent("tagged.jpg")
        try Data([1]).write(to: file)
        for name in ["com.apple.quarantine", "com.apple.metadata:kMDItemWhereFroms"] {
            let value = Array("value".utf8)
            #expect(setxattr(file.path, name, value, value.count, 0, 0) == 0)
        }
        #expect(FileAttributeCleaner.attributeNames(at: file).count == 2)

        FileAttributeCleaner.removeExtendedAttributes(at: file)

        #expect(FileAttributeCleaner.attributeNames(at: file).isEmpty)
    }

    @Test func failedWriteLeavesNothingBehind() throws {
        let folder = try temporaryFolder()
        defer {
            try? FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: folder.path)
            try? FileManager.default.removeItem(at: folder)
        }
        var namer = try SequentialNamer(outputDirectory: folder)
        try FileManager.default.setAttributes([.posixPermissions: 0o555], ofItemAtPath: folder.path)
        let image = try Scrubber.cleanImage(data: Fixtures.encode(Fixtures.quadrantImage(), as: .png))

        #expect(throws: (any Error).self) { try OutputWriter.write(image, namer: &namer) }
        #expect(try FileManager.default.contentsOfDirectory(atPath: folder.path).isEmpty)
    }

    @Test func canonicalPathsMatchForDeletedFilesInsideExistingFolders() throws {
        // Regression: Foundation's standardizedFileURL spells existing and
        // missing paths under /private differently.
        let folder = try temporaryFolder().canonicalFileURL
        defer { try? FileManager.default.removeItem(at: folder) }
        let file = folder.appendingPathComponent("gone.jpg")
        try Data([1]).write(to: file)
        let canonicalFile = file.canonicalFileURL
        try FileManager.default.removeItem(at: file)

        #expect(canonicalFile.isAtOrBelow(folder.canonicalFileURL))
        #expect(canonicalFile.canonicalFileURL == canonicalFile)
    }
}
