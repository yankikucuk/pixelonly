import CoreGraphics
import Foundation
import ImageIO

/// Encodes a freshly rendered bitmap into the requested container.
///
/// No metadata dictionary is passed to ImageIO; the only option is the
/// compression quality for the lossy formats. Whatever ImageIO still adds on
/// its own is removed afterwards by the container sanitizers.
enum ImageEncoder {
    /// Quality for JPEG and HEIC re-encoding. High enough that the generation
    /// loss of a second compression pass is not visible.
    static let lossyQuality = 0.95

    static func encode(_ image: CGImage, as format: ImageFormat) throws -> Data {
        let output = NSMutableData()
        guard
            let destination = CGImageDestinationCreateWithData(
                output, format.utType.identifier as CFString, 1, nil
            )
        else {
            throw ScrubError.encodingFailed
        }
        var options: [CFString: Any] = [:]
        if format != .png {
            options[kCGImageDestinationLossyCompressionQuality] = lossyQuality
        }
        CGImageDestinationAddImage(destination, image, options as CFDictionary)
        guard CGImageDestinationFinalize(destination) else {
            throw ScrubError.encodingFailed
        }
        return output as Data
    }
}
