import CoreGraphics
import Foundation
import ImageIO
import Testing
import UniformTypeIdentifiers
@testable import PixelOnlyCore

/// End-to-end checks: images full of metadata go in, only pixels come out.
struct ScrubberTests {
    /// Property groups that must never be reported for a cleaned file.
    static var forbiddenPropertyGroups: [CFString] {
        [
            kCGImagePropertyExifDictionary, kCGImagePropertyGPSDictionary, kCGImagePropertyTIFFDictionary,
            kCGImagePropertyIPTCDictionary, kCGImagePropertyExifAuxDictionary, kCGImagePropertyMakerAppleDictionary,
            kCGImagePropertyJFIFDictionary, kCGImagePropertyCIFFDictionary, kCGImagePropertyDNGDictionary,
        ]
    }

    @Test func jpegLosesEveryMetadataSegmentAndHiddenByte() throws {
        var source = Fixtures.encode(Fixtures.quadrantImage(), as: .jpeg, properties: Fixtures.richMetadata(orientation: .up))
        source = Fixtures.insertingJPEGComment("\(Fixtures.secretMarker)_JPEG_COMMENT", into: source)
        source.append(Fixtures.trailingSecret)
        #expect(source.contains(ascii: Fixtures.secretMarker), "fixture must carry metadata to begin with")

        let cleaned = try Scrubber.cleanImage(data: source, format: .jpeg)

        #expect(!cleaned.data.contains(ascii: Fixtures.secretMarker))
        #expect(cleaned.data.suffix(2) == Data([0xFF, 0xD9]), "nothing may follow the end-of-image marker")
        let applicationSegments = try JPEGSanitizer.segments(of: cleaned.data).filter { (0xE0...0xEF).contains($0.marker) }
        #expect(applicationSegments.allSatisfy { $0.identifier == "ICC_PROFILE" })
        #expect(try JPEGSanitizer.segments(of: cleaned.data).allSatisfy { $0.marker != 0xFE }, "no comment segments")
        try expectNoMetadataProperties(in: cleaned.data)
    }

    @Test func pngLosesEveryNonImageChunk() throws {
        var source = Fixtures.encode(Fixtures.quadrantImage(), as: .png, properties: Fixtures.richMetadata(orientation: .up))
        source.append(Fixtures.trailingSecret)
        #expect(source.contains(ascii: Fixtures.secretMarker), "fixture must carry metadata to begin with")

        let cleaned = try Scrubber.cleanImage(data: source, format: .png)

        #expect(!cleaned.data.contains(ascii: Fixtures.secretMarker))
        let chunks = try PNGSanitizer.chunkTypes(of: cleaned.data)
        #expect(Set(chunks).isSubset(of: PNGSanitizer.keptChunkTypes), "unexpected chunks: \(chunks)")
        #expect(chunks.last == "IEND")
        #expect(!chunks.contains("pHYs"), "DPI is not part of the picture")
        try expectNoMetadataProperties(in: cleaned.data)
        #expect(Fixtures.pixels(of: cleaned.data).rgb == Fixtures.pixels(of: source).rgb, "PNG must stay lossless")
    }

    @Test func heicLosesEveryMetadataItem() throws {
        let source = Fixtures.encode(Fixtures.quadrantImage(), as: .heic, properties: Fixtures.richMetadata(orientation: .up))
        #expect(try expectHasMetadataProperties(source))

        let cleaned = try Scrubber.cleanImage(data: source, format: .heic)

        #expect(!cleaned.data.contains(ascii: Fixtures.secretMarker))
        // HEIF stores EXIF and XMP as items of type "Exif" and "mime".
        #expect(!cleaned.data.contains(ascii: "Exif"))
        #expect(!cleaned.data.contains(ascii: "mime"))
        #expect(!cleaned.data.contains(ascii: "x:xmpmeta"))
        try expectNoMetadataProperties(in: cleaned.data)
    }

    @Test(arguments: [UTType.jpeg, .heic])
    func lossyFormatsApplyOrientationToPixels(type: UTType) throws {
        let format = try #require(ImageFormat.allCases.first { $0.utType == type })
        let source = Fixtures.encode(Fixtures.quadrantImage(width: 64, height: 32), as: type,
                                     properties: Fixtures.richMetadata(orientation: .right))

        let cleaned = try Scrubber.cleanImage(data: source, format: format)
        let output = Fixtures.pixels(of: cleaned.data)

        // A 90° clockwise turn makes the picture portrait and moves the
        // top-left (red) corner to the top-right.
        #expect(output.width == 32 && output.height == 64)
        expectColor(output.rgb[16][24], isApproximately: .init(red: 255, green: 0, blue: 0), "top-right")
        expectColor(output.rgb[48][24], isApproximately: .init(red: 0, green: 255, blue: 0), "bottom-right")
        expectColor(output.rgb[16][8], isApproximately: .init(red: 0, green: 0, blue: 255), "top-left")
        expectColor(output.rgb[48][8], isApproximately: .init(red: 255, green: 255, blue: 255), "bottom-left")
    }

    @Test(arguments: 1...8)
    func everyExifOrientationIsAppliedExactly(rawOrientation: UInt32) throws {
        let orientation = try #require(CGImagePropertyOrientation(rawValue: rawOrientation))
        let width = 4, height = 3
        // TIFF is lossless and stores the orientation tag, so pixels compare exactly.
        let tiff = Fixtures.encode(Fixtures.uniquePixelImage(width: width, height: height), as: .tiff,
                                   properties: [kCGImagePropertyOrientation: rawOrientation])
        let source = try #require(CGImageSourceCreateWithData(tiff as CFData, nil))

        let rendered = try PixelRenderer.renderUprightImage(from: source, outputFormat: .png)
        let output = Fixtures.pixels(of: rendered)

        for outputRow in 0..<output.height {
            for outputColumn in 0..<output.width {
                let stored = storedPosition(outputColumn: outputColumn, outputRow: outputRow,
                                            orientation: orientation, width: width, height: height)
                #expect(output.rgb[outputRow][outputColumn] == Fixtures.uniqueColor(column: stored.column, row: stored.row),
                        "orientation \(rawOrientation) at (\(outputColumn), \(outputRow))")
            }
        }
    }

    @Test func pngKeepsAlphaAndSixteenBitDepth() throws {
        let context = CGContext(data: nil, width: 8, height: 8, bitsPerComponent: 16, bytesPerRow: 0,
                                space: CGColorSpace(name: CGColorSpace.sRGB)!,
                                bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
        context.setFillColor(CGColor(srgbRed: 0.2, green: 0.4, blue: 0.6, alpha: 0.5))
        context.fill(CGRect(x: 0, y: 0, width: 8, height: 8))
        let source = Fixtures.encode(context.makeImage()!, as: .png)

        let cleaned = try Scrubber.cleanImage(data: source, format: .png)
        let image = try #require(CGImageSourceCreateWithData(cleaned.data as CFData, nil)
            .flatMap { CGImageSourceCreateImageAtIndex($0, 0, nil) })

        #expect(image.bitsPerComponent == 16)
        #expect(![.none, .noneSkipLast, .noneSkipFirst].contains(image.alphaInfo))
    }

    @Test func savedFileHasSequentialNameAndNoExtendedAttributes() throws {
        let folder = try temporaryFolder()
        defer { try? FileManager.default.removeItem(at: folder) }
        let sourceURL = folder.appendingPathComponent("holiday.jpeg")
        try Fixtures.encode(Fixtures.quadrantImage(), as: .jpeg, properties: Fixtures.richMetadata(orientation: .up))
            .write(to: sourceURL)
        let outputFolder = folder.appendingPathComponent("out", isDirectory: true)
        try FileManager.default.createDirectory(at: outputFolder, withIntermediateDirectories: true)
        var namer = try SequentialNamer(outputDirectory: outputFolder)

        let first = try Scrubber.cleanAndSave(sourceURL, namer: &namer)
        let second = try Scrubber.cleanAndSave(sourceURL, namer: &namer)

        #expect(first.lastPathComponent == "IMG_0001.jpg")
        #expect(second.lastPathComponent == "IMG_0002.jpg")
        #expect(FileAttributeCleaner.attributeNames(at: first).isEmpty)
        #expect(FileManager.default.fileExists(atPath: sourceURL.path), "the source is never touched")
        let leftovers = try FileManager.default.contentsOfDirectory(atPath: outputFolder.path)
        #expect(leftovers.sorted() == ["IMG_0001.jpg", "IMG_0002.jpg"], "no temporary files are left behind")
    }

    @Test func nameTakenAfterTheScanIsNeverOverwritten() throws {
        let folder = try temporaryFolder()
        defer { try? FileManager.default.removeItem(at: folder) }
        let sourceURL = folder.appendingPathComponent("photo.png")
        try Fixtures.encode(Fixtures.quadrantImage(), as: .png).write(to: sourceURL)
        let outputFolder = folder.appendingPathComponent("out", isDirectory: true)
        try FileManager.default.createDirectory(at: outputFolder, withIntermediateDirectories: true)
        var namer = try SequentialNamer(outputDirectory: outputFolder)
        // Another program claims the first name after the folder was scanned.
        let squatter = outputFolder.appendingPathComponent("IMG_0001.png")
        try Data("someone else's file".utf8).write(to: squatter)

        let saved = try Scrubber.cleanAndSave(sourceURL, namer: &namer)

        #expect(saved.lastPathComponent == "IMG_0002.png")
        #expect(try Data(contentsOf: squatter) == Data("someone else's file".utf8))
    }

    @Test func unsupportedFileIsRejected() throws {
        let folder = try temporaryFolder()
        defer { try? FileManager.default.removeItem(at: folder) }
        let gifURL = folder.appendingPathComponent("animation.jpg")
        try Data("GIF89a not really".utf8).write(to: gifURL)

        #expect(throws: ScrubError.unsupportedFormat) {
            try Scrubber.cleanImage(at: gifURL)
        }
    }

    // MARK: - Helpers

    /// Where the pixel shown at an output position lives in the stored grid,
    /// following the EXIF 2.3 definition of each orientation value.
    private func storedPosition(outputColumn x: Int, outputRow y: Int, orientation: CGImagePropertyOrientation,
                                width w: Int, height h: Int) -> (column: Int, row: Int) {
        switch orientation {
        case .up: (x, y)
        case .upMirrored: (w - 1 - x, y)
        case .down: (w - 1 - x, h - 1 - y)
        case .downMirrored: (x, h - 1 - y)
        case .leftMirrored: (y, x)
        case .right: (y, h - 1 - x)
        case .rightMirrored: (w - 1 - y, h - 1 - x)
        case .left: (w - 1 - y, x)
        }
    }

    private func expectNoMetadataProperties(in data: Data) throws {
        let source = try #require(CGImageSourceCreateWithData(data as CFData, nil))
        let properties = try #require(CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any])
        for group in Self.forbiddenPropertyGroups where group != kCGImagePropertyTIFFDictionary {
            #expect(properties[group] == nil, "\(group) still present")
        }
        // For HEIC, ImageIO reports a {TIFF} group that it derives from the
        // container's structure (tile grid, no rotation). Nothing is stored;
        // anything beyond those derived keys would be real metadata.
        let tiff = properties[kCGImagePropertyTIFFDictionary] as? [CFString: Any] ?? [:]
        let derivedTIFFKeys: Set<CFString> = [kCGImagePropertyTIFFOrientation, kCGImagePropertyTIFFTileWidth,
                                              kCGImagePropertyTIFFTileLength]
        #expect(Set(tiff.keys).isSubset(of: derivedTIFFKeys), "{TIFF} carries \(tiff.keys)")
        #expect(tiff[kCGImagePropertyTIFFOrientation] as? UInt32 ?? 1 == 1)
        let orientation = properties[kCGImagePropertyOrientation] as? UInt32 ?? 1
        #expect(orientation == 1)
        #expect(properties[kCGImagePropertyDPIWidth] == nil)
        let containerProperties = CGImageSourceCopyProperties(source, nil) as? [CFString: Any] ?? [:]
        #expect(containerProperties[kCGImagePropertyExifDictionary] == nil)
    }

    private func expectHasMetadataProperties(_ data: Data) throws -> Bool {
        let source = try #require(CGImageSourceCreateWithData(data as CFData, nil))
        let properties = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any] ?? [:]
        return properties[kCGImagePropertyGPSDictionary] != nil
    }

    private func expectColor(_ actual: Fixtures.RGB, isApproximately expected: Fixtures.RGB, _ label: String) {
        let tolerance = 40
        let close = abs(Int(actual.red) - Int(expected.red)) <= tolerance
            && abs(Int(actual.green) - Int(expected.green)) <= tolerance
            && abs(Int(actual.blue) - Int(expected.blue)) <= tolerance
        #expect(close, "\(label): got \(actual), expected about \(expected)")
    }
}

func temporaryFolder() throws -> URL {
    let folder = FileManager.default.temporaryDirectory.appendingPathComponent("pixelonly-tests-\(UUID().uuidString)")
    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    return folder
}
