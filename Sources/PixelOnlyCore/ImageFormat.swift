import Foundation
import UniformTypeIdentifiers

/// The image container formats PixelOnly reads and writes.
///
/// The format is always detected from the file's leading bytes, never from its
/// extension, so a HEIC file renamed to `.jpg` is still handled as HEIC and the
/// cleaned copy gets the extension that matches its real contents.
public enum ImageFormat: String, CaseIterable, Sendable {
    case jpeg
    case png
    case heic

    /// Lowercase extension used for cleaned output files.
    public var fileExtension: String {
        switch self {
        case .jpeg: "jpg"
        case .png: "png"
        case .heic: "heic"
        }
    }

    /// Uniform type handed to ImageIO when encoding.
    public var utType: UTType {
        switch self {
        case .jpeg: .jpeg
        case .png: .png
        case .heic: .heic
        }
    }

    /// How many leading bytes `detect(header:)` needs at most.
    public static let headerLength = 64

    /// Detects the format of the file at `url` by reading its first bytes.
    ///
    /// Returns `nil` when the file is readable but is not JPEG, PNG or HEIC.
    public static func detect(at url: URL) throws -> ImageFormat? {
        let handle = try FileHandle(forReadingFrom: url)
        defer { try? handle.close() }
        let header = try handle.read(upToCount: headerLength) ?? Data()
        return detect(header: header)
    }

    /// Detects the format from the leading bytes of a file.
    public static func detect(header: Data) -> ImageFormat? {
        let bytes = [UInt8](header)
        if bytes.starts(with: [0xFF, 0xD8, 0xFF]) {
            return .jpeg
        }
        if bytes.starts(with: [0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A]) {
            return .png
        }
        if isHEIC(bytes) {
            return .heic
        }
        return nil
    }

    /// HEIC files start with an ISO-BMFF `ftyp` box whose major or compatible
    /// brands name an HEVC image brand. A bare `mif1` brand is not enough on its
    /// own because AVIF files carry it too.
    private static func isHEIC(_ bytes: [UInt8]) -> Bool {
        guard bytes.count >= 16, Array(bytes[4..<8]) == Array("ftyp".utf8) else {
            return false
        }
        let heicBrands: Set<String> = ["heic", "heix", "heim", "heis", "hevc", "hevx"]
        let boxSize = Int(bytes[0]) << 24 | Int(bytes[1]) << 16 | Int(bytes[2]) << 8 | Int(bytes[3])
        let boxEnd = min(max(boxSize, 16), bytes.count)
        // Major brand sits at offset 8; compatible brands follow the 4-byte minor version.
        var brandOffsets = [8]
        brandOffsets.append(contentsOf: stride(from: 16, to: boxEnd - 3, by: 4))
        return brandOffsets.contains { offset in
            let brand = String(decoding: bytes[offset..<offset + 4], as: UTF8.self)
            return heicBrands.contains(brand)
        }
    }
}
