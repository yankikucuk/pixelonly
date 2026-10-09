import Foundation

/// Hands out `IMG_0001`, `IMG_0002`, … file names inside one output folder.
///
/// Numbering continues after the highest `IMG_<number>` file already in the
/// folder (whatever its extension), so running the app twice into the same
/// folder never overwrites earlier results. Numbers are padded to four digits
/// and simply grow past `IMG_9999`.
public struct SequentialNamer: Sendable {
    /// The fixed start of every output name.
    public static let prefix = "IMG_"
    /// Numbers are zero-padded to at least this many digits.
    public static let minimumDigits = 4
    /// Longer numbers in existing names are ignored, so a stray name such as
    /// `IMG_99999999999999999999` cannot push the counter towards overflow.
    public static let maximumDigits = 9

    /// The folder names are handed out for.
    public let outputDirectory: URL
    private var nextNumber: Int

    /// Scans `outputDirectory` for existing `IMG_<number>` files.
    public init(outputDirectory: URL) throws {
        self.outputDirectory = outputDirectory
        let existingNames = try FileManager.default.contentsOfDirectory(atPath: outputDirectory.path)
        let highestNumber = existingNames.compactMap(Self.sequenceNumber(inFileName:)).max() ?? 0
        nextNumber = highestNumber + 1
    }

    /// The number encoded in a name like `IMG_0042.jpg`, or `nil` for any
    /// other file name.
    public static func sequenceNumber(inFileName fileName: String) -> Int? {
        let stem = (fileName as NSString).deletingPathExtension
        guard stem.hasPrefix(prefix) else { return nil }
        let digits = stem.dropFirst(prefix.count)
        guard !digits.isEmpty, digits.count <= maximumDigits, digits.allSatisfy(\.isASCII),
            digits.allSatisfy(\.isNumber)
        else {
            return nil
        }
        return Int(digits)
    }

    /// Returns the next free file URL for `format` and advances the counter.
    ///
    /// The existence check guards against files that appeared after the scan.
    public mutating func reserveNextURL(for format: ImageFormat) -> URL {
        while true {
            let number = String(nextNumber)
            let padding = String(repeating: "0", count: max(0, Self.minimumDigits - number.count))
            let candidate =
                outputDirectory
                .appendingPathComponent(Self.prefix + padding + number)
                .appendingPathExtension(format.fileExtension)
            nextNumber += 1
            if !FileManager.default.fileExists(atPath: candidate.path) {
                return candidate
            }
        }
    }
}
