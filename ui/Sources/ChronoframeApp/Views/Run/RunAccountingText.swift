#if canImport(ChronoframeCore)
import ChronoframeCore
#endif
import Foundation

/// The "every photo is accounted for" sentences (FRX C-02, D-FRX-09).
///
/// Evidence-bound: the balanced wording is used only when the categories add up
/// to the files found, and any disagreement reads as unbalanced. Nothing here
/// says or implies that anything may be removed from the source.
///
/// Every sentence is a template looked up whole and filled in afterwards, never
/// an interpolated sentence looked up. A count that needs its own verb
/// ("1 is waiting", "10 are waiting") is a phrase of its own, composed into the
/// sentence, so each count agrees on its own.
enum RunAccountingText {
    /// First line of the preview summary; nil when nothing was found.
    static func previewLine(_ accounting: RunAccounting) -> String? {
        guard accounting.found > 0 else { return nil }

        if accounting.isBalanced {
            return accounting.found == 1
                ? AppLocalization.string("The 1 photo or video Chronoframe found is listed below.")
                : AppLocalization.format(
                    "Every one of the %@ photos and videos Chronoframe found is listed below.",
                    accounting.found.formatted()
                )
        }

        // A positive remainder is files the plan is missing; a negative one is
        // a plan that lists more than was found. Each direction has its own
        // sentence so neither claims the other's gap.
        if accounting.remainder < 0 {
            return String(
                format: AppLocalization.string("Chronoframe found %1$@, but this plan lists %2$@ more. Rebuild the preview before copying."),
                PluralPhrases.photosAndVideos(accounting.found),
                (-accounting.remainder).formatted()
            )
        }

        return String(
            format: AppLocalization.string("Chronoframe found %1$@, and %2$@. Rebuild the preview before copying."),
            PluralPhrases.photosAndVideos(accounting.found),
            notInPlanPhrase(accounting.remainder)
        )
    }

    /// First line of the completion summary; nil when nothing was found.
    static func finishedLine(_ accounting: RunAccounting, isFreeBatch: Bool) -> String? {
        guard accounting.found > 0 else { return nil }

        if accounting.isBalanced, accounting.notCopied == 0 {
            let parts = balancedParts(accounting)
            if !parts.isEmpty {
                let joined = parts.joined(separator: ", ")
                return accounting.found == 1
                    ? AppLocalization.format("The 1 photo or video Chronoframe found is accounted for: %@.", joined)
                    : String(
                        format: AppLocalization.string("All %1$@ photos and videos Chronoframe found are accounted for: %2$@."),
                        accounting.found.formatted(),
                        joined
                    )
            }
        }

        if accounting.notCopied > 0 {
            return accounting.notCopied == 1
                ? AppLocalization.string("1 planned photo or video was not copied. Your originals were not changed. See Problems.")
                : AppLocalization.format(
                    "%@ planned photos and videos were not copied. Your originals were not changed. See Problems.",
                    accounting.notCopied.formatted()
                )
        }

        if isFreeBatch, accounting.remainder > 0 {
            return String(
                format: AppLocalization.string("Chronoframe found %1$@. This free copy handled %2$@; %3$@."),
                PluralPhrases.photosAndVideos(accounting.found),
                (accounting.found - accounting.remainder).formatted(),
                waitingPhrase(accounting.remainder)
            )
        }

        // A negative remainder is a copy that handled more than was found; it
        // gets its own sentence so it never claims files are "not accounted for".
        if accounting.remainder < 0 {
            return String(
                format: AppLocalization.string("Chronoframe found %1$@, but this copy handled %2$@ more. Open History for the full record."),
                PluralPhrases.photosAndVideos(accounting.found),
                (-accounting.remainder).formatted()
            )
        }

        return String(
            format: AppLocalization.string("Chronoframe found %1$@, and %2$@. Open History for the full record."),
            PluralPhrases.photosAndVideos(accounting.found),
            notAccountedForPhrase(accounting.remainder)
        )
    }

    /// `Unlock to Copy the Rest` is offered after a free copy that left photos
    /// waiting, and only when the free allowance is in play (FRX C-07).
    static func showsUnlockRest(_ accounting: RunAccounting, isFreeBatch: Bool, allowanceRemaining: Int?) -> Bool {
        isFreeBatch
            && accounting.remainder > 0
            && accounting.notCopied == 0
            && allowanceRemaining != nil
    }

    // MARK: Parts

    /// Copied, already in the library, could not be read; a part is left out
    /// when its number is 0.
    private static func balancedParts(_ accounting: RunAccounting) -> [String] {
        var parts: [String] = []
        if accounting.copiedMedia > 0 {
            parts.append(AppLocalization.format("%@ copied", accounting.copiedMedia.formatted()))
        }
        if accounting.alreadyThere > 0 {
            parts.append(AppLocalization.format("%@ already in your library", accounting.alreadyThere.formatted()))
        }
        if accounting.unreadable > 0 {
            parts.append(AppLocalization.format("%@ could not be read", accounting.unreadable.formatted()))
        }
        return parts
    }

    private static func notInPlanPhrase(_ count: Int) -> String {
        count == 1
            ? AppLocalization.string("1 is not in this plan yet")
            : AppLocalization.format("%@ are not in this plan yet", count.formatted())
    }

    private static func notAccountedForPhrase(_ count: Int) -> String {
        count == 1
            ? AppLocalization.string("1 is not accounted for in this copy")
            : AppLocalization.format("%@ are not accounted for in this copy", count.formatted())
    }

    private static func waitingPhrase(_ count: Int) -> String {
        count == 1
            ? AppLocalization.string("1 is waiting for the next copy")
            : AppLocalization.format("%@ are waiting for the next copy", count.formatted())
    }
}

extension RunWorkspaceModel {
    /// `previewLine` for `.dryRunFinished` with a current preview, `finishedLine`
    /// for `.finished`, nil for every other status (nothing to copy, reverted,
    /// reorganized, failed, running).
    var accountingLine: String? {
        switch context.status {
        case .dryRunFinished:
            guard !context.previewReviewIsStale else { return nil }
            return RunAccountingText.previewLine(RunAccounting.preview(context.metrics))
        case .finished:
            return RunAccountingText.finishedLine(
                RunAccounting.finished(outcomeMetrics),
                isFreeBatch: isFreeBatchCopy
            )
        default:
            return nil
        }
    }

    /// The finished run was a free batch: the engine reports which source paths
    /// it retained only for a batch.
    var isFreeBatchCopy: Bool {
        context.summary?.copiedBatchSourcePaths != nil
    }
}
