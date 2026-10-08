import Darwin
import Foundation

/// Removes file-system level metadata that macOS can attach to a new file.
///
/// Extended attributes such as `com.apple.quarantine`, `com.apple.provenance`,
/// Finder tags or "where from" records live outside the image bytes but still
/// travel with the file when it is copied, zipped or AirDropped.
enum FileAttributeCleaner {
    static func removeExtendedAttributes(at url: URL) {
        url.withUnsafeFileSystemRepresentation { path in
            guard let path else { return }
            for name in attributeNames(atPath: path) {
                removexattr(path, name, XATTR_NOFOLLOW)
            }
        }
    }

    static func attributeNames(at url: URL) -> [String] {
        url.withUnsafeFileSystemRepresentation { path in
            guard let path else { return [] }
            return attributeNames(atPath: path)
        }
    }

    private static func attributeNames(atPath path: UnsafePointer<CChar>) -> [String] {
        let size = listxattr(path, nil, 0, XATTR_NOFOLLOW)
        guard size > 0 else { return [] }
        var buffer = [CChar](repeating: 0, count: size)
        let written = listxattr(path, &buffer, size, XATTR_NOFOLLOW)
        guard written > 0 else { return [] }
        // The list is a run of zero-terminated names.
        return buffer[0..<written]
            .split(separator: 0)
            .map { String(decoding: $0.map { UInt8(bitPattern: $0) }, as: UTF8.self) }
    }
}
