import Foundation
#if canImport(ChronoframeAppCore)
import ChronoframeAppCore
#endif

/// What Setup, the menus and the Run screen say about a saved source folder
/// that can't be reached (chronoframe-planning#127).
enum UnreachableSourceText {
    /// The mark on the folder's row.
    static func rowStatus(_ folder: UnreachableSourceFolder) -> String {
        if let parent = folder.unreadInside {
            return AppLocalization.format("Not read inside “%@”", parent)
        }
        if folder.overlapsDestination {
            return String(localized: "Overlaps the destination", bundle: .module)
        }
        return folder.isInTrash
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
        switch cause(of: folders) {
        case .away:
            return folders.count == 1
                ? String(localized: "Folder can't be reached", bundle: .module)
                : String(localized: "Folders can't be reached", bundle: .module)
        case .overlap:
            return folders.count == 1
                ? String(localized: "Folder overlaps the destination", bundle: .module)
                : String(localized: "Folders overlap the destination", bundle: .module)
        case .unread:
            return folders.count == 1
                ? String(localized: "Folder won't be read", bundle: .module)
                : String(localized: "Folders won't be read", bundle: .module)
        case .both:
            return String(localized: "Folders need attention", bundle: .module)
        }
    }

    /// The short value beside the folders in Setup's summaries.
    static func summaryValue(_ folders: [UnreachableSourceFolder]) -> String {
        switch cause(of: folders) {
        case .away: return String(localized: "Can't be reached", bundle: .module)
        case .overlap: return String(localized: "Overlaps the destination", bundle: .module)
        case .unread: return String(localized: "Not read", bundle: .module)
        case .both: return String(localized: "Needs attention", bundle: .module)
        }
    }

    static func nextStep(_ folders: [UnreachableSourceFolder]) -> String {
        switch cause(of: folders) {
        case .away:
            return folders.count == 1
                ? AppLocalization.format("Reconnect or remove “%@”", folders[0].name)
                : String(localized: "Reconnect or remove the folders that can't be reached", bundle: .module)
        case .overlap:
            return folders.count == 1
                ? AppLocalization.format("Remove “%@” or choose another destination", folders[0].name)
                : String(localized: "Remove the folders that overlap or choose another destination", bundle: .module)
        case .unread:
            return folders.count == 1
                ? AppLocalization.format("Remove “%@” or the folder that contains it", folders[0].name)
                : String(localized: "Remove the folders that won't be read", bundle: .module)
        case .both:
            return String(localized: "Reconnect or remove the folders that can't be used", bundle: .module)
        }
    }

    /// The tooltip of the disabled Preview button.
    static func previewHint(_ folders: [UnreachableSourceFolder]) -> String {
        switch cause(of: folders) {
        case .overlap: String(localized: "Remove the overlapping folder or choose another destination first", bundle: .module)
        case .unread: String(localized: "Remove the folder that won't be read first", bundle: .module)
        case .away, .both: String(localized: "Reconnect or remove the folder that can't be reached first", bundle: .module)
        }
    }

    /// Why nothing can be previewed or copied; nil when every folder is there.
    static func blockMessage(_ folders: [UnreachableSourceFolder]) -> String? {
        let messages = [
            awayMessage(folders.filter { !$0.overlapsDestination && $0.unreadInside == nil }),
            overlapMessage(folders.filter(\.overlapsDestination)),
            unreadMessage(folders.filter { $0.unreadInside != nil }),
        ].compactMap { $0 }
        return messages.isEmpty ? nil : messages.joined(separator: " ")
    }

    private enum Cause { case away, overlap, unread, both }

    private static func cause(of folders: [UnreachableSourceFolder]) -> Cause {
        let overlapping = folders.filter(\.overlapsDestination).count
        let unread = folders.filter { $0.unreadInside != nil }.count
        if overlapping == 0, unread == 0 { return .away }
        if overlapping == folders.count { return .overlap }
        return unread == folders.count ? .unread : .both
    }

    private static func awayMessage(_ folders: [UnreachableSourceFolder]) -> String? {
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

    private static func unreadMessage(_ folders: [UnreachableSourceFolder]) -> String? {
        guard let first = folders.first, let parent = first.unreadInside else { return nil }
        if folders.count == 1 {
            return AppLocalization.format(
                "“%@” is hidden or inside a package, so reading “%@” skips it. Remove it from the list to see a preview.",
                first.name, parent
            )
        }
        return AppLocalization.format(
            "These folders are hidden or inside a package, so they are skipped: %@. Remove them from the list to see a preview.",
            folders.map(\.name).joined(separator: ", ")
        )
    }

    private static func overlapMessage(_ folders: [UnreachableSourceFolder]) -> String? {
        guard let first = folders.first else { return nil }
        if folders.count == 1 {
            return AppLocalization.format(
                "“%@” overlaps the destination. Remove it from the list or choose another destination to see a preview.",
                first.name
            )
        }
        return AppLocalization.format(
            "These folders overlap the destination: %@. Remove them from the list or choose another destination to see a preview.",
            folders.map(\.name).joined(separator: ", ")
        )
    }
}
