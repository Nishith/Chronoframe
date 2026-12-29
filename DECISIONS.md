# Decisions

## Remaining 2.1 issues, Organize (2026-12-29)

- **Year / Month / Event folders (#139, approved 2026-12-28).** Each folder or loose file of a several-folder source is a source root of its own, so its name is never an event folder. A Takeout year folder ("Photos from 2019") is never an event folder either. That second rule also applies to a single chosen folder, so a Takeout export chosen alone now files under Year / Month instead of Year / Month / Photos from 2019. All other single-folder destinations are unchanged. An event name the person set still wins. The camera-clock sheet uses the same rule (INV-36).
- **French and Dutch Takeout year folders (#144).** Add "Photos de" and "Foto_s van". The evidence is other people's reports about real exports, not an export checked here: French, one export whose largest folder is "Photos de 2011" ([home-cloud 612](https://github.com/ronan-develop/home-cloud/issues/612)); Dutch, three exports ([GPTH Neo 106](https://github.com/Xentraxx/GooglePhotosTakeoutHelper_Neo/issues/106), [GPTH Neo 110](https://github.com/Xentraxx/GooglePhotosTakeoutHelper_Neo/issues/110), [Ownpace 1048](https://github.com/Robbes/Ownpace/pull/1048)). No report of the Polish form was found, so it is not guessed. A generic "any words + year" rule was rejected: it would drop real albums such as "Thailand 2019".

## 2.1 final testing (approved fixes, 2026-12-29)

- **Reorganize and Undo (#154, #141).** Allow the selected root to be a link. Reorganize and its undo use held directory descriptors and refuse links below it, even on a local fallback. For a repeated Organize undo, resolve the deepest surviving ancestor before checking the boundary. Presence and hash checks still decide what may be deleted.
- **Special files (#159).** Exclude non-regular entries from media discovery. Open files for hashing without blocking and check the open descriptor so a pipe cannot stall the scanner or look like an empty photo.
- **Import previews (#97).** A rebuild or retry keeps the current import and its staging. An explicit preview of Setup’s folders or a change to the source list, source, destination or profile retires the pending import. Cancelling a picker preserves it.
- **Camera clock (#145).** Check that every source opens after resolving any needed bookmarks without mounting a drive. Independent read access suffices when a bookmark fails. A timeout or unreadable source blocks correction.
- **Verify (#163).** Recheck after tracking when findings remain or a receipt disagrees. A stopped refresh leaves the last check visible and prevents recording it twice. A clean first baseline avoids a second full scan.
- **Deduplicate (#98).** Use the session’s protected-folder keeper rule for every badge and comparison. A focused non-keeper stays on the other side of the comparison.

## 2.1 review fixes (proposal, 2026-12-28)

- **Transfer and recovery.** Resolve the selected root once per operation. Use directory descriptors for the walk, temporary file, verification, installation and cleanup. Refuse a moved queue before reserving allowance. Start Over rebuilds the paths under the selected destination. Guessing a new prefix could misdirect a copy or invalidate its receipt.
- **Cleanup.** Keep the legacy naming rules for interrupted transfers. Only a single-link regular file qualifies. Skip a matching directory and its contents.
- **Deduplicate review.** Reuse the Keep defaults from local change `6e78581b`. Explicit acceptance of suggestions remains available. Exact-copy survivor checks are documented in D-DDP-129.
- **Photos.** Require the final ready checkpoint before handing staging to Organize. A failed write leaves the previous checkpoint available for recovery.
- **Partial free months.** Stop before a shared sequence that would exceed the allowance, including its companions. Preserve the planner's ordering and leave the group intact.

## Owner decisions on the 2.1 checklist, Section 1 (2026-12-12)

The owner took every recommendation.

- **Verify stays on in `main`.** `GuardianVerifyCapability` stays enabled although its owner rows (H-GVF-1 to H-GVF-11) have not run. Those rows run before any other owner section and before any build goes to the App Store (planning#15, planning#39).
- **Keeper preference is out of 2.1.** Stage 2 of protected folders (preferred subfolders break ties) moves to planning#75, unscheduled; planning#19 now covers stage 1 only.
- **An AI session may drive the app for quick checks**, only in a test window, only on test folders, and only while the owner is nearby.
- **The remaining rename gap in protected folders is accepted for 2.1** and described in the FAQ and the safety doc (D-PRF-143). The checklist described the gap as it stood before D-PRF-135; since #320 the list follows the folder's identity, so only two cases start with an empty list: a folder whose path changes (rename, move or remount) on a volume with no UUID, and a folder that is recreated or moved to another drive.
- **A 2.2 milestone exists** in the planning tracker and holds B11 (planning#17) and B12 (planning#20).

## RAW+JPEG partners share a sequence number (2026-12-10)

- Found by the B13 sample-library session: Organize numbered every file on its own, so `IMG_1.CR3` and `IMG_1.JPG` became `…_011.CR3` and `…_012.JPG`, and Deduplicate (which pairs RAW+JPEG by base name, INV-14) no longer saw the pair on an organized library. No unique content was at risk; the paired copy could lose the keeper preference to a lone copy. Owner, 2026-12-10: investigate and fix as a bug.
- Fix (agent's call): `PairedSequenceAllocator`, used by `CopyPlanBuilder` and both `DryRunPlanner` paths, gives partners one number per day (INV-37). New copies only; existing libraries, receipts and revert are unchanged.
- Out of scope, noted: Live Photos pair by content identifier in a folder, not by name, so they survive Organize when both halves land on the same day. Edited variants (`<stem>-edited.<ext>`, INV-31) already follow their original through `EditedVariantDestinations.relink`, which runs after numbering, so a variant of a paired JPEG becomes `<shared stem>-edited.<ext>`. Duplicates in `Duplicate/` and partners filed on different days are numbered on their own.
- INV-37, not 34: #318's Takeout invariant is numbered at merge and may take 34; #316, #320 and #317 use 33, 35 and 36.
- Review fix (agent's call, owner: fix all findings): a second file with an extension the shared entry already holds (`IMG_1.jpg` after `IMG_1.JPG` on a case-sensitive volume) takes its own number but no longer replaces the shared entry, so a later `IMG_1.HEIC` still joins the RAW's number.
- Review fix (agent's call): RAW pair keys are tracked per day bucket, so a partner shares a number only with a RAW filed on its own day. Before, a RAW on another day still made the remaining partners share (`IMG_1.JPG` and `IMG_1.HEIC` on 06-16 with the RAW on 06-15), contradicting INV-37 and the no-RAW case.
- Review fix (agent's call, supersedes the width note above): the day's sequence width, overflow warning and "N files" info text are sized by the day's distinct numbers (files minus partners sharing one), so existing `_995` plus three RAW+JPEG pairs stays at three digits with no overflow warning. `PairedSequenceAllocator.distinctNumberCount` replays the allocation and is the single source for `CopyPlanBuilder` and both `DryRunPlanner` paths; the planner pays one extra pass over a day's spool records, and only for days that contain a RAW. The info text's "files" now counts numbers, which differs from the file count only when pairs share.

## Release 2.1 scope and press lens (2026-11-30)

- Owner: 2.1 ships when ranks 1 to 11 of the next-half review and anything added since are done; there is no date. Press outreach follows 2.1.
- Owner, 2026-12-01: accepted the build order, the press scope additions and cards B12 (Shortcuts and Finder actions), B13 (reviewer sample library) and B14 (technical post and press page) in `docs/plan/next-half/README.md`, "Release 2.1 scope and press lens". NAS public is required for 2.1.
- Agent's judgment, not challenged by the owner: Guardian mirror and restore stay deferred and B9 (scrub-only) is the press headline; card ingest, a library timeline, metadata-complete Photos export and direct iPhone import are declined for 2.1.
- Owner, 2026-11-30: B12 gains a Finder Quick Action on folders that opens the Organize preview. Owner, 2026-12-01: B12 also gains a Quick Action on files that copies them into their dated place in the default destination. It completes from Finder only when every item has a certain date, no conflicting-date warning and no name collision; otherwise it opens the app's preview (full rules in the B12 card).
- Owner, 2026-12-01: B9 gains an explicit "start tracking this folder as it is today" baseline through `GuardianManifestUpdater.accept`, which INV-23 already permits.
- Owner, 2026-12-01: release state is tracked in `docs/plan/release-2.1/PROGRESS.md` (features, owner checks, release gates). Plan folders stay the source of truth; no GitHub Project or per-work-package issues.
- Owner, 2026-12-19 (supersedes the 2026-12-01 entry above): status lives only in the tracker, `Nishith/chronoframe-planning`. The hand-kept `PROGRESS.md` files and `docs/remaining-work-plan.md` become one-line pointers to it (chronoframe-planning#63). Agent's judgment, for the owner to confirm: the four plans written after the 2026-12-07 migration (batch-clock, guardian-verify, protected-folders, takeout-dates) are retired the same way, because their open items were already on the tracker; and a plan run may still keep its working log in `PROGRESS.md` while it runs, then records the result on the tracker issue and turns the file back into a pointer.

## Release 2.1 bug sweep (2026-11-29)

- Pair fan-out and unreviewed groups (INV-14; decided by the agent during the sweep, approved by the owner 2026-11-29): the commit plan is built from reviewed groups only, so a RAW or Live Photo partner sitting in an unreviewed group had no decision and was added to the plan while its own group showed it as kept. The planner now takes `fanoutProtectedPaths`; the store passes the members of unreviewed groups for the reviewed plan, the free removal batch and the lane summaries. A held-back partner stays until its own group is reviewed, which can leave a RAW without its JPEG. Planning over all groups is unchanged.
- Undo history in Deduplicate is discarded when a scan starts, on reset, and when a commit completes, so an Undo from an earlier scan cannot rewrite a restored review.
- The unlock sheet's Return key takes the free action whenever one is offered, even where the action list puts Buy first.
- Dedupe review panes show Keep for a member with no decision in a group the planner will not auto-select, because that is what the plan does (edit preservation B-3; approved by the owner 2026-11-29).
- Companion owner lookup is indexed per folder; a seeded equivalence test pins it to the per-pair rules in `nameForm`.
- Closing a refusal sheet after a copy requested from a finished preview restores that preview. This also covers a refused plain Start Copying, not only the free-month proposal.
- A count of 1 on the dedupe unlock button reads "Unlock to Remove 1 Duplicate" (implementer's wording; approved by the owner 2026-11-29).
- Not built, needs a design decision: skipping a companion whose owner failed verification (edit preservation B-2, item 3). Copy jobs carry no owner link and owner and companion can be prepared in the same concurrent batch.

## Release 2.1 second batch (2026-11-29)

Owner decisions, given as answers to a question list on 2026-11-29:

- Lone RAW (INV-14, approved): the copy that has a RAW or Live Photo video partner is the suggested keeper, and a partner is trashed only if it is itself a duplicate. Built as a keeper tie-break after RAW-first and before the path tie-break in `DuplicateClusterer`, and a guard in planner step 5: a partner outside every cluster stays.
- Fix before 2.1 (approved): the free-removal offer speed, Photos staging kept for an unfinished copy (D-PIR-130 in `docs/plan/photos-import-resume/DECISIONS.md`), the Shortcut using stored preferences, and saved-review loss.
- Version 2.1 and draft 2.1 store text in English and German (approved to draft; the text itself is not reviewed).

Decided by the agent while building these; the owner has not reviewed them:

- Live Photo videos are never hashed or clustered, so "outside every cluster" proves nothing for a MOV. A MOV outside every cluster goes with its still only when a copy the plan keeps has its own MOV; otherwise it stays as a standalone video. MOV content is not compared, as before.
- The free removal batch is found by searching over a prefix of the lane-ordered groups, starting from the prefix the full plan's per-group counts predict, instead of growing one group at a time. Every candidate is still a real planner result checked against the limit and the full plan. In rare pair cases the batch can differ from the old walk: it may take a later prefix that passes, and it does not probe one group past a passing first guess.
- A dedupe commit that moved 0 files keeps the saved review.
- Quick Review "Accept the Rest" accepts only the unreviewed groups from the current position on; groups skipped earlier stay unreviewed, and the button count is the same list.
- The Shortcut also takes the parallel-transfer preference, since worker count means nothing without it. It still does not take the event-suggestion preference.
- Photos staging is also kept by the post-run cleanup when a pending job reads from it, so a copy that stopped, failed or hit the free limit in the same session can be finished.

Known items left for a later release (owner did not pick them for 2.1): companion owner link (edit preservation B-2 item 3 and `_collision_N`); a stopped free copy that may be resumable only from the menu (unverified); Shortcut result text and Core error messages in English only; setup edge cases (late overlap check after relaunch, profile saved from one dropped file); two iPhone `.aae` name forms ending "Not copied"; the keeper-reason text does not mention the partner tie-break; `reviewedDeletionPlan()` and `freeBatchOffer` each compute the full reviewed plan.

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

## Reviewer sample library review fixes (2026-12-10, PR #328)

- D-PRK-01: `damage` writes a record of what it changed, and `restore` is a separate command. The record is `<folder>/.organize_logs/.chronoframe-sample-damage.json` (file relative to the folder, offset, original byte, damaged byte). It sits in `.organize_logs`, not at the folder root and not under `.tmp`, because that folder is hidden, Organize already writes there, and Organize, Deduplicate and Verify skip hidden items, so it is never counted as a photo; the root would be an extra file in the library the reviewer is told to leave alone. `damage` refuses while a record exists; `restore` refuses unless the byte at the offset is still the damaged byte, and refuses a record whose path leaves the folder. The record is written before the byte changes.
- D-PRK-02: an error after the byte is written (setting dates back, syncing) is reported as a plain message naming the file and offset and saying `restore` puts it back; it exits non-zero. The record is already on disk, so `restore` works after it.
- D-PRK-03: the pictures are promised to repeat only on one Mac and toolchain. Ranges and flips come from SplitMix64 `next()` with explicit arithmetic (`Int.random(in:using:)` has no stable algorithm), the caption uses Helvetica by name (system UI glyphs change with macOS), and the ImageIO encoder is not versioned. The press-page zip is built once and published, not rebuilt elsewhere.
- D-PRK-04: a companion's date comes from its exact owner (`name.ext` for `name.ext.xmp`, as `CompanionResolver` picks), else the same-stem photo that sorts first by path; never dictionary order.
- D-PRK-05: `generate` writes into a hidden sibling folder and moves it into place at the end; into an existing empty target it moves the staged contents in. Failure removes the staging folder and anything moved. Chosen over generating in place and cleaning up, which cannot be done safely after a crash.
- D-PRK-06: `damage` requires `.organize_logs` before opening any photo, lists at most 5000 entries and opens at most 200 JPEG headers. A sample library holds about 30 files.
- D-PRK-07: `market.jpg` (no capture date, no camera) carries no sample marker: ImageIO writes no EXIF/TIFF block into a JPEG with neither, and tried workarounds (an EXIF colour-space tag, a TIFF Software tag, both together) did not make it write one; a date would defeat what the file is for. `damage` can never choose it (it sorts after Canon), so no real photo is at risk. The `SampleImageRenderer.properties` comment now says so instead of claiming the marker is always written, and a test pins that every picture with a date or camera has it.
