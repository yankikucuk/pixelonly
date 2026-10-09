import Foundation

/// Rewrites a PNG stream keeping only the chunks needed to decode and colour
/// the picture.
///
/// ImageIO writes an `eXIf` chunk (image size) even when it is given no
/// metadata, so the encoded output is filtered with an allowlist. Text chunks,
/// timestamps, physical pixel size (DPI), EXIF, Apple's `iDOT`, C2PA and
/// anything unknown are dropped, as are any bytes after `IEND`.
enum PNGSanitizer {
    static let signature: [UInt8] = [0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A]

    /// Chunks that describe pixels or how their colours are to be shown.
    static let keptChunkTypes: Set<String> = [
        "IHDR", "PLTE", "IDAT", "IEND",  // image header, palette, pixel data, end
        "tRNS",  // transparency for palette and key-colour images
        "iCCP", "sRGB", "gAMA", "cHRM", "cICP", "sBIT",  // colour interpretation
    ]

    static func sanitize(_ data: Data) throws -> Data {
        var output = Data(signature)
        try walkChunks(of: data) { type, chunkRange in
            if keptChunkTypes.contains(type) {
                output.append(data[chunkRange])
            }
        }
        return output
    }

    /// Lists chunk types in file order, used by tests and diagnostics.
    static func chunkTypes(of data: Data) throws -> [String] {
        var types: [String] = []
        try walkChunks(of: data) { type, _ in types.append(type) }
        return types
    }

    /// Calls `visit` for every chunk up to and including `IEND`. The range
    /// covers the whole chunk: length, type, data and CRC.
    private static func walkChunks(of data: Data, visit: (_ type: String, _ chunkRange: Range<Int>) -> Void) throws {
        let bytes = [UInt8](data)
        guard bytes.starts(with: signature) else {
            throw ScrubError.malformedContainer("missing PNG signature")
        }
        let base = data.startIndex
        var position = signature.count
        while position + 12 <= bytes.count {
            let length =
                Int(bytes[position]) << 24 | Int(bytes[position + 1]) << 16
                | Int(bytes[position + 2]) << 8 | Int(bytes[position + 3])
            let type = String(decoding: bytes[(position + 4)..<(position + 8)], as: UTF8.self)
            let chunkEnd = position + 12 + length
            guard chunkEnd <= bytes.count else {
                throw ScrubError.malformedContainer("PNG chunk \(type) runs past the end of the file")
            }
            visit(type, (base + position)..<(base + chunkEnd))
            if type == "IEND" {
                return
            }
            position = chunkEnd
        }
        throw ScrubError.malformedContainer("missing PNG IEND chunk")
    }
}
