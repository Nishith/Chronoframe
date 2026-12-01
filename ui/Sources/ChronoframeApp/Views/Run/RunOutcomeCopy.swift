import Foundation
#if canImport(ChronoframeCore)
import ChronoframeCore
#endif

/// The words the "Every File in This Copy" sheet and Find a Photo use for one
/// file's outcome (FAA C-08). Pure and string-only: every title goes through
/// `AppLocalization`, and the count-dependent notes through `PluralPhrases`.
enum RunOutcomeCopy {
    static func outcomeTitle(_ outcome: RunItemOutcome) -> String {
        switch outcome {
        case .copiedVerified:
            return AppLocalization.string("Copied")
        case .alreadyPresent, .skipped:
            return AppLocalization.string("Already There")
        case .unreadable:
            return AppLocalization.string("Could not read file")
        case .failed:
            return AppLocalization.string("Not copied")
        case .waiting:
            return AppLocalization.string("Waiting for the next copy")
        case .companionNotCopied:
            return AppLocalization.string("Sidecar not copied")
        case .unresolved:
            return AppLocalization.string("Not confirmed")
        }
    }

    /// nil for a photo or video: only sidecars and edited versions get a label.
    static func roleLabel(_ role: RunItemRole) -> String? {
        switch role {
        case .media:
            return nil
        case .companion:
            return AppLocalization.string("Sidecar")
        case .editedVersion:
            return AppLocalization.string("Edited version")
        }
    }

    static func exclusionTitle(_ reason: RunExclusionReason) -> String {
        switch reason {
        case .hidden:
            return AppLocalization.string("Hidden file")
        case .unsupportedType:
            return AppLocalization.string("Not a photo or video")
        case .skipRule:
            return AppLocalization.string("System file")
        case .symlinkOrPackage:
            return AppLocalization.string("Link or package")
        case .cloudDataless:
            return AppLocalization.string("Not downloaded from iCloud")
        case .attributesUnreadable:
            return AppLocalization.string("Could not read file")
        case .outsideRoot:
            return AppLocalization.string("Outside the chosen folder")
        }
    }

    /// A folder Chronoframe could not open at all (the record's unassessed
    /// directories), as opposed to a file left out for a stated reason.
    static var unassessedFolderTitle: String {
        AppLocalization.string("Could not read folder")
    }

    static func presenceTitle(_ presence: MediaLookupPresence) -> String {
        switch presence {
        case .present:
            return AppLocalization.string("Present")
        case .missing:
            return AppLocalization.string("Missing")
        case .unavailable:
            return AppLocalization.string("Unavailable")
        case .notApplicable:
            // A bare dash is not a valid String Catalog key, so it is never looked up.
            return "—"
        }
    }

    static var partialNote: String {
        AppLocalization.string("This list covers only the files handled after the copy was continued.")
    }

    static func mismatchNote(difference: Int) -> String {
        PluralPhrases.listDiffersFromSummary(difference)
    }

    static func unresolvedNote(count: Int) -> String {
        PluralPhrases.couldNotBeConfirmed(count)
    }

    static func moreLeftOut(count: Int) -> String {
        AppLocalization.format("and %@ more", count.formatted())
    }
}
