import SwiftUI

/// A labelled folder path with trailing buttons, used for the output and the
/// watched folder.
struct FolderRow<Actions: View>: View {
    let title: LocalizedStringKey
    let systemImage: String
    let folder: URL?
    /// Shown instead of the path when no folder is set.
    let placeholder: LocalizedStringKey
    @ViewBuilder let actions: Actions

    var body: some View {
        HStack {
            Label(title, systemImage: systemImage)
                .foregroundStyle(.secondary)
            if let folder {
                let path = folder.path(percentEncoded: false)
                Text(path)
                    .lineLimit(1)
                    .truncationMode(.middle)
                    .help(path)
            } else {
                Text(placeholder)
                    .foregroundStyle(.tertiary)
            }
            Spacer()
            actions
        }
    }
}
