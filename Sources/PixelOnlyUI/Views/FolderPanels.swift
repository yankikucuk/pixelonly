import AppKit
import UniformTypeIdentifiers

/// The open panels the window shows. Each returns what the user picked, or
/// nothing when the panel was cancelled.
@MainActor
enum FolderPanels {
    /// Images and folders to add to the list.
    static func chooseImages() -> [URL] {
        let panel = NSOpenPanel()
        panel.allowsMultipleSelection = true
        panel.canChooseDirectories = true
        panel.canChooseFiles = true
        panel.allowedContentTypes = [.jpeg, .png, .heic, .heif, .folder]
        panel.message = "Choose images, or folders that contain images."
        return panel.runModal() == .OK ? panel.urls : []
    }

    /// The folder cleaned images are saved into.
    static func chooseOutputFolder() -> URL? {
        let panel = folderPanel(
            prompt: "Use Folder",
            message: "Clean images are saved here as IMG_0001, IMG_0002, …"
        )
        panel.canCreateDirectories = true
        return panel.runModal() == .OK ? panel.url : nil
    }

    /// The folder whose new images are queued automatically.
    static func chooseWatchedFolder() -> URL? {
        let panel = folderPanel(
            prompt: "Watch Folder",
            message: "New JPG, PNG or HEIC images that appear in this folder are added to the list."
        )
        return panel.runModal() == .OK ? panel.url : nil
    }

    private static func folderPanel(prompt: String, message: String) -> NSOpenPanel {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.prompt = prompt
        panel.message = message
        return panel
    }
}
