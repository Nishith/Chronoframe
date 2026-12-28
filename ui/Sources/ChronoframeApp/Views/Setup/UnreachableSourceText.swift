import Foundation
#if canImport(ChronoframeAppCore)
import ChronoframeAppCore
#endif

/// What Setup, the menus and the Run screen say about a saved source folder
/// that can't be reached (chronoframe-planning#127).
enum UnreachableSourceText {
    /// The mark on the folder's row.
    static func rowStatus(_ folder: UnreachableSourceFolder) -> String {
        folder.isInTrash
            ? String(localized: "Can't be reached. It is in the Trash.", bundle: .module)
            : String(localized: "Can't be reached", bundle: .module)
    }

    /// The launch message for a saved folder found in the Trash. A folder still
    /// listed comes back by itself once it is put back; any other was dropped and
    /// has to be chosen again.
    static func trashedMessage(path: String, isListed: Bool) -> String {
        AppLocalization.format(
            isListed
                ? "“%@” is in the Trash. Put it back and Chronoframe will use it again."
                : "“%@” is in the Trash, so Chronoframe stopped using it. Put it back, then choose it again.",
            URL(fileURLWithPath: path).lastPathComponent
        )
    }

    static func badge(_ folders: [UnreachableSourceFolder]) -> String {
        folders.count == 1
            ? String(localized: "Folder can't be reached", bundle: .module)
            : String(localized: "Folders can't be reached", bundle: .module)
    }

    static func nextStep(_ folders: [UnreachableSourceFolder]) -> String {
        if folders.count == 1 {
            return AppLocalization.format("Reconnect or remove “%@”", folders[0].name)
        }
        return String(localized: "Reconnect or remove the folders that can't be reached", bundle: .module)
    }

    /// Why nothing can be previewed or copied; nil when every folder is there.
    static func blockMessage(_ folders: [UnreachableSourceFolder]) -> String? {
        guard let first = folders.first else { return nil }
        if folders.count == 1 {
            return AppLocalization.format(
                first.isInTrash
                    ? "“%@” is in the Trash. Put it back or remove it from the list to see a preview."
                    : "“%@” can't be reached. Reconnect it or remove it from the list to see a preview.",
                first.name
            )
        }
        return AppLocalization.format(
            "These folders can't be reached: %@. Reconnect them or remove them from the list to see a preview.",
            folders.map(\.name).joined(separator: ", ")
        )
    }
}
