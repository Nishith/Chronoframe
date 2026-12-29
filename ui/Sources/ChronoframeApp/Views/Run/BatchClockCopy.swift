import Foundation
#if canImport(ChronoframeAppCore)
import ChronoframeAppCore
#endif
#if canImport(ChronoframeCore)
import ChronoframeCore
#endif

/// The words the Fix Camera Clock sheet and the Review panel use (BCL C-05).
/// Pure and string-only: every title goes through `AppLocalization`, and the
/// count-dependent phrases through `PluralPhrases`. Nothing here says "run",
/// "revert", "metadata was changed" or "safe to delete": the sheet only saves
/// corrected dates in Chronoframe's own records.
enum BatchClockCopy {
    /// "12 selected, 3 more because they belong with them. 14 will change date,
    /// 5 will move to another folder." A part whose count is zero is left out.
    static func summaryLine(selected: Int, partners: Int, changing: Int, moving: Int) -> String {
        var who: [String] = []
        if selected > 0 { who.append(PluralPhrases.batchClockSelected(selected)) }
        if partners > 0 { who.append(PluralPhrases.batchClockPartners(partners)) }
        var what: [String] = []
        if changing > 0 { what.append(PluralPhrases.batchClockChanging(changing)) }
        if moving > 0 { what.append(PluralPhrases.batchClockMoving(moving)) }
        let sentences = [who, what]
            .filter { !$0.isEmpty }
            .map { $0.joined(separator: ", ") + "." }
        guard !sentences.isEmpty else { return nothingSelected }
        return sentences.joined(separator: " ")
    }

    static func skipReasonTitle(_ reason: BatchClockSkipReason) -> String {
        switch reason {
        case .alreadyInLibrary:
            return AppLocalization.string("Already in your library")
        case .unreadable:
            return AppLocalization.string("Could not be read")
        case .noDate:
            return AppLocalization.string("No date to shift")
        case .outOfRange:
            return AppLocalization.string("Result is outside a valid date range")
        case .identicalCopyBlocks:
            return AppLocalization.string("An identical copy cannot be corrected, so this file is left as it is")
        case .partnerBlocks:
            return AppLocalization.string("The file it belongs with cannot be corrected, so this file is left as it is")
        }
    }

    static func appliedMessage(count: Int) -> String {
        PluralPhrases.batchClockApplied(count)
    }

    /// "Undid the clock correction for 7 items." plus, when some rows were
    /// changed after the batch, how many were left as they are.
    static func undoMessage(restored: Int, removed: Int, kept: Int) -> String {
        let undone = PluralPhrases.batchClockUndone(restored + removed)
        guard kept > 0 else { return undone }
        return undone + " " + PluralPhrases.batchClockKept(kept)
    }

    static func noticeMessage(_ notice: BatchClockNotice) -> String {
        switch notice {
        case .applied(let count):
            return appliedMessage(count: count)
        case .undone(let result):
            return undoMessage(restored: result.restored, removed: result.removed, kept: result.keptBecauseChanged)
        }
    }

    static var unknownCamera: String { AppLocalization.string("Unknown camera") }

    static var applyFailed: String {
        AppLocalization.string("Chronoframe couldn't save the clock correction. Nothing was changed.")
    }

    static var undoFailed: String {
        AppLocalization.string("Chronoframe couldn't undo the clock correction. Nothing was changed.")
    }

    static var sourceUnavailable: String {
        AppLocalization.string("Chronoframe can't open the folder these photos came from, so it can't tell which files belong together. Nothing was changed. Choose that folder again in Setup, then try again.")
    }

    static var rowMoves: String { AppLocalization.string("Moves") }

    static func pairedWith(_ fileName: String) -> String {
        AppLocalization.format("With %@", fileName)
    }

    // MARK: Sheet notes

    static var everythingInThisPreview: String { AppLocalization.string("Everything in this preview") }

    static var originalsNote: String {
        AppLocalization.string("Original files and their dates are never changed. Chronoframe saves the corrected dates in its own records.")
    }

    static var pairsNote: String {
        AppLocalization.string("Photos that belong together (RAW and JPEG, Live Photos) always move together.")
    }

    static var finalNamesNote: String {
        AppLocalization.string("Rebuild the preview afterward to see final file names.")
    }

    static var shiftClampedNote: String {
        AppLocalization.string("The largest shift is about ten years, so Chronoframe uses that.")
    }

    static var nothingSelected: String { AppLocalization.string("No photos match these filters.") }

    // MARK: VoiceOver

    /// "<file>, now <date> in <folder>, becomes <date> in <folder>".
    static func rowAccessibilityLabel(
        file: String,
        dateNow: String,
        folderNow: String,
        newDate: String,
        newFolder: String
    ) -> String {
        String(
            format: AppLocalization.string("%1$@, now %2$@ in %3$@, becomes %4$@ in %5$@"),
            file, dateNow, folderNow, newDate, newFolder
        )
    }

    /// A skipped row has no new values; its reason takes their place.
    static func skippedRowAccessibilityLabel(file: String, reason: String) -> String {
        AppLocalization.format("%1$@, not changed. %2$@", file, reason)
    }

    /// "<label>, belongs with <file>" for a row that joined the batch because of
    /// another one.
    static func partnerAccessibilityLabel(_ label: String, partnerFileName: String) -> String {
        AppLocalization.format("%1$@, belongs with %2$@", label, partnerFileName)
    }

    /// "<label>, moves to another folder".
    static func movesAccessibilityLabel(_ label: String) -> String {
        AppLocalization.format("%@, moves to another folder", label)
    }
}
