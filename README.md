# Chronoframe

[![License](https://img.shields.io/badge/license-source--visible-lightgrey)](LICENSE)

**Organize messy photo and video folders without changing your source files, clean up duplicates safely through Trash, and check your archive for changed or missing files.**

Chronoframe is a macOS app for people with years of photos and videos spread across phones, camera cards, old laptops, external drives, and backup folders. It helps you build and keep a cleaner library in three practical ways:

- **Organize** copies scattered media into a date-based folder structure.
- **Deduplicate** finds exact photo and video copies plus similar photos so you can choose what to keep.
- **Verify** checks an archive folder for photos and videos that changed or went missing since Chronoframe last recorded them.

> **Which version this describes.** This README follows the `main` branch, which is version 2.1 and not released yet. The Mac App Store has version 2.0 (checked December 23, 2026). New in 2.1: Verify, the two-question first-time setup, organizing several folders at once, the free whole-month copy, Find a Photo, Copy Summary, Fix Camera Clock, Google Takeout dates, Protected Folders, saved Deduplicate reviews, resuming a stopped Photos import, edited versions from Photos, and the German interface.

Chronoframe always shows you a plan before it changes anything. Your source folder is read-only, transfers can be reviewed before copying, and dedupe choices move files to the macOS Trash instead of permanently deleting them. Durable receipts and recovery state help Chronoframe reconcile interrupted work without guessing.

![Chronoframe Setup — choose a source and destination, with a contact sheet of the frames it will organize.](docs/screenshots/setup.jpg)

## What You Can Do

| Need | Use Chronoframe to |
| :--- | :--- |
| Make sense of a messy folder | Copy photos and videos into folders like `2024/06` |
| Import from Apple Photos | Copy selected originals, and optionally the edited versions of still photos, out of your Photos library, which is only ever read |
| Keep up with new files | Watch folders for new items and review each import before it copies |
| Combine old backups | Skip files that are already in the destination |
| Fix uncertain dates | Review unknown or low-confidence dates before copying |
| <!-- takeout:begin -->Use the capture dates in a Google Takeout | Offer the date Google recorded for a photo as a suggestion in Preview & Copy, and copy its `.json` beside the photo<!-- takeout:end --> |
| Keep an eye on the library | Run a Health check for unknown dates, duplicates, and interrupted work |
| Check an archive for damage or loss | Record a folder as it is today, then list photos and videos that later changed or went missing; Verify only reads the folder |
| Clean up duplicate files | Find exact photo and video copies by content, not filename |
| Keep some folders out of cleanup | Mark Protected Folders that Deduplicate never removes anything from |
| Compare similar shots | Review near-duplicate photos, bursts, RAW+JPEG pairs, and Live Photos |
| Fix a wrong camera clock | Shift or set the dates of a whole trip's photos in Review, see each old and new folder first, and undo the correction; your originals are never changed |
| Change the library layout | Safely reorganize an existing destination into a new date structure |
| Undo a supported run | Revert transfers, dedupe commits, and reorganize runs from History when their receipts still match |
| Find where a photo went | Type an original file name in History to see where Chronoframe put it, which copy did it, and whether it is still there |
| Recover after an interruption | Reconcile recorded work on relaunch, or show exactly when a drive or manual action is needed |

## Safety First

- **Originals stay untouched.** Chronoframe reads the source folder but does not move, rename, edit, or delete source files.
- **You approve the plan.** Organize shows what will copy before transfer. Deduplicate shows what will move to Trash before commit.
- **No overwrites.** If a destination filename already exists, Chronoframe creates a distinct name.
- **Copies are checked.** Transfers are written safely and verified by default.
- **Trash, not hard delete.** Deduplicate sends selected files to the macOS Trash.
- **The preview and commit agree.** Deduplicate executes the same immutable, content-verified plan shown in the commit summary.
- **One operation at a time.** The app, CLI, and system integrations cannot mutate the same destination concurrently. This guard works on one Mac at a time; it does not coordinate two Macs using the same folder.
- **Destinations on this Mac or an attached drive.** You can organize photos *from* a NAS, but Chronoframe won't organize *into* a folder on an SMB share, because macOS offers no rename there that refuses to replace an existing file. Deduplicate also refuses network folders, because putting files back from Trash there is unverified.
- **Receipts are kept.** History records what happened so you can inspect, recover, or revert supported runs.
- **Ambiguity stops the run.** Changed files, missing recovery evidence, and unavailable drives fail closed instead of being guessed away.

## Install

[Download Chronoframe from the Mac App Store](https://apps.apple.com/us/app/chronoframe/id6771245052?mt=12). It is free to download: organize 500 files and move 100 duplicates to the Trash before you decide, cumulatively per Apple Account on each Mac. Scanning, previews, duplicate review, and History are free and unlimited, and revert is never gated. A one-time $14.99 US lifetime unlock removes the limits and includes Reorganize, with Family Sharing. No subscription, account, analytics, or uploads.

When a plan is larger than what is left of the free allowance, the preview says so before you click anything. **Start Copying** is replaced by a free copy of one whole month of new photos and videos (the newest month that fits, or the first days of the newest month when none fits) and an **Unlock to Copy Everything** button. A free month never includes exact copies or files with no date, and nothing is copied until you review the listed files and confirm.

Chronoframe needs **macOS 14.0 or later** on an Apple Silicon or Intel Mac. The interface is in English, and in German from version 2.1. Organizing also requires enough free space for a copy of the source library.

## Organize Photos

Organize has these tabs: **Choose Folders**, **Preview & Copy**, **History**, **Watched Folders**, and **Health**.

When you open Chronoframe with nothing set up, **Choose Folders** asks two questions instead of showing the full screen: **Where are most of your photos?** (**Pictures Folder**, **Desktop**, **Downloads**, **An External Drive**, **Somewhere Else…**, or **My photos are in the Apple Photos app**) and **Where should the organized copy go?** It shows how much your folder holds (an estimate, counted in files) and how much free space the destination has, and warns without ever blocking you if it may not fit. **Look at My Photos** builds the preview and copies nothing. **Use the full setup screen** skips the questions, and they do not come back. If you quit before finishing, the questions return on the next launch only when you had not yet chosen a folder; once a folder is chosen you see the full screen from then on. If you already have folders, history or saved setups, you see the full screen. The steps below are the full screen.

1. Open **Organize → Choose Folders**.
2. Click **Add Folders…** and pick the folders with your unsorted photos and videos.
3. Click **Choose Destination…** and pick where organized copies should go.
4. Click **Preview Plan**. Chronoframe scans the source, resolves dates, and builds a transfer plan. While it works, the screen says your originals are never changed and nothing is copied yet. A new install organizes into **Year / Month** folders by default; if Chronoframe finds folders saved from earlier use, the default stays **Year / Month / Day**, and a layout you chose is never changed.

![Preview Ready for Review — a timeline of the library by month, with discovered, planned, and issue counts.](docs/screenshots/preview-timeline.jpg)

5. On **Preview & Copy**, inspect the preview: the timeline shows your library by month, and the counts cover what's ready, what's already there, duplicates, and anything that needs attention. The first line of **What will happen** says whether every photo and video Chronoframe found is listed below; if the numbers do not add up, it says so and asks you to rebuild the preview. Open **Review** to fix uncertain dates. The newest month is selected so a sample from that month is on screen, and **How your library will be arranged** shows the newest folders and how many new files each will get, for **Year / Month**, **Year / Month / Day** and **Year**. Clicking another layout rebuilds the preview and copies nothing. The technical panels are under **Details**.
6. Click **Start Copying** when the preview looks right. Chronoframe copies files into the destination, verifies them, and writes a receipt — your source is never touched. The completion screen says whether every photo and video found is accounted for, and offers **Undo This Copy…** and **Add Another Folder**.

![Transfer Complete — every frame copied, with a run summary and links to open the destination, report, and logs.](docs/screenshots/transfer-complete.jpg)

### Check your library's health

The **Health** tab scans the destination on demand and surfaces cleanup opportunities — unknown dates, duplicates, interrupted work, structure drift, and revert safety — with a one-glance health score and shortcuts to act on each.

![Library Health — a health score with cards for unknown dates, duplicates, interrupted work, and structure drift.](docs/screenshots/library-health.jpg)

### Review and undo from History

The **History** tab keeps every run's reports and receipts. Reuse a past source, inspect logs, or open the **Undo Center** to revert a transfer, dedupe commit, or reorganize run when its files still match the receipt. Right after a copy, **Undo This Copy…** on the completion screen does the same hash-checked undo. If a run was interrupted, History distinguishes work that was recovered from work that needs a drive reconnected or manual attention.

![Run History — archived frames, reusable sources, an undo center, and a list of run reports and receipts.](docs/screenshots/run-history.jpg)

## Deduplicate Photos and Videos

1. Open **Deduplicate**.
2. Click **Choose Folder…** to pick the folder to scan, or reuse a recent one. Pick a **Detection** preset (Exact copies, Balanced, or Similar shots) and click **Start Scan**.

![Deduplicate setup — a scan folder, recent folders with files removed and space saved, and detection presets.](docs/screenshots/dedupe-setup.jpg)

3. Review each group. Compare candidates side by side, choose what to **Keep**, and use **Accept & Next** to move through them. **Accept Identical Copies** accepts, in one step, only the groups whose files are the same file byte for byte. Nearly identical groups go through **Quick Review**, and look-alikes are reviewed one by one.
4. Click **Move to Trash** to send the files you approved to the macOS Trash.

![Deduplicate review — two similar photos compared side by side, with keep and delete choices.](docs/screenshots/dedupe-compare.jpg)

Exact photo and video duplicates are matched by file content, and groups of identical copies can be accepted in one step. Similar-photo groups, bursts, RAW+JPEG pairs, and Live Photo pairs stay reviewable so you can make the final call. Visual matching for video transcodes and re-exports is available as an off-by-default option in **Settings → Deduplicate**; those video matches are always review-only. Before Trash, Chronoframe rechecks each planned file and preserves pair units when anything changed after the scan. Folders you mark as **Protected Folders** are still scanned, but a file inside one is never moved to the Trash by Deduplicate, and if the list can't be read or a protected folder can't be found, removal pauses and nothing is changed.

Chronoframe always suggests keeping one photo in every group. If a group you have accepted has every photo marked Delete, the screen says so and skips that group until you mark one Keep. Its photos stay even when their RAW+JPEG or Live Photo partners are being removed in another group. In the Mac App Store build, [what the free allowance covers in Deduplicate](docs/QUICK_START.md#if-your-reviewed-groups-are-more-than-the-free-allowance) is described in the Quick Start.

## Import from Apple Photos

Open **Photos**, allow access, select photos and videos, and choose **Review & Import**. Chronoframe exports copies of the originals and sends them through the same preview, confirmation and verified copy as any other folder. It never changes, moves or deletes anything in your Photos library. Turn on **Include edited versions** to also save the edited version of each edited still photo as a separate file; edited videos and Live Photos are not included. If an import stops, **Resume Import** carries on with the items that are left.

## Verify an Archive

Open **Verify**, choose a folder, and click **Check Now**. The first check offers **Start Tracking This Folder as It Is Today**, which records each photo and video. Later checks list the ones that changed or went missing, and **Export List…** saves the list. You can have Chronoframe check every week or month while it is open. Verify is free and never writes to the folder. It can't tell whether a file was already damaged before you started tracking, and it can't repair one, so keep a separate backup.

## Helpful Guides

- [Quick Start](docs/QUICK_START.md) for a short walkthrough.
- [FAQ](docs/FAQ.md) for common questions.
- [Troubleshooting](docs/TROUBLESHOOTING.md) for installation, permission, preview, transfer, and dedupe issues.
- [Safety and Recovery](docs/SAFETY_AND_RECOVERY.md) for the exact guarantees, interruption states, and on-disk evidence.
- [Technical Documentation](docs/TECHNICAL.md) for command-line use, architecture, generated files, build commands, and developer notes.

## Command Line

Chronoframe is fully native Swift. Developers can run the shared organizing engine through the SwiftPM CLI:

```bash
swift run --package-path ui ChronoframeCLI --source ~/Photos/Unsorted --dest ~/Photos/Organized --dry-run
```

For test and build commands, see [CONTRIBUTING.md](CONTRIBUTING.md#local-validation).

## Privacy

Chronoframe works on folders you choose on your Mac. It does not upload your photo library. Its cache, journals, reports, and receipts are stored inside the destination folder so you can inspect them and retain recovery evidence for as long as you need it. A few records stay on your Mac outside your photo folders: app preferences, saved Deduplicate reviews, the Protected Folders list, Verify's records, the Find a Photo list, and free-allowance usage.

See the [privacy policy](docs/PRIVACY_POLICY.md) and [Mac App Store release checklist](docs/APP_STORE_RELEASE.md) for release-readiness details.
