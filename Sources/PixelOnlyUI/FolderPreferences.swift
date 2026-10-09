import Foundation

/// The output and watched folders, remembered between launches.
///
/// Wraps `UserDefaults` so tests can pass an isolated suite instead of the
/// app's real settings.
public struct FolderPreferences {
    private static let outputFolderKey = "outputFolderPath"
    private static let watchedFolderKey = "watchedFolderPath"

    private let defaults: UserDefaults

    /// - Parameter defaults: Where the folders are stored; the app uses
    ///   `.standard`, tests an isolated suite.
    public init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
    }

    /// Where cleaned images are saved; `nil` until the user picks a folder
    /// or when the saved folder no longer exists.
    var outputFolder: URL? {
        get { folder(forKey: Self.outputFolderKey) }
        nonmutating set { defaults.set(newValue?.path, forKey: Self.outputFolderKey) }
    }

    /// The folder whose new images are queued automatically; `nil` when
    /// watching is off or the saved folder no longer exists.
    var watchedFolder: URL? {
        get { folder(forKey: Self.watchedFolderKey) }
        nonmutating set { defaults.set(newValue?.path, forKey: Self.watchedFolderKey) }
    }

    private func folder(forKey key: String) -> URL? {
        guard let path = defaults.string(forKey: key) else { return nil }
        var isDirectory: ObjCBool = false
        guard FileManager.default.fileExists(atPath: path, isDirectory: &isDirectory), isDirectory.boolValue else {
            return nil
        }
        return URL(fileURLWithPath: path, isDirectory: true)
    }
}
