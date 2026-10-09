import Darwin
import Foundation

/// Writes cleaned images into the output folder safely.
///
/// The bytes go to a hidden temporary file in the output folder first and are
/// then renamed to their `IMG_` name in one atomic step that refuses to replace
/// an existing file. A crash or a full disk therefore never leaves a
/// half-written `IMG_` file behind, and nothing is ever overwritten, even if
/// another program creates the same name at the same moment.
enum OutputWriter {
    static func write(_ image: Scrubber.CleanImage, namer: inout SequentialNamer) throws -> URL {
        let temporaryURL = namer.outputDirectory
            .appendingPathComponent(".pixelonly-\(UUID().uuidString)")
            .appendingPathExtension("tmp")
        try image.data.write(to: temporaryURL, options: .withoutOverwriting)
        // Removes the temporary file if anything below fails; after a
        // successful rename there is nothing left to remove.
        defer { try? FileManager.default.removeItem(at: temporaryURL) }
        FileAttributeCleaner.removeExtendedAttributes(at: temporaryURL)

        while true {
            let destination = namer.reserveNextURL(for: image.format)
            if try renameWithoutReplacing(temporaryURL, to: destination) {
                return destination
            }
            // The name was taken after the namer checked it; try the next one.
        }
    }

    /// Renames `source` to `destination` unless `destination` exists.
    /// Returns `false` when it exists; throws for any other failure.
    private static func renameWithoutReplacing(_ source: URL, to destination: URL) throws -> Bool {
        let result = source.withUnsafeFileSystemRepresentation { sourcePath in
            destination.withUnsafeFileSystemRepresentation { destinationPath in
                guard let sourcePath, let destinationPath else {
                    errno = EINVAL
                    return Int32(-1)
                }
                return renamex_np(sourcePath, destinationPath, UInt32(RENAME_EXCL))
            }
        }
        if result == 0 {
            return true
        }
        if errno == EEXIST {
            return false
        }
        throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO)
    }
}
