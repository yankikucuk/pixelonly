import Foundation
import ImageIO

/// The public entry point: turns one source image into a clean copy.
///
/// The pipeline is decode → redraw upright pixels into a new bitmap → encode in
/// the source's format → strip what the encoder added on its own → write a new
/// file without extended attributes (see `OutputWriter`). The source file is
/// never modified.
public enum Scrubber {
    /// A cleaned image held in memory, ready to be written.
    public struct CleanImage: Sendable {
        /// The format of both the source and the cleaned bytes.
        public let format: ImageFormat
        /// The complete cleaned file.
        public let data: Data
    }

    /// Reads `sourceURL` and returns the cleaned image bytes.
    public static func cleanImage(at sourceURL: URL) throws -> CleanImage {
        // Mapped rather than copied, so large files do not double in memory.
        try cleanImage(data: Data(contentsOf: sourceURL, options: .mappedIfSafe))
    }

    /// Cleans image bytes. The format is detected from the bytes themselves
    /// and the output is written in that same format.
    public static func cleanImage(data sourceData: Data) throws -> CleanImage {
        guard let format = ImageFormat.detect(header: sourceData.prefix(ImageFormat.headerLength)) else {
            throw ScrubError.unsupportedFormat
        }
        // The hint keeps ImageIO from guessing a different decoder.
        let sourceOptions = [kCGImageSourceTypeIdentifierHint: format.utType.identifier] as CFDictionary
        guard let source = CGImageSourceCreateWithData(sourceData as CFData, sourceOptions) else {
            throw ScrubError.unreadableImage
        }
        let pixels = try PixelRenderer.renderUprightImage(from: source, outputFormat: format)
        let encoded = try ImageEncoder.encode(pixels, as: format)
        let sanitized =
            switch format {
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
    /// A number is taken only once the cleaned bytes are safely on disk, so a
    /// file that fails to decode or write does not leave a gap in the sequence.
    @discardableResult
    public static func cleanAndSave(_ sourceURL: URL, namer: inout SequentialNamer) throws -> URL {
        // ImageIO hands back autoreleased objects; draining them per image
        // keeps memory flat across large batches.
        try autoreleasepool {
            let cleaned = try cleanImage(at: sourceURL)
            return try OutputWriter.write(cleaned, namer: &namer)
        }
    }
}
