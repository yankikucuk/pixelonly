import Foundation

/// One spelling per file, so the same file is always recognised as the same.
///
/// Paths reach the app from drag and drop, the open panel, saved settings and
/// FSEvents. FSEvents reports real paths (`/private/var/…`, symbolic links
/// resolved), while the others may not. Every path the app compares is
/// therefore passed through `canonicalFileURL` first.
///
/// `URL.resolvingSymlinksInPath()` and `URL.standardizedFileURL` are not
/// used: both drop a leading `/private` when the shorter path exists, so a
/// folder (which exists) and a deleted file inside it (which does not) would
/// end up spelled differently. `URL.standardized` only removes `.` and `..`
/// and never looks at the disk.
extension URL {
    /// The real absolute path of an existing file or folder, or the
    /// standardised path when it does not exist (yet).
    public var canonicalFileURL: URL {
        guard let resolved = realpath(standardized.path, nil) else {
            return standardized
        }
        defer { free(resolved) }
        return URL(fileURLWithPath: String(cString: resolved), isDirectory: hasDirectoryPath)
    }

    /// Whether this URL is `ancestor` itself or lies somewhere below it.
    /// Both URLs are compared as given; canonicalise them first if needed.
    public func isAtOrBelow(_ ancestor: URL) -> Bool {
        let path = standardized.path
        let ancestorPath = ancestor.standardized.path
        if path == ancestorPath {
            return true
        }
        let prefix = ancestorPath.hasSuffix("/") ? ancestorPath : ancestorPath + "/"
        return path.hasPrefix(prefix)
    }
}
