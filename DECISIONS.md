# Decisions

## Release 2.1 bug sweep (2026-11-29)

- Pair fan-out and unreviewed groups (INV-14; decided by the agent during the sweep, approved by the owner 2026-11-29): the commit plan is built from reviewed groups only, so a RAW or Live Photo partner sitting in an unreviewed group had no decision and was added to the plan while its own group showed it as kept. The planner now takes `fanoutProtectedPaths`; the store passes the members of unreviewed groups for the reviewed plan, the free removal batch and the lane summaries. A held-back partner stays until its own group is reviewed, which can leave a RAW without its JPEG. Planning over all groups is unchanged.
- Undo history in Deduplicate is discarded when a scan starts, on reset, and when a commit completes, so an Undo from an earlier scan cannot rewrite a restored review.
- The unlock sheet's Return key takes the free action whenever one is offered, even where the action list puts Buy first.
- Dedupe review panes show Keep for a member with no decision in a group the planner will not auto-select, because that is what the plan does (edit preservation B-3; approved by the owner 2026-11-29).
- Companion owner lookup is indexed per folder; a seeded equivalence test pins it to the per-pair rules in `nameForm`.
- Closing a refusal sheet after a copy requested from a finished preview restores that preview. This also covers a refused plain Start Copying, not only the free-month proposal.
- A count of 1 on the dedupe unlock button reads "Unlock to Remove 1 Duplicate" (implementer's wording; approved by the owner 2026-11-29).
- Not built, needs a design decision: skipping a companion whose owner failed verification (edit preservation B-2, item 3). Copy jobs carry no owner link and owner and companion can be prepared in the same concurrent batch.

## German translation import (2026-11-15)

- Merge only German translations for existing keys from `/Users/nishithnand/Downloads/Translation DE`; preserve current keys, English, other languages and extraction metadata. The supplied catalogs predate newer app copy, which continues to fall back to English. Omit the unused incoming `%d duplicates found` key.
- Repair the supplied app catalog's trailing comma and move its misplaced `Nicht ausgewählt` translation to `Not selected`; retain the existing correct `Nichts zu bereinigen` translation for `Nothing to deduplicate`. Do not modify the supplied files.
- Register German in the Xcode project's known regions; continue using the existing system language selection and localization bundles.
- Follow-up UI check: complete German coverage for newer catalog/UI strings and repair plain-String presentation paths that bypass localization. Use informal German consistent with the supplied translations. Preserve filenames, folder names, paths, persisted identifiers and on-disk formats verbatim. Verify with the existing synthetic UI scenarios in an isolated German launch; do not change the user's app language preferences or operate on their library.
- App views consume some native Core model titles/messages through generic components, so their missing German keys are also present in the App table; existing App translations take precedence. Library Health's dynamic byte/count messages carry optional typed `messageDetails` to the App formatter rather than parsing English. Existing English messages and legacy decoding remain compatible.

## Conflicting capture dates (2026-11-06)

- Compare the metadata date's calendar day after applying its EXIF UTC offset with the parsed filename calendar day. Flag only when the two calendar days are more than one day apart; this avoids noise from timezone crossings and near-midnight photos. The metadata instant and its offset remain unchanged for sorting and bucketing.
- Flag the exact metadata wall-clock timestamp `2000-01-01 00:00:00` as a known camera default. The value is documented in the Nikon Coolpix 990 manual (photos before setting the clock receive this timestamp) and Ricoh RDC-6000 manual (initial display is this date/time): [Nikon Coolpix 990 Reference Manual](https://cdn-10.nikon-cdn.com/pdf/manuals/coolpix/cp990rm.pdf), [Ricoh RDC-6000 Manual](https://www.ricoh-imaging.co.jp/english/r_dc/support/manual/pdf/rdc-6000/RDC-6000.pdf). Keep this initial list to that exact value.
- Flag a metadata instant only when it is more than one day after the scan time. This is a review warning; never substitute a different date in the plan.
- Compare only embedded photo/video metadata and parsed filename dates. Ignore file creation and modification times because copying or extraction can rewrite them and create misleading matches or conflicts.
- The warning and optional alternative date are review-only fields. Preserve the existing chosen date, date source priority, bucket, and copy plan.
