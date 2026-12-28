#if canImport(ChronoframeAppCore)
import ChronoframeAppCore
#endif
import Foundation

/// The words of the Protected Folders card, its refusals and the blocked-commit line (C-09).
///
/// Every string is looked up whole through `String(localized:)`; the one count uses
/// `PluralPhrases` so a count of 1 chooses a complete singular phrase. The copy never says a file
/// is "safe to delete" and never promises more than the Trash: protection is about Deduplicate.
enum ProtectedFoldersCopy {
    static var title: String { String(localized: "Protected Folders", bundle: .module) }

    static var subtitle: String {
        String(localized: "Nothing in these folders is moved to the Trash.", bundle: .module)
    }

    static var addFolder: String { String(localized: "Add Folder…", bundle: .module) }

    static var remove: String { String(localized: "Remove", bundle: .module) }

    static var startNewList: String { String(localized: "Start a New List", bundle: .module) }

    static var startNewListTitle: String {
        String(localized: "Start a new list of protected folders?", bundle: .module)
    }

    static var startNewListMessage: String {
        String(localized: "Folders on the old list stop being protected.", bundle: .module)
    }

    static var cantFindFolder: String { String(localized: "Can't find this folder", bundle: .module) }

    static var cantCheckFolder: String { String(localized: "Can't check this folder", bundle: .module) }

    /// The review shows no folder rows, so the line names the missing or unchecked folders itself.
    static func blockedFolders(_ relativePaths: [String]) -> String {
        if relativePaths.count == 1, let only = relativePaths.first {
            return AppLocalization.format(
                "Removal is paused until “%@” is back or removed from your protected folders. Nothing was changed.",
                only,
                bundle: .module
            )
        }
        return AppLocalization.format(
            "Removal is paused until these protected folders are back or removed: %@. Nothing was changed.",
            relativePaths.joined(separator: ", "),
            bundle: .module
        )
    }

    /// The review's way to the list, which can only be changed on the start screen (D-PRF-26).
    static var showProtectedFolders: String {
        String(localized: "Show Protected Folders", bundle: .module)
    }

    static var blockedUnreadable: String {
        String(
            localized: "We couldn't read your list of protected folders, so nothing will be moved to the Trash. Nothing was changed.",
            bundle: .module
        )
    }

    static var blockedRootUnreachable: String {
        String(
            localized: "We can't reach this folder to check its protected folders, so nothing will be moved to the Trash. Nothing was changed.",
            bundle: .module
        )
    }

    /// Shown on the card in place of the rows when the Deduplicate folder cannot be reached.
    static var rootUnreachable: String {
        String(
            localized: "We can't reach this folder to check its protected folders. Plug in its drive or choose the folder again.",
            bundle: .module
        )
    }

    /// Shown when the list could not be written; the list on screen is left as it was.
    static var saveFailed: String {
        String(localized: "We couldn't save your list of protected folders. Nothing was changed.", bundle: .module)
    }

    /// Shown when the list changed after the person confirmed what to remove: nothing was removed,
    /// the review is kept, and the confirmation has to be given again for the new plan.
    static var changedBeforeCleanUp: String {
        String(
            localized: "Your protected folders changed, so nothing was moved to the Trash. Check what will be removed and confirm again.",
            bundle: .module
        )
    }

    /// VoiceOver label for a row's Remove button: it names the folder.
    static func removeLabel(relativePath: String) -> String {
        AppLocalization.format("Remove %@ from protected folders", relativePath, bundle: .module)
    }

    static func refusal(for error: DeduplicateFolderRulesError) -> String {
        switch error {
        case .outsideRoot:
            return String(localized: "Choose a folder inside the one you're cleaning up.", bundle: .module)
        case .isTheRoot:
            return String(localized: "That's the folder you're cleaning up. Choose a folder inside it.", bundle: .module)
        case .alreadyProtected:
            return String(localized: "That folder is already protected.", bundle: .module)
        case .isALink:
            return String(localized: "That's a link, not a folder. Choose the folder itself.", bundle: .module)
        case .notAFolder:
            return String(localized: "That isn't a folder.", bundle: .module)
        }
    }

    /// The line under a row that has a problem; nil for the unreadable list, which has no rows.
    static func statusLine(for problem: DeduplicateFolderRulesProblem) -> String? {
        switch problem {
        case .protectedFolderMissing:
            return cantFindFolder
        case .protectedFolderUnavailable:
            return cantCheckFolder
        case .unreadable, .rootUnreachable:
            return nil
        }
    }

    /// The one plain line that explains why removal is paused. An unreadable list or an unreachable
    /// folder wins: those are the problems that have no rows for the person to fix.
    static func blockNote(for problems: [DeduplicateFolderRulesProblem]) -> String {
        if problems.contains(.unreadable) { return blockedUnreadable }
        if problems.contains(.rootUnreachable) { return blockedRootUnreachable }
        return blockedFolders(problems.compactMap { problem in
            switch problem {
            case .protectedFolderMissing(let relativePath), .protectedFolderUnavailable(let relativePath):
                return relativePath
            case .unreadable, .rootUnreachable:
                return nil
            }
        })
    }

    /// The footer line for files kept because of a protected folder; nil when none were.
    static func keptNote(count: Int) -> String? {
        guard count > 0 else { return nil }
        return PluralPhrases.protectedFilesKept(count)
    }

    /// Every fixed string, so a test can scan the whole table for wording that overpromises.
    static var allStrings: [String] {
        [
            title, subtitle, addFolder, remove, startNewList, startNewListTitle, startNewListMessage,
            cantFindFolder, cantCheckFolder, blockedFolders(["Albums"]), blockedFolders(["Albums", "Trips"]),
            showProtectedFolders, blockedUnreadable, blockedRootUnreachable, rootUnreachable, saveFailed, changedBeforeCleanUp,
            refusal(for: .outsideRoot), refusal(for: .isTheRoot), refusal(for: .alreadyProtected),
            refusal(for: .isALink), refusal(for: .notAFolder),
            removeLabel(relativePath: "Albums"),
            PluralPhrases.protectedFilesKept(1), PluralPhrases.protectedFilesKept(2),
        ]
    }
}
