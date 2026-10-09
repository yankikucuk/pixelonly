import Foundation

/// Turns whatever the user dropped or picked (files and folders) into the list
/// of images to clean.
public enum ImageCollector {
    /// The outcome of collecting: supported images in a stable order, and how
    /// many other files were left out.
    public struct Collection: Sendable {
        /// Supported images, canonical, without repeats, in Finder name order.
        public var images: [URL] = []
        /// Files left out because they are not JPEG, PNG or HEIC.
        public var skippedCount = 0
    }

    /// Expands folders recursively (hidden files and packages are ignored),
    /// drops repeated files, keeps files whose bytes are JPEG, PNG or HEIC,
    /// and sorts them the way
    /// Finder does so `IMG_0001` goes to the first file by name.
    public static func collect(from urls: [URL]) -> Collection {
        var collection = Collection()
        var candidates: [URL] = []
        for url in urls {
            if isDirectory(url) {
                candidates.append(contentsOf: regularFiles(inside: url))
            } else {
                candidates.append(url)
            }
        }
        // A file can arrive twice, for example when it is dropped together
        // with the folder that contains it.
        var seenPaths = Set<String>()
        for candidate in candidates.map(\.canonicalFileURL) where seenPaths.insert(candidate.path).inserted {
            if (try? ImageFormat.detect(at: candidate)) != nil {
                collection.images.append(candidate)
            } else {
                collection.skippedCount += 1
            }
        }
        collection.images.sort { $0.path.localizedStandardCompare($1.path) == .orderedAscending }
        return collection
    }

    private static func isDirectory(_ url: URL) -> Bool {
        (try? url.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) == true
    }

    private static func regularFiles(inside folder: URL) -> [URL] {
        let keys: [URLResourceKey] = [.isRegularFileKey]
        guard
            let enumerator = FileManager.default.enumerator(
                at: folder,
                includingPropertiesForKeys: keys,
                options: [.skipsHiddenFiles, .skipsPackageDescendants]
            )
        else {
            return []
        }
        return enumerator.compactMap { $0 as? URL }.filter { url in
            (try? url.resourceValues(forKeys: Set(keys)).isRegularFile) == true
        }
    }
}
