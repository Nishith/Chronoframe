# Chronoframe 2.1 — press

<!--
STATUS: final draft for 2.1, not published. Final scope settled 2026-12-19.
- [OWNER: ...] marks a placeholder to fill before publishing: App Store link,
  release date, screenshots, sample library and walkthrough links, review
  copies, technical post link, press contact.
- The appendix at the end (claim table) is for review; delete it before
  publishing. The technical post's appendix has the full claim-to-test table.
- Not in 2.1 and deliberately absent: Shortcuts actions, Finder Quick Actions,
  Photos "already archived" view, keeper preference, Guardian mirror and
  restore, NAS Library workspace.
-->

**Chronoframe organizes a photo archive, shows that every file is accounted
for, and can check later whether any file has changed or gone missing.**

Chronoframe is a Mac app that copies photos and videos into a dated archive,
checks every copy by default, keeps a receipt of what it did, and finds
duplicates for you to review. Your originals are only read. Chronoframe does
not upload your photos, and there is no Chronoframe account.

- **Developer:** Nishith Nand
- **Platform:** macOS 14 or later, Apple Silicon and Intel
- **Languages:** English, German
- **Download:** [OWNER: Mac App Store link]
- **Website:** https://chronoframe.app
- **Version:** 2.1, released [OWNER: date]

## What's new in 2.1

**See that every file is accounted for**

- The completion screen says whether every photo and video found was copied,
  was already in the archive, or could not be read.
- **See Every File…** lists each file and what became of it. A file is marked
  Copied only when the copy's receipt lists it.
- **Find a Photo** in History answers "where did IMG_1234 go?": where it is now,
  which copy put it there, and whether it is still there. A file on a drive
  that isn't connected reads Unavailable, never Missing.
- **Undo This Copy…** on the completion screen. Undo removes a copy only if it
  is still exactly what Chronoframe wrote.

**Check an archive later**

- **Verify** re-reads every photo and video in a folder and reports the ones
  that changed or went missing since they were last recorded, with the date
  each change was found. Export the list as CSV, or check on a schedule while
  Chronoframe is open. Verify is free for everyone.
- Verify only reads. It starts from Chronoframe's own copy receipts, or from
  **Start Tracking This Folder as It Is Today** for an archive made some other
  way. It finds changes; it does not repair them, so restoring a file is up to
  you, from your own backup.

**Dates and photographers**

- **Fix Camera Clock…** shifts or sets the date of many photos at once when a
  camera's clock was wrong, with the old date, new date and destination folder
  of each one shown before you apply. It never writes to the photo files, and
  the batch can be undone.
- **Google Takeout dates.** The date in a Takeout `.json` file is offered as an
  alternative in the preview, never applied without you choosing it, and the
  `.json` is copied beside its photo.
- Edit files (`.xmp` and `.aae`) are copied with their photo.
- A RAW file and its JPEG keep one name when copied.

**Duplicates**

- **Protected folders.** Nothing inside a folder you protect is ever moved to
  the Trash by Deduplicate.
- Deduplicate never chooses an edited version from Apple Photos on its own, and
  never splits a RAW+JPEG or Live Photo pair you are keeping.
- A duplicate review you haven't finished is saved and comes back when you
  scan the same folder again, for files that haven't changed.

**Getting started**

- A short guided setup on first launch, and a preview that shows the free
  limit and how your library will be arranged before anything is copied.
- Try it free with one month of new photos, or whole groups of duplicates,
  within the free allowance.
- An Apple Photos import can be stopped and resumed. Chronoframe only reads
  your Photos library.
- Chronoframe is available in German and follows your Mac's language setting.

**Behind it**

- A release-wide audit before 2.1 fixed 60 issues.

## Screenshots

The images in `docs/screenshots/` are from 2.0 and are out of date. Recapture
on the release build (release gate H-CLP-5), using the reviewer sample library
so no personal photos appear.

| # | Shot | What it should show | File |
|---|---|---|---|
| 1 | Completion screen | The "every file accounted for" line and **Undo This Copy…** | [OWNER: screenshot] |
| 2 | Every File in This Copy | A mix of Copied, Already There and one Not copied row | [OWNER: screenshot] |
| 3 | Find a Photo | A search for one file name, showing Present and Unavailable rows | [OWNER: screenshot] |
| 4 | Verify report | One changed and one missing file, with dates | [OWNER: screenshot] |
| 5 | Fix Camera Clock | The before/after sheet: old date, new date, folder | [OWNER: screenshot] |
| 6 | Preview | The layout choice and the free-limit line | [OWNER: screenshot] |
| 7 | Deduplicate review | A RAW+JPEG group, with a protected row's lock | [OWNER: screenshot] |
| 8 | History | A receipt open in the receipt viewer | [OWNER: screenshot] |

App icon: `ui/Resources/Assets.xcassets/AppIcon.appiconset/icon_512x512@2x.png`
(1024 px).

## Try it with the sample library

A small folder of synthetic, license-free images made for reviewers, with a
walkthrough of the 2.1 features. It contains no real photographs. Download it
as a zip, unzip it anywhere, and point Chronoframe at it; there is nothing to
install or build.

- Sample library (zip): [OWNER: link to the built zip]
- Walkthrough: [OWNER: link; source is `docs/REVIEWER_SAMPLE_LIBRARY.md`]

## Pricing

- Free to download.
- Free to try: organize 500 files and move 100 duplicates to the Trash. The
  counts are cumulative, per Apple Account on each Mac.
- Scanning, previews, duplicate review and history are free and unlimited.
  Undo is never restricted, and it returns the allowance the undone run used.
- One in-app purchase, **Chronoframe Unlock**: US $14.99, lifetime, with Family
  Sharing. No subscription. Prices in other regions are set by the App Store.
- Reorganizing an existing archive needs the unlock.
- Verify is free for everyone and doesn't need the unlock.

Review copies: [OWNER: promo codes or how to request one].

A price comparison with other Mac duplicate finders, checked by hand on each
vendor's site, is at https://chronoframe.app/compare/ (prices checked
November 2, 2026).

## How it works

A technical write-up of verified copies, receipts, undo and Verify:
[OWNER: link to the technical post].

## Contact

[OWNER: press contact name and email]

---

## Appendix: claims on this page (delete before publishing)

Safety claims here are a subset of the technical post; its appendix has the
invariant and test for each. All invariants named below are on `main`.

| Claim | Invariant | Evidence |
|---|---|---|
| Originals are only read | INV-01 | `CompanionTransferTests.testSourceFilesAreUntouched` |
| Every copy checked by default | INV-03, INV-07 (local opt-out exists) | `ChronoframeCoreTransferExecutorBehaviorTests.testVerifyCopiesRemovesFileWhenHashMismatchAndMarksJobFailed` |
| Copied only when the receipt lists it; Unavailable never Missing | INV-30 | `ChronoframeCoreRunOutcomeRecordTests.testCopiedJobWithoutReceiptIsUnresolved`, `MediaLookupViewTests.testUnavailableIsNeverShownAsMissing` |
| Undo removes a copy only if still exactly what was written | INV-08 | `CompanionTransferTests.testRevertRemovesCompanionWithOwnerAndChecksHash` |
| Verify only reads; trust from receipts or Start Tracking | INV-23, INV-33 | `SwiftGuardianVerifyEngineTests.testVerifyNeverWritesTheLibrary` |
| Fix Camera Clock never writes photo files; undoable | INV-36 | `ChronoframeCoreBatchClockParityTests.testApplyingABatchLeavesSourceFilesByteAndTimeIdentical` |
| Takeout date never applied without choosing | INV-38 | `TakeoutPlannerDatesTests.testPlanningWithAndWithoutSidecarsGivesIdenticalDestinations` |
| Protected folder never Trashed by Deduplicate | INV-35 | `DeduplicationPlannerProtectionTests.testExactGroupWithAProtectedCopyRemovesOnlyTheUnprotectedCopies` |
| Edited version never chosen on its own | INV-31 | `DeduplicateTests.testDeletingOriginalDoesNotFanOutToEditedVariant` |
| Kept pair never split | INV-14 | `DeduplicationPlannerPropertyTests.testPropertyPairKeepWinsAcrossAllDecisionSources` |
| RAW and JPEG keep one name | INV-37 | `ChronoframeCorePairedSequenceTests.testRawAndJpegPartnersShareOneSequenceInEitherOrder` |
| Saved duplicate review returns only for unchanged files | INV-29 | `ChronoframeCoreDeduplicateReviewRestorerTests.testRestoresDecisionOnlyWhenIdentityMatches` |
| Photos import only reads; stop and resume | INV-22 | `PhotosImportResumeTests.testStopKeepsCompletedAssetsAndMarksStopped` |

Not invariant claims (sourced elsewhere, check before publishing):

| Claim | Source |
|---|---|
| No account; not uploaded | `docs/APP_STORE_METADATA.md` privacy text |
| Pricing, 500 files, 100 duplicates, per Apple Account on each Mac, $14.99 US, Family Sharing, undo never gated and refunds allowance, Reorganize needs the unlock | `docs/release-2.0-direct-free-access.md`, `docs/free-trial-plan.md` ("Settled policy") |
| Verify is free, no unlock | Owner decision 2026-12-10, `docs/plan/release-2.1/PROGRESS.md`; no entitlement gate in the Verify code |
| Languages: English, German; macOS 14 or later | `ui/Package.swift` (`.macOS(.v14)`), `docs/APP_STORE_METADATA.md` |
| "60 issues" release-wide audit | Tracker count, PRs #334 to #340; generic on purpose |
| Compare page prices | `site/compare/index.html`, checked 2026-11-02; no competitor names or prices are repeated here |
