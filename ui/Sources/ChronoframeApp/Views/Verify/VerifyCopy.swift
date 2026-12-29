#if canImport(ChronoframeCore)
import ChronoframeCore
#endif
import Foundation

/// The words of the Verify workspace (C-08). The constants are the English text and
/// double as localization keys: views render them through
/// `Text(LocalizedStringKey(...), bundle: .module)`.
///
/// A sentence that names a count, a date or a folder is built from a `%@` template:
/// the template is looked up first and filled in afterwards, never the finished
/// sentence. Counts come from `PluralPhrases.files` ("1 file" / "3 files").
///
/// Verify notices changes; it cannot prove a file was never damaged, so nothing here
/// calls a folder "safe", and nothing offers to repair or replace a file.
enum VerifyCopy {
    // MARK: Folder

    static let noFolder = "Choose the archive folder to check."
    static let chooseFolderButton = "Choose Folder…"

    // MARK: Not tracked yet

    static let notTrackedTitle = "Chronoframe hasn't recorded this folder yet."
    static let notTrackedBody = "To notice changes later, Chronoframe first records what every photo and video looks like today."
    static let startTrackingButton = "Start Tracking This Folder as It Is Today"
    static let trackingNote = "This records today's state of each photo and video. It can't tell whether a file was already damaged before today."

    static let trackingConfirmTitle = "Start tracking this folder?"
    static let startTrackingConfirmButton = "Start Tracking"
    static let cancelButton = "Cancel"

    // MARK: Checking

    static let checkNowButton = "Check Now"
    static let stopButton = "Stop"
    static let checking = "Checking files…"
    static let checkingNote = "Nothing in this folder is changed while Chronoframe checks it."

    // MARK: Summary

    static let allClear = "Every tracked photo and video matches its record."
    /// Verify walks photos and videos only (C-08 A); sidecars and other files are never hashed.
    /// Shown in the not-tracked block and under the summary line, never in a notification.
    static let scopeNote = "Verify checks photos and videos. Other files in the folder, including edit sidecars such as .xmp, aren't checked."
    static let advice = "Restore changed or missing files from your backup. Chronoframe doesn't change or replace files in this folder."

    // MARK: Last check, after a relaunch

    static let noOpenChanges = "No changed or missing files are waiting for your review."
    static let storedCheckNote = "Check Now to compare the files again and list any changes."
    static let storedCheckPartialNote = "Files the last check couldn't read aren't listed. Check Now to compare the files again and list any changes."
    static let awaitingReviewTemplate = "%@ are waiting for your review"
    static let awaitingReviewTemplateOne = "%@ is waiting for your review"

    // MARK: Table

    static let fileColumn = "File"
    static let statusColumn = "Status"
    static let lastVerifiedColumn = "Last verified"
    static let changeFoundColumn = "Change found"
    static let filterAll = "All"
    static let filterChanged = "Changed"
    static let filterMissing = "Missing"
    static let filterCouldNotCheck = "Couldn't check"
    static let filterNotTracked = "Not tracked"
    static let never = "Never"
    /// Spoken label for the findings filter, whose visible label is hidden.
    static let filterLabel = "Filter findings"
    /// Spoken label for the findings table, which has no visible title.
    static let findingsTableLabel = "Findings"

    // MARK: Actions

    static let markExpectedButton = "Mark as Expected…"
    static let markExpectedConfirmTitle = "Mark these files as expected?"
    static let markExpectedConfirmButton = "Mark as Expected"
    static let exportButton = "Export List…"

    // MARK: Schedule

    static let scheduleToggle = "Check automatically while Chronoframe is open"
    static let everyWeek = "Every week"
    static let everyMonth = "Every month"
    /// Spoken label for the interval picker, whose visible label is hidden.
    static let scheduleIntervalLabel = "How often to check"

    // MARK: Templates

    static let receiptMatchesTemplate = "%@ match Chronoframe's copy receipts and will be tracked from them."
    /// "1 file match" would read wrongly, so one file gets its own sentence.
    static let receiptMatchesTemplateOne = "%@ matches Chronoframe's copy receipts and will be tracked from it."
    /// Files whose bytes differ from their copy receipt: recorded from the receipt and
    /// listed as changed, never recorded as they are today (INV-33).
    static let receiptMismatchesTemplate = "%@ no longer match Chronoframe's copy receipts, so they are recorded from the receipts, not as they are today. The next check lists them as changed."
    static let receiptMismatchesTemplateOne = "%@ no longer matches Chronoframe's copy receipts, so it is recorded from its receipt, not as it is today. The next check lists it as changed."
    static let trackingConfirmTemplate = "Chronoframe will record %@ as they are today. Nothing in the folder is changed."
    static let trackingConfirmTemplateOne = "Chronoframe will record %@ as it is today. Nothing in the folder is changed."
    static let trackedTemplate = "Tracking %1$@ as of %2$@. The next check compares every tracked photo and video against this record."
    static let lastCheckedTemplate = "Last checked %@"
    static let nextCheckTemplate = "Next check %@"
    static let unchangedTemplate = "%@ unchanged"
    static let changedTemplate = "%@ changed"
    static let missingOne = "1 file missing"
    static let missingOther = "%@ files missing"
    static let couldNotCheckTemplate = "%@ couldn't be checked"
    static let notTrackedTemplate = "%@ not tracked yet"
    static let markExpectedConfirmTemplate = "Chronoframe will record the current state of %@ as correct, and stop expecting files that were removed. Use this only for changes you made on purpose."

    // MARK: Row details

    static let detailCorrupt = "Content changed, date unchanged"
    static let detailModified = "Content and modification date changed"
    static let detailMissing = "Missing"
    static let detailUnreadable = "Couldn't be read"
    static let detailDataless = "Not downloaded from iCloud"
    static let detailChangedDuringScan = "Changed while being checked"
    static let detailNew = "Not tracked yet"

    // MARK: Notification

    static let notificationTitleKey = "Verify found changes"
    static let notificationBodyTemplate = "%1$@ in %2$@ changed or went missing since the last check. Nothing in the folder was changed."

    /// Every fixed sentence above, so a test can check the whole set at once.
    static let allFixedStrings: [String] = [
        noFolder, chooseFolderButton, notTrackedTitle, notTrackedBody, startTrackingButton, trackingNote, scopeNote,
        trackingConfirmTitle, startTrackingConfirmButton, cancelButton,
        checkNowButton, stopButton, checking, checkingNote, allClear, advice,
        fileColumn, statusColumn, lastVerifiedColumn, changeFoundColumn,
        filterAll, filterChanged, filterMissing, filterCouldNotCheck, filterNotTracked, never,
        markExpectedButton, markExpectedConfirmTitle, markExpectedConfirmButton, exportButton,
        scheduleToggle, everyWeek, everyMonth, scheduleIntervalLabel, filterLabel, findingsTableLabel,
        receiptMatchesTemplate, receiptMatchesTemplateOne, receiptMismatchesTemplate, receiptMismatchesTemplateOne,
        trackingConfirmTemplate, trackingConfirmTemplateOne,
        trackedTemplate, lastCheckedTemplate, nextCheckTemplate,
        unchangedTemplate, changedTemplate, missingOne, missingOther, couldNotCheckTemplate, notTrackedTemplate,
        markExpectedConfirmTemplate,
        noOpenChanges, storedCheckNote, storedCheckPartialNote, awaitingReviewTemplate, awaitingReviewTemplateOne,
        detailCorrupt, detailModified, detailMissing, detailUnreadable, detailDataless,
        detailChangedDuringScan, detailNew,
        notificationTitleKey, notificationBodyTemplate,
    ]

    // MARK: Built sentences

    static func unchanged(_ count: Int) -> String {
        AppLocalization.format(unchangedTemplate, PluralPhrases.files(count))
    }

    static func changed(_ count: Int) -> String {
        AppLocalization.format(changedTemplate, PluralPhrases.files(count))
    }

    static func missing(_ count: Int) -> String {
        PluralPhrases.filesMissing(count)
    }

    static func couldNotCheck(_ count: Int) -> String {
        AppLocalization.format(couldNotCheckTemplate, PluralPhrases.files(count))
    }

    static func notTracked(_ count: Int) -> String {
        AppLocalization.format(notTrackedTemplate, PluralPhrases.files(count))
    }

    /// What is still open from the stored records. Kinds with no files are left out.
    static func storedCheckLines(_ stored: GuardianVerifyStoredCheck) -> [String] {
        var lines: [String] = []
        if stored.changed > 0 { lines.append(changed(stored.changed)) }
        if stored.missing > 0 { lines.append(missing(stored.missing)) }
        if stored.awaitingReview > 0 {
            let template = stored.awaitingReview == 1 ? awaitingReviewTemplateOne : awaitingReviewTemplate
            lines.append(AppLocalization.format(template, PluralPhrases.files(stored.awaitingReview)))
        }
        return lines.isEmpty ? [AppLocalization.string(noOpenChanges)] : lines
    }

    /// Under the stored lines. An undated-by-success check may have left files unread.
    static func storedCheckNote(for stored: GuardianVerifyStoredCheck) -> String {
        AppLocalization.string(stored.isCompleteCheckDate ? storedCheckNote : storedCheckPartialNote)
    }

    static func receiptMatches(_ count: Int) -> String {
        AppLocalization.format(count == 1 ? receiptMatchesTemplateOne : receiptMatchesTemplate, PluralPhrases.files(count))
    }

    static func receiptMismatches(_ count: Int) -> String {
        AppLocalization.format(count == 1 ? receiptMismatchesTemplateOne : receiptMismatchesTemplate, PluralPhrases.files(count))
    }

    static func trackingConfirmMessage(count: Int) -> String {
        AppLocalization.format(count == 1 ? trackingConfirmTemplateOne : trackingConfirmTemplate, PluralPhrases.files(count))
    }

    static func markExpectedConfirmMessage(count: Int) -> String {
        AppLocalization.format(markExpectedConfirmTemplate, PluralPhrases.files(count))
    }

    /// "Tracking 12 files as of Dec 2, 2026 at 3:41 PM. The next check compares ..."
    static func trackedLine(count: Int, date: String) -> String {
        String(
            format: AppLocalization.string(trackedTemplate),
            PluralPhrases.files(count),
            date
        )
    }

    static func lastChecked(_ date: String) -> String {
        AppLocalization.format(lastCheckedTemplate, date)
    }

    static func nextCheck(_ date: String) -> String {
        AppLocalization.format(nextCheckTemplate, date)
    }

    /// A date for the table and the summary; "Never" when there is none.
    static func dateText(_ date: Date?) -> String {
        guard let date else { return AppLocalization.string(never) }
        return date.formatted(date: .abbreviated, time: .shortened)
    }

    static func kindTitle(_ kind: GuardianVerifyRowKind) -> String {
        switch kind {
        case .changed: return filterChanged
        case .missing: return filterMissing
        case .couldNotCheck: return filterCouldNotCheck
        case .notTracked: return filterNotTracked
        }
    }

    /// The whole status of a row, for its tooltip and VoiceOver: "Changed. Content
    /// changed, date unchanged". A reason that only repeats the status is left out.
    static func statusText(kind: GuardianVerifyRowKind, status: GuardianIntegrityStatus) -> String {
        let title = AppLocalization.string(kindTitle(kind))
        guard let detail = reason(kind: kind, status: status) else { return title }
        return "\(title). \(detail)"
    }

    /// The reason shown under the status. None where it would only say the status
    /// again ("Missing" under "Missing", "Not tracked yet" under "Not tracked").
    static func reason(kind: GuardianVerifyRowKind, status: GuardianIntegrityStatus) -> String? {
        switch (kind, status) {
        case (.missing, .missing), (.notTracked, .new): return nil
        default: return detail(for: status)
        }
    }

    /// A row's file name and the folder it is in, so the name can have its own line.
    static func fileLines(_ relativePath: String) -> (name: String, folder: String?) {
        guard let slash = relativePath.lastIndex(of: "/") else { return (relativePath, nil) }
        return (String(relativePath[relativePath.index(after: slash)...]), String(relativePath[..<slash]))
    }

    /// The date and the time of a table date on separate lines; "Never" alone when
    /// there is none.
    static func dateLines(_ date: Date?, locale: Locale = .current) -> [String] {
        guard let date else { return [AppLocalization.string(never)] }
        return [
            date.formatted(Date.FormatStyle(date: .abbreviated, time: .omitted).locale(locale)),
            date.formatted(Date.FormatStyle(date: .omitted, time: .shortened).locale(locale)),
        ]
    }

    /// The detail line of a finding. A verified file never becomes a row, so it has none.
    static func detail(for status: GuardianIntegrityStatus) -> String? {
        let key: String
        switch status {
        case .verified: return nil
        case .corrupt: key = detailCorrupt
        case .modified: key = detailModified
        case .missing: key = detailMissing
        case .unreadable: key = detailUnreadable
        case .dataless: key = detailDataless
        case .changedDuringScan: key = detailChangedDuringScan
        case .new: key = detailNew
        }
        return AppLocalization.string(key)
    }

    // MARK: Notification text

    static var notificationTitle: String {
        AppLocalization.string(notificationTitleKey)
    }

    /// "3 files in Archive changed or went missing since the last check. ..."
    static func notificationBody(folderName: String, count: Int) -> String {
        String(
            format: AppLocalization.string(notificationBodyTemplate),
            PluralPhrases.files(count),
            folderName
        )
    }
}
