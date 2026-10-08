import Foundation
import ImageIO

/// The public entry point: turns one source image into a clean copy.
///
/// The pipeline is decode → redraw upright pixels into a new bitmap → encode in
/// the source's format → strip what the encoder added on its own → write a new
/// file without extended attributes. The source file is never modified.
public enum Scrubber {
    /// A cleaned image held in memory, ready to be written.
    public struct CleanImage: Sendable {
        public let format: ImageFormat
        public let data: Data
    }

    /// Reads `sourceURL` and returns the cleaned image bytes.
    public static func cleanImage(at sourceURL: URL) throws -> CleanImage {
        guard let format = try ImageFormat.detect(at: sourceURL) else {
            throw ScrubError.unsupportedFormat
        }
        let sourceData = try Data(contentsOf: sourceURL)
        return try cleanImage(data: sourceData, format: format)
    }

    /// Cleans image bytes whose format is already known.
    public static func cleanImage(data sourceData: Data, format: ImageFormat) throws -> CleanImage {
        // Format hints are not passed: the bytes were already sniffed.
        guard let source = CGImageSourceCreateWithData(sourceData as CFData, nil) else {
            throw ScrubError.unreadableImage
        }
        let pixels = try PixelRenderer.renderUprightImage(from: source, outputFormat: format)
        let encoded = try ImageEncoder.encode(pixels, as: format)
        let sanitized = switch format {
        case .jpeg: try JPEGSanitizer.sanitize(encoded)
        case .png: try PNGSanitizer.sanitize(encoded)
        // ImageIO writes HEIC with structural boxes and the colour profile
        // only; the test suite pins that behaviour down.
        case .heic: encoded
        }
        return CleanImage(format: format, data: sanitized)
    }

    /// Cleans `sourceURL` and writes the result under the next sequential name.
    ///
    /// A number is consumed only when cleaning succeeded, so a failed file does
    /// not leave a gap in the sequence.
    @discardableResult
    public static func cleanAndSave(_ sourceURL: URL, namer: inout SequentialNamer) throws -> URL {
        let cleaned = try cleanImage(at: sourceURL)
        let destination = namer.reserveNextURL(for: cleaned.format)
        try cleaned.data.write(to: destination, options: .withoutOverwriting)
        FileAttributeCleaner.removeExtendedAttributes(at: destination)
        return destination
    }
}
