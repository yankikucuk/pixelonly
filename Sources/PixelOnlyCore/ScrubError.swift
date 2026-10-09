import Foundation

/// Everything that can go wrong while cleaning one image.
public enum ScrubError: LocalizedError, Equatable, Sendable {
    /// The file is not a JPEG, PNG or HEIC image.
    case unsupportedFormat
    /// ImageIO could not decode the pixel data.
    case unreadableImage
    /// A drawing surface for the cleaned pixels could not be created.
    case renderingFailed
    /// ImageIO could not encode the cleaned pixels.
    case encodingFailed
    /// The encoded output did not have the expected container structure.
    case malformedContainer(String)

    /// A one-line explanation shown next to the failed image.
    public var errorDescription: String? {
        switch self {
        case .unsupportedFormat: "Not a JPEG, PNG or HEIC image."
        case .unreadableImage: "The image data could not be decoded."
        case .renderingFailed: "The pixels could not be redrawn."
        case .encodingFailed: "The cleaned image could not be encoded."
        case .malformedContainer(let detail): "Unexpected file structure: \(detail)"
        }
    }
}
