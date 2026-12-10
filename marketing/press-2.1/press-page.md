# Chronoframe 2.1 — press

<!--
DRAFT for Chronoframe 2.1 (B14). Not for publication until the owner approves.
- [depends on #N]: the feature is in an open PR, not on main. Cut the line if
  the PR doesn't merge before 2.1.
- [depends on NAS flag]: merged on main but behind NASCapability, which is
  off in release builds. Cut the line if the flag isn't on for 2.1.
- [OWNER: …]: placeholder to fill.
- Appendix (claim table) is for review; delete before publishing.
-->

**Chronoframe organizes a photo archive and can show that every file is
accounted for and unchanged.**

Chronoframe is a Mac app that copies photos and videos into a dated archive,
checks every copy, keeps a receipt of what it did, and finds duplicates for
you to review. Your originals are only read. Everything runs on your Mac;
there is no Chronoframe account and nothing is uploaded.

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
- **See Every File** lists each file and what became of it. A file is marked
  Copied only when the copy's receipt lists it.
- **Find a Photo** in History answers "where did IMG_1234 go?": where it is now,
  which copy put it there, and whether it is still there. A file on a drive
  that isn't connected reads Unavailable, never Missing.
- **Undo This Copy** on the completion screen. Undo removes a copy only if it
  is still exactly what Chronoframe wrote.

**Check an archive later**

- **Verify** re-reads every photo and video in an archive and reports the ones
  that changed or went missing since they were last recorded, with the date
  each change was found. Export the list as CSV, or check on a schedule.
  [depends on #316]
- Verify only reads. It starts from Chronoframe's own copy receipts, or from
  **Start Tracking This Folder as It Is Today** for an archive made some other
  way. [depends on #316]

**Dates and photographers**

- **Fix Camera Clock** shifts or sets the date of many photos at once, with the
  old date, new date and destination folder of each one shown before you
  apply. It never writes to the photo files, and the batch can be undone.
  [depends on #317]
- **Google Takeout dates.** The date in a Takeout `.json` file is offered as an
  alternative in the preview, never applied without you choosing it.
  [depends on #318]
- Lightroom `.xmp` and Photos `.aae` edit files are copied with their photo.

**Duplicates**

- **Protected folders.** Nothing inside a folder you protect is ever moved to
  the Trash by Deduplicate. [depends on #320]
- Deduplicate never chooses an edited version from Apple Photos on its own, and
  never splits a RAW+JPEG or Live Photo pair you are keeping.
- A duplicate review you haven't finished is saved and comes back when you
  scan the same folder again, for files that haven't changed.

**Getting started**

- A two-question guided setup, and a preview that shows the free limit and how
  your library will be arranged before anything is copied.
- Try it free with one month of new photos, or whole groups of duplicates,
  within the free allowance.
- An Apple Photos import can be stopped and resumed.
- German.

**Photos on a NAS**

- Check a photo library on a NAS for identical copies without changing
  anything on the share, and organize the photos on a NAS onto a drive
  attached to your Mac. [depends on NAS flag]
<!-- Never describe this as organizing onto a NAS: copying into an SMB share is
refused by design (D-NASP-130, D-NASP-131). -->

## Screenshots

The images in `docs/screenshots/` are from 2.0 and are out of date. Recapture
on the release build (release gate H-CLP-5), using the reviewer sample library
so no personal photos appear.

| # | Shot | What it should show | File |
|---|---|---|---|
| 1 | Completion screen | The "every file accounted for" line and **Undo This Copy…** | [OWNER: screenshot] |
| 2 | Every File in This Copy | A mix of Copied, Already There and one Not copied row | [OWNER: screenshot] |
| 3 | Find a Photo | A search for one file name, showing Present and Unavailable rows | [OWNER: screenshot] |
| 4 | Verify report | One changed and one missing file, with dates [depends on #316] | [OWNER: screenshot] |
| 5 | Fix Camera Clock | The before/after sheet: old date, new date, folder [depends on #317] | [OWNER: screenshot] |
| 6 | Preview | The layout choice and the free-limit line | [OWNER: screenshot] |
| 7 | Deduplicate review | A RAW+JPEG group, with a protected row's lock [depends on #320] | [OWNER: screenshot] |
| 8 | History | A receipt open in the receipt viewer | [OWNER: screenshot] |

App icon: `ui/Resources/Assets.xcassets/AppIcon.appiconset/icon_512x512@2x.png`
(1024 px).

## Try it with the sample library

A small folder of synthetic, license-free images made for reviewers, with a
one-page walkthrough that shows each 2.1 feature in a few minutes. It contains
no real photographs. Download it as a zip, unzip it anywhere, and point
Chronoframe at it; there is nothing to install or build.

- Sample library (zip): [OWNER: link — being built (B13)]
- Walkthrough: [OWNER: link]

## Pricing

- Free to download.
- Free to try: organize 500 files and move 100 duplicates to the Trash. The
  counts are cumulative, per Apple Account on each Mac.
- Scanning, previews, duplicate review and history are free and unlimited.
  Undo is never restricted, and it returns the allowance the undone run used.
- One in-app purchase, **Chronoframe Unlock**: US $14.99, lifetime, with Family
  Sharing. No subscription. Prices in other regions are set by the App Store.
- Reorganizing an existing archive needs the unlock.
- Verify is free for everyone and doesn't need the unlock. [depends on #316]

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

## Appendix — claims on this page (delete before publishing)

Safety claims here are a subset of the technical post; its Appendix A has the
full table.

| Claim | Invariant | Status |
|---|---|---|
| Originals are only read | INV-01 | main |
| Every copy checked | INV-03, INV-07 (on by default; local opt-out exists) | main |
| Copied only when the receipt lists it; Unavailable never Missing | INV-30 | main |
| Undo removes a copy only if still exactly what was written | INV-08 | main |
| Verify only reads; trust from receipts or Start Tracking | INV-23, INV-33 (working id) | branch #316 |
| Fix Camera Clock never writes photo files; undoable | INV-36 (working id) | branch #317 |
| Takeout date never applied without choosing | INV-TKO-A (unnumbered) | branch #318 |
| Protected folder never Trashed by Deduplicate | INV-35 (working id) | branch #320 |
| Edited version never chosen on its own | INV-31 | main |
| Kept pair never split | INV-14 | main |
| Nothing uploaded; no account | App Store privacy text (`docs/APP_STORE_METADATA.md`), not an invariant | main |
| Pricing and allowance | `docs/APP_STORE_METADATA.md` "Pricing" and "Free to try" | main |
| Verify is free, no unlock | Owner decision 2026-12-10 | branch #316 |
| NAS check doesn't change the share | INV-27 | main, flag off |
