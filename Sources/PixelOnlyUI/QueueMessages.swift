import Foundation

/// The short status lines shown under the queue. Kept apart from the model so
/// the wording lives in one place and is easy to test and, later, localise.
enum QueueMessages {
    static func added(_ added: Int, duplicates: Int, skipped: Int) -> String {
        var parts = ["Added \(count(added, "image"))."]
        if duplicates > 0 {
            parts.append("\(count(duplicates, "image")) already in the list.")
        }
        if skipped > 0 {
            parts.append("Skipped \(count(skipped, "file")) that \(skipped == 1 ? "is" : "are") not JPEG, PNG or HEIC.")
        }
        return parts.joined(separator: " ")
    }

    static func addedFromWatchedFolder(_ added: Int) -> String {
        "Added \(count(added, "new image")) from the watched folder."
    }

    static func removedVanished(_ removed: Int) -> String {
        "Removed \(count(removed, "image")) deleted or moved out of the watched folder."
    }

    static func runSummary(_ tally: RunTally) -> String {
        var summary = "Saved \(count(tally.saved, "clean image"))"
        if tally.failed > 0 {
            summary += ", \(tally.failed) failed"
        }
        if tally.vanished > 0 {
            let verb = tally.vanished == 1 ? "it was" : "they were"
            summary += ", \(tally.vanished) removed because \(verb) deleted from the watched folder"
        }
        return summary + "."
    }

    static func outputFolderUnreadable(_ error: any Error) -> String {
        "Cannot read the output folder: \(error.localizedDescription)"
    }

    static let watchConflict =
        "The watched folder is the output folder or inside it, so nothing new will be added. "
        + "Choose a different folder for one of them."

    /// "1 image", "3 images".
    static func count(_ number: Int, _ noun: String) -> String {
        "\(number) \(noun)\(number == 1 ? "" : "s")"
    }
}
