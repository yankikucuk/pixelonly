import Foundation

/// Rewrites a JPEG stream keeping only the segments needed to decode and colour
/// the picture.
///
/// ImageIO adds a JFIF header, an EXIF block (image size) and a Photoshop/IPTC
/// block even when it is given no metadata, so the encoded output is filtered
/// with an allowlist: anything not listed here is dropped, including every
/// application segment except the ICC colour profile, comments, and any bytes
/// after the end-of-image marker.
enum JPEGSanitizer {
    /// One marker segment as found in the stream, used by tests and diagnostics.
    struct Segment: Equatable {
        let marker: UInt8
        /// For APPn segments, the identifier string at the start of the payload
        /// (for example `ICC_PROFILE` or `Exif`).
        let identifier: String?
    }

    static func sanitize(_ data: Data) throws -> Data {
        var output = Data([0xFF, 0xD8])
        try walkSegments(of: data) { marker, segmentRange, entropyRange in
            if shouldKeep(marker: marker, payload: data[segmentRange]) {
                output.append(0xFF)
                output.append(marker)
                output.append(data[segmentRange])
                if let entropyRange {
                    output.append(data[entropyRange])
                }
            }
        }
        output.append(contentsOf: [0xFF, 0xD9])
        return output
    }

    /// Lists the marker segments between start-of-image and end-of-image.
    static func segments(of data: Data) throws -> [Segment] {
        var segments: [Segment] = []
        try walkSegments(of: data) { marker, segmentRange, _ in
            let isApplicationSegment = (0xE0...0xEF).contains(marker)
            let identifier = isApplicationSegment ? applicationIdentifier(data[segmentRange]) : nil
            segments.append(Segment(marker: marker, identifier: identifier))
        }
        return segments
    }

    // MARK: - Allowlist

    private static func shouldKeep(marker: UInt8, payload: Data) -> Bool {
        switch marker {
        case 0xDB, 0xC4, 0xCC, 0xDD, 0xDA, 0xDC:
            // Quantisation and Huffman tables, arithmetic conditioning,
            // restart interval, start of scan, number of lines.
            return true
        case 0xC0...0xCF:
            // Start-of-frame variants. 0xC4 and 0xCC are tables, handled above;
            // 0xC8 is reserved for JPEG extensions and never needed.
            return marker != 0xC8
        case 0xE2:
            // APP2 is kept only for the ICC colour profile; it also carries
            // multi-picture (MPF) indexes, which are dropped.
            return applicationIdentifier(payload) == "ICC_PROFILE"
        case 0xEE:
            // The Adobe APP14 segment states how colour channels are encoded,
            // which decoders need for CMYK and some RGB files.
            return applicationIdentifier(payload) == "Adobe"
        default:
            // Every other APPn (JFIF, EXIF, XMP, Photoshop, IPTC, FlashPix,
            // maker data, …), comments and extension markers.
            return false
        }
    }

    /// The zero-terminated ASCII tag that opens an APPn payload.
    private static func applicationIdentifier(_ segment: Data) -> String {
        // Skip the two length bytes; read up to the first zero byte.
        let payload = segment.dropFirst(2).prefix(32)
        let tag = payload.prefix { $0 != 0 }
        return String(decoding: tag, as: UTF8.self)
    }

    // MARK: - Stream walking

    /// Calls `visit` for every marker segment after SOI and stops at EOI.
    ///
    /// `segmentRange` covers the length field and payload (everything after the
    /// two marker bytes). For start-of-scan segments `entropyRange` covers the
    /// compressed image data that follows, up to the next real marker.
    private static func walkSegments(
        of data: Data,
        visit: (_ marker: UInt8, _ segmentRange: Range<Int>, _ entropyRange: Range<Int>?) throws -> Void
    ) throws {
        let bytes = [UInt8](data)
        guard bytes.count >= 4, bytes[0] == 0xFF, bytes[1] == 0xD8 else {
            throw ScrubError.malformedContainer("missing JPEG start marker")
        }
        let base = data.startIndex
        var position = 2
        while position < bytes.count {
            guard bytes[position] == 0xFF else {
                throw ScrubError.malformedContainer("expected a JPEG marker at byte \(position)")
            }
            // Any number of 0xFF fill bytes may precede the marker code.
            while position < bytes.count, bytes[position] == 0xFF {
                position += 1
            }
            guard position < bytes.count else { break }
            let marker = bytes[position]
            position += 1

            if marker == 0xD9 {
                return  // End of image; trailing bytes are deliberately ignored.
            }
            if isStandalone(marker) {
                continue
            }
            guard position + 2 <= bytes.count else {
                throw ScrubError.malformedContainer("truncated JPEG segment")
            }
            let length = Int(bytes[position]) << 8 | Int(bytes[position + 1])
            let segmentEnd = position + length
            guard length >= 2, segmentEnd <= bytes.count else {
                throw ScrubError.malformedContainer("JPEG segment runs past the end of the file")
            }
            let segmentRange = (base + position)..<(base + segmentEnd)
            position = segmentEnd

            if marker == 0xDA {
                let entropyEnd = endOfEntropyData(in: bytes, from: position)
                try visit(marker, segmentRange, (base + position)..<(base + entropyEnd))
                position = entropyEnd
            } else {
                try visit(marker, segmentRange, nil)
            }
        }
        throw ScrubError.malformedContainer("missing JPEG end marker")
    }

    /// Markers that have no length field: TEM and the restart markers.
    private static func isStandalone(_ marker: UInt8) -> Bool {
        marker == 0x01 || (0xD0...0xD7).contains(marker)
    }

    /// Scans compressed data until a marker that is not a stuffed zero byte or
    /// a restart marker, which both belong to the scan itself.
    private static func endOfEntropyData(in bytes: [UInt8], from start: Int) -> Int {
        var position = start
        while position + 1 < bytes.count {
            if bytes[position] == 0xFF {
                let next = bytes[position + 1]
                let belongsToScan = next == 0x00 || next == 0xFF || (0xD0...0xD7).contains(next)
                if !belongsToScan {
                    return position
                }
            }
            position += 1
        }
        return bytes.count
    }
}
