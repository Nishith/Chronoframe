# Chronoframe 2.1: your to-do list

Updated 2026-12-11. Every 2.1 feature is merged into `main`. What's left is the list below: things only you can do, in plain words. Every test folder, app and file you need is linked in the section that uses it.

Each section names the planning issue it closes. Status lives in those issues ([2.1 milestone](https://github.com/Nishith/chronoframe-planning/milestone/1)), not in this file.

**How to report back:** when you finish a section, tell me "Section 3 done", plus anything that looked wrong. I'll write the results into the ledgers and issues. Only you decide pass or fail, so just tell me what you saw.

**Where things are**

- **The app to test with:** [Chronoframe (main).app](file:///Users/nishithnand/ChronoframeTestFixtures/Builds/Chronoframe%20%28main%29.app). It is version 2.1 (527), built today from `main` at `7f790205`, so it has every 2.1 feature ([build note](file:///Users/nishithnand/ChronoframeTestFixtures/Builds/BUILD_INFO.txt)). The "Verify preview" app is gone; you don't need it anymore.
- **Test folders:** [Test sets](file:///Users/nishithnand/ChronoframeTestFixtures/Test%20sets/). Each section links the folder it needs. The table at the end lists them all.
- **Pretend external drives:** [Chronoframe Test Drive.sparseimage](file:///Users/nishithnand/ChronoframeTestFixtures/Chronoframe%20Test%20Drive.sparseimage) and [PIRSmall (2 GB drive).sparseimage](file:///Users/nishithnand/ChronoframeTestFixtures/PIRSmall%20%282%20GB%20drive%29.sparseimage). Double-click one to plug it in; eject it in Finder to unplug it.
- **Where to put results:** [Results](file:///Users/nishithnand/ChronoframeTestFixtures/Results/). Save screenshots there (⌘⇧4, then Space, then click the window).

**If a test changes a folder** (moves files to the Trash, for example), rebuild it with the reset command in that section.

```bash
open ~/ChronoframeTestFixtures
```

```bash
open ~/ChronoframeTestFixtures/Results
```

```bash
open "/Users/nishithnand/ChronoframeTestFixtures/Builds/Chronoframe (main).app"
```

---

## Section 1: Decisions (no app needed, about 10 minutes)

Reply with your answers in one message. My recommendation comes first in each.

1. **Verify is switched on in `main`, but its checks (Section 7) haven't run.** Its plan wanted Section 7 to pass before it merged; it merged on 2026-12-11.
   - (Recommended) Leave it on. Do Section 7 before anything else, and before any build goes to the App Store.
   - Switch it off in `main` until Section 7 passes. I'll do it.
2. **Keeper preference** (let you choose a favourite folder whose copy is kept when duplicates are found). It was planned as a second stage of protected folders and hasn't been built.
   - (Recommended) Leave it out of 2.1.
   - Build it for 2.1.
3. **Let an AI session control the app for quick checks?** Several features couldn't be smoke-tested because screen control was declined.
   - (Recommended) Yes, but only for a test window, while you're nearby.
   - No. You do the smoke checks yourself; they are folded into the sections below.
4. **Protected folders: renaming the duplicates folder forgets the protected list.** If you rename the folder you run Deduplicate on, its list of protected subfolders is lost and you have to add them again.
   - (Recommended) Accept it for 2.1 and mention it in the help.
   - Fix it before 2.1.
5. **Tidy-up.** Your main project folder is still on the merged Takeout branch, because another session was using it.
   - (Recommended) I switch it back to `main` and delete the leftover copies I made ([Chronoframe-faa-test](file:///Users/nishithnand/Code/Chronoframe-faa-test/), [Chronoframe-owner-builds](file:///Users/nishithnand/Code/Chronoframe-owner-builds/)).
   - Leave everything as is.
6. **A 2.2 milestone.** B11 (already-archived view) and B12 (Shortcuts) are off the 2.1 milestone and currently unscheduled.
   - (Recommended) I create a "2.2" milestone and put them there.
   - Leave them unscheduled.

---

## Section 2: Quick sign-offs (no app needed, about 15 minutes)

These already have a result or a fix. Read each and say "pass", "fail" or "resolved".

- [ ] **Find a Photo screen tests (H-FAA-5):** passed on 2026-12-06. Result in [find-and-account ledger](https://github.com/Nishith/Chronoframe/blob/main/docs/plan/find-and-account/EVIDENCE_LEDGER.md). Tracked in [planning#30](https://github.com/Nishith/chronoframe-planning/issues/30).
- [ ] **Four NAS results I already recorded**, in the [NAS ledger](https://github.com/Nishith/Chronoframe/blob/main/docs/plan/nas-public/EVIDENCE_LEDGER.md). Tracked in [planning#32](https://github.com/Nishith/chronoframe-planning/issues/32).
  - H1, the share probe: copying into this NAS isn't possible, so the app refuses it.
  - H2: the 10,000-file comparison runs.
  - H6: the 10 GB copy from the NAS to the Mac, plus the disk-full test.
  - H8: memory and disk use.
- [ ] **Open blocked items**, tracked in [planning#62](https://github.com/Nishith/chronoframe-planning/issues/62):
  - [first-run-experience B-1](https://github.com/Nishith/Chronoframe/blob/main/docs/plan/first-run-experience/BLOCKED.md): the fix is merged (#306). Mark it resolved.
  - [find-and-account B-2](https://github.com/Nishith/Chronoframe/blob/main/docs/plan/find-and-account/BLOCKED.md): you accepted WP-09 as built on 2026-12-01. Mark it resolved.
  - [edit-preservation B-2 and B-3](https://github.com/Nishith/Chronoframe/blob/main/docs/plan/edit-preservation/BLOCKED.md): B-3's fix is merged; B-2 items 3 and 4 are left for a later release. Mark B-3 resolved and say whether B-2 can wait.
  - The rest close on their own when their sections run: clear-path B-5 (Sections 14 and 15), photos-import-resume B-1 (Section 6), find-and-account B-1 (Section 3).

---

## Section 3: Find a Photo and "See Every File" (about 30 minutes)

Tracked in [planning#28](https://github.com/Nishith/chronoframe-planning/issues/28), [#25](https://github.com/Nishith/chronoframe-planning/issues/25) and [#24](https://github.com/Nishith/chronoframe-planning/issues/24).

**You need:** the app; [Chronoframe Test Drive.sparseimage](file:///Users/nishithnand/ChronoframeTestFixtures/Chronoframe%20Test%20Drive.sparseimage) (double-click to plug it in); [H-FAA-1 10000 photos](file:///Users/nishithnand/ChronoframeTestFixtures/H-FAA-1%2010000%20photos/); [H-FAA-7 unreadable photos](file:///Users/nishithnand/ChronoframeTestFixtures/H-FAA-7%20unreadable%20photos/).

**3a. Copy 10,000 photos and look at every file**

- [ ] Choose this folder as the source: `~/ChronoframeTestFixtures/H-FAA-1 10000 photos`.
- [ ] Choose **Chronoframe Test Drive** as the destination. Preview, then start copying.
- [ ] When it finishes, click **See Every File…** on the summary card. **Check:**
  - the list opens within about 2 seconds;
  - nothing says "Not confirmed";
  - there is no "differ by" note.

  Take a screenshot.
- [ ] Copy the same folder to the same drive again. It should say "Already up to date". Click **See Every File…**. **Check:** every file reads "Already There".
- [ ] Copy it a third time.
- [ ] Run this command. **Check:** it prints **2**.

```bash
ls "/Volumes/Chronoframe Test Drive/.organize_logs" | grep -c run_outcome_
```

**3b. Find a Photo, with the drive plugged in, unplugged and renamed**

- [ ] Go to **History**, then **Find a Photo**, and search **IMG_00042**. **Check:** the result shows where it is now, "Copied on" with a date, and "Present". Take a screenshot.
- [ ] Eject Chronoframe Test Drive in Finder. Search again. **Check:**
  - it says **"Unavailable"**, never "Missing";
  - "Reveal in Finder" is greyed out.

  Take a screenshot.
- [ ] Plug the drive back in:

```bash
open "/Users/nishithnand/ChronoframeTestFixtures/Chronoframe Test Drive.sparseimage"
```

- [ ] In Finder, rename the year folders' parent (the drive's top folder) to anything new. Open History on that folder and search again. **Check:** it shows the new location and "Present".

**3c. Undo while the drive is unplugged**

- [ ] Eject the drive. In History, choose **Undo** on the first copy. **Check:**
  - the title says **"Undo not finished"**;
  - the message says nothing was removed.
- [ ] Plug the drive back in. **Check:** the photos are all still there.

**3d. A copy that fails**

- [ ] Choose `~/ChronoframeTestFixtures/H-FAA-7 unreadable photos` as the source. These 3 photos are locked so the app can't read them.
- [ ] Choose a new empty folder on your Desktop as the destination, and copy. **Check:**
  - the copy ends as failed;
  - a **See Every File…** button appears under the status card;
  - the list shows each of the 3 files as not readable.

To rebuild these two folders:

```bash
cd ~/ChronoframeTestFixtures && uv run --with pillow python make_fixtures.py
```

---

## Section 4: Duplicates (about 40 minutes)

Tracked in [planning#26](https://github.com/Nishith/chronoframe-planning/issues/26).

**You need:** the app; [Duplicates - 5000 photos](file:///Users/nishithnand/ChronoframeTestFixtures/Test%20sets/Duplicates%20-%205000%20photos/); [Protected folders library](file:///Users/nishithnand/ChronoframeTestFixtures/Test%20sets/Protected%20folders%20library/) (for 4c).

**4a. Your choices are remembered after you quit**

- [ ] In **Deduplicate**, choose this folder:

```bash
open "/Users/nishithnand/ChronoframeTestFixtures/Test sets/Duplicates - 5000 photos"
```

- [ ] Scan. Go through groups for a few minutes, making choices. Note which group you're on.
- [ ] Quit (⌘Q), reopen and scan again. **Check:**
  - a banner shows the same counts you made;
  - the list opens on the group you were viewing.

  Take a screenshot.
- [ ] Open one photo you already decided on in the Preview app, rotate it and save. Scan again. **Check:**
  - the banner says 1 file changed and its group needs another look;
  - that group has lost its earlier approval.
- [ ] Commit (Move to Trash). **Check:** the Trash holds exactly the files you marked. Then run this; that folder's saved-review file should be gone:

```bash
ls ~/Library/Application\ Support/Chronoframe/dedupe_reviews/
```

**4b. The three kinds of duplicates**

- [ ] Reset the folder first:

```bash
cd ~/ChronoframeTestFixtures && uv run --with pillow python make_test_sets.py duplicates
```

- [ ] Scan it again. **Check each of these:**
  - **Accept Identical Copies** approves only groups of exact copies (`... copy.JPG` files);
  - the burst groups (`_burst1`, `_burst2`) open in Quick Review;
  - **Accept the Rest** appears after the first group;
  - marking every photo in a group Delete shows a notice, and that group is still whole after Move to Trash.

**4c. A RAW file and its JPEG keep one name**

- [ ] Organize `Test sets/Protected folders library` into an empty folder. **Check:** `IMG_9001.DNG` and `IMG_9001.JPG` are copied with the same number, for example `…_014.DNG` and `…_014.JPG`, and the `.xmp` sits beside them.
- [ ] Deduplicate that organized folder. **Check:** in the group with the extra copy of `IMG_9001.JPG`, the copy beside the DNG is the one kept, and the DNG is never marked Delete.

---

## Section 5: Choosing folders, and edits that travel with photos (about 30 minutes)

Tracked in [planning#24](https://github.com/Nishith/chronoframe-planning/issues/24).

**You need:** the app; [Choose Folders practice](file:///Users/nishithnand/ChronoframeTestFixtures/Test%20sets/Choose%20Folders%20practice/); [Edits - organize folder](file:///Users/nishithnand/ChronoframeTestFixtures/Test%20sets/Edits%20-%20organize%20folder/); [Edits - duplicates folder](file:///Users/nishithnand/ChronoframeTestFixtures/Test%20sets/Edits%20-%20duplicates%20folder/).

```bash
open "/Users/nishithnand/ChronoframeTestFixtures/Test sets/Choose Folders practice"
```

**5a. Several source folders**

- [ ] Click **Choose Folders**. Add **A**, **B** and **C** in one go (⌘-click to select all three).
- [ ] Choose **Organized** as the destination.
- [ ] Quit and reopen. **Check:** all three folders are still listed. Preview, and check it finds files from all three.
- [ ] Try to add **Organized** as a source. Then try to choose **A/Inside** as the destination. **Check:** both are refused with a plain message, and nothing new appears on disk.

**5b. Sidecars and edited copies**

- [ ] Organize this folder into a new empty folder:

```bash
open "/Users/nishithnand/ChronoframeTestFixtures/Test sets/Edits - organize folder"
```

- [ ] In the preview, **check:**
  - `photo.jpg.xmp` and `IMG_E1234.AAE` are listed as copying with their photos;
  - `shared.xmp` is listed as not copied because it matches more than one photo.
- [ ] Copy, then Undo it from History. **Check:**
  - the sidecars are removed with their photos, and the destination looks as it did before;
  - copying again afterwards works.
- [ ] In Deduplicate, choose `Edits - duplicates folder` and delete the duplicate `IMG_1234.HEIC`. **Check:**
  - the `.AAE` goes to the Trash only when every copy of its photo is deleted;
  - `X-edited.JPG` stays when `X.HEIC` is deleted.

Reset the folders afterwards:

```bash
cd ~/ChronoframeTestFixtures && uv run --with pillow python make_test_sets.py edits
```

```bash
cd ~/ChronoframeTestFixtures && uv run --with pillow python make_test_sets.py folders
```

---

## Section 6: Apple Photos import (about 60 minutes, uses your Photos library)

Tracked in [planning#27](https://github.com/Nishith/chronoframe-planning/issues/27).

**You need:** the app; your real Photos library, with some photos stored only in iCloud ("Optimize Mac Storage" on) and some edited photos; [PIRSmall (2 GB drive).sparseimage](file:///Users/nishithnand/ChronoframeTestFixtures/PIRSmall%20%282%20GB%20drive%29.sparseimage); the [saved demo of a stopped import](file:///Users/nishithnand/Code/Chronoframe/.tmp/pir-smoke/staging/).

- [ ] **Import and look at every file.**
  - Import about 20 items from Photos, including at least one edited photo and one with an edit file (`.aae`).
  - Then open **See Every File…** and search one name.
  - **Check:** the edited version and the sidecar are listed under their photo, and rows say "From Apple Photos".
- [ ] **Stop in the middle.** Start the app with a test staging folder:

```bash
open --env CHRONOFRAME_PHOTOS_STAGING_DIR="$HOME/pir-staging" "/Users/nishithnand/ChronoframeTestFixtures/Builds/Chronoframe (main).app"
```

  Select at least 30 photos that are only in iCloud. Click **Review & Import**. Press **Stop** while it says "Downloading from iCloud…". **Check:** the status shows counts. Then run this; it should list only complete photos plus one checkpoint file:

```bash
ls "$HOME/pir-staging"/*/
```

- [ ] **Quit during preparing.** Start again and quit (⌘Q) while it's preparing. Reopen. **Check:**
  - a Resume card appears;
  - **Resume Import** finishes with every photo you selected;
  - nothing downloads twice.
- [ ] **A drive that's too small.** Plug in the small drive, make its staging folder, and start the app on it. Import more than 3 GB of photos. **Check:**
  - it pauses with a low-space message;
  - after you free space (eject and reattach the drive with files deleted), Resume finishes it.

```bash
open "/Users/nishithnand/ChronoframeTestFixtures/PIRSmall (2 GB drive).sparseimage"
```

```bash
mkdir -p /Volumes/PIRSmall/staging
```

```bash
open --env CHRONOFRAME_PHOTOS_STAGING_DIR=/Volumes/PIRSmall/staging "/Users/nishithnand/ChronoframeTestFixtures/Builds/Chronoframe (main).app"
```

- [ ] **Different destination.** With an unfinished import waiting, change the Organize destination and open the Photos tab. **Check:** Resume is greyed out with a "different destination" message, and choosing the original destination turns it back on.
- [ ] **The saved demo of a stopped import.** Run this. **Check:**
  - the Photos tab shows "An import was interrupted." with "0 of 3 items";
  - Resume is greyed out unless the destination is that folder's `destination`.

  Take a screenshot.

```bash
open -n --env CHRONOFRAME_PHOTOS_STAGING_DIR="/Users/nishithnand/Code/Chronoframe/.tmp/pir-smoke/staging" "/Users/nishithnand/ChronoframeTestFixtures/Builds/Chronoframe (main).app"
```

- [ ] **Edited versions.**
  - Import 5 items with **Include edited versions** on: two edited photos (one cropped, one filtered), one edited video and one unedited photo.
  - **Check:** the originals are unchanged, two `-edited` photos are added, the video is reported as not included, and nothing changed in Photos.
- [ ] **Edited versions after stopping.** Repeat the above, but stop halfway, reopen and Resume. **Check:** no duplicate or orphan `-edited` files.

---

## Section 7: Verify my archive (about 60 minutes; do this one first, see decision 1)

Tracked in [planning#15](https://github.com/Nishith/chronoframe-planning/issues/15) (rows H-GVF-1 to 11 in the [Verify ledger](https://github.com/Nishith/Chronoframe/blob/main/docs/plan/guardian-verify/EVIDENCE_LEDGER.md)).

**You need:** the app; [Chronoframe Test Drive.sparseimage](file:///Users/nishithnand/ChronoframeTestFixtures/Chronoframe%20Test%20Drive.sparseimage); [Verify practice folder](file:///Users/nishithnand/ChronoframeTestFixtures/Test%20sets/Verify%20practice%20folder/); [Choose Folders practice](file:///Users/nishithnand/ChronoframeTestFixtures/Test%20sets/Choose%20Folders%20practice/) (for 7c); your real organized archive and your 65,000-file library (for 7e).

**7a. Find a change on a drive**

- [ ] Put a practice copy on the test drive. Plug the drive in first if it's ejected.

```bash
ditto "/Users/nishithnand/ChronoframeTestFixtures/Test sets/Verify practice folder" "/Volumes/Chronoframe Test Drive/Verify practice folder"
```

- [ ] In **Verify**, choose that folder. Choose **Start Tracking This Folder as It Is Today**, then **Check Now**. **Check:** everything is unchanged.
- [ ] Damage one photo and delete another:

```bash
printf 'x' | dd of="/Volumes/Chronoframe Test Drive/Verify practice folder/IMG_0005.JPG" bs=1 seek=100 conv=notrunc
```

```bash
rm "/Volumes/Chronoframe Test Drive/Verify practice folder/IMG_0006.JPG"
```

- [ ] **Check Now.** **Check:**
  - both files appear, each with its path, the date last verified and the date the change was found;
  - **Export List…** opens in Numbers with the same rows.

**7b. Only photos and videos are checked**

- [ ] Reset the practice copy, then track it again:

```bash
rm -r "/Volumes/Chronoframe Test Drive/Verify practice folder" && ditto "/Users/nishithnand/ChronoframeTestFixtures/Test sets/Verify practice folder" "/Volumes/Chronoframe Test Drive/Verify practice folder"
```

- [ ] Change the `.xmp` and the `.txt`:

```bash
echo extra >> "/Volumes/Chronoframe Test Drive/Verify practice folder/notes.txt"; echo extra >> "/Volumes/Chronoframe Test Drive/Verify practice folder/IMG_0001.xmp"
```

- [ ] **Check Now.** **Check:**
  - neither changed file appears;
  - the screen says "Every tracked photo and video matches its record";
  - the scope note says sidecars and other files are not checked.
- [ ] Damage one photo (the `dd` command above) and **Check Now**. **Check:** it appears.

**7c. Verify and Find a Photo together**

- [ ] Organize `Test sets/Choose Folders practice/B` into a new folder on the test drive.
- [ ] Open Verify on that new folder. Choose **Start Tracking**. **Check:** the confirmation counts photos and videos only.
- [ ] In History, use **Find a Photo** to find one copied name. **Check:** it's found. Then in Verify, **Check Now** still says all unchanged.
- [ ] **Check:** in the sidebar, Verify comes right after Deduplicate.

**7d. Unplugged drive and automatic checks**

- [ ] With the drive tracked, quit, reopen and **Check Now** without choosing it again. **Check:** it works.
- [ ] Eject the drive and **Check Now**. **Check:** a plain "couldn't finish" message appears, and nothing is marked missing.
- [ ] Turn on **Check automatically**, choose **Every week**, and quit.
  - In System Settings, go to General, then Date & Time. Turn off automatic time and set the date 8 days ahead.
  - Reopen. **Check:** exactly one catch-up check runs, with a notification only if something changed.
  - Then set the date back to automatic.

**7e. Your real archive** (read-only, safe)

- [ ] In Verify, choose your real organized photo archive. Choose **Start Tracking This Folder as It Is Today**. **Check:** the confirmation names how many files matched copy receipts.
- [ ] **Check Now.** **Check:** everything reads unchanged.
- [ ] On your big library (65,000 files), track and check. Keep Activity Monitor open and note how long it took and the most memory Chronoframe used. **Check:** the app stays responsive and **Stop** works.

To rebuild the practice folder:

```bash
cd ~/ChronoframeTestFixtures && uv run --with pillow python make_test_sets.py verify
```

---

## Section 8: Fix camera clock (about 45 minutes)

Tracked in [planning#16](https://github.com/Nishith/chronoframe-planning/issues/16) (rows H-BCL-1 to 7 in the [camera-clock ledger](https://github.com/Nishith/Chronoframe/blob/main/docs/plan/batch-clock/EVIDENCE_LEDGER.md)).

**You need:** the app; [Clock fix - two cameras](file:///Users/nishithnand/ChronoframeTestFixtures/Test%20sets/Clock%20fix%20-%20two%20cameras/); [Clock fix - late-night travel photos](file:///Users/nishithnand/ChronoframeTestFixtures/Test%20sets/Clock%20fix%20-%20late-night%20travel%20photos/); [Clock fix - 20000 photos](file:///Users/nishithnand/ChronoframeTestFixtures/Test%20sets/Clock%20fix%20-%2020000%20photos/); for 8d, a real RAW+JPEG pair, a real Live Photo and the `.organize_cache.db` from one of your real destinations.

```bash
open "/Users/nishithnand/ChronoframeTestFixtures/Test sets/Clock fix - two cameras"
```

This folder has 110 Canon photos with the right time and 110 Nikon photos whose clock was **exactly 3 hours fast**. NIKON_0001 to NIKON_0020 were really taken late in the evening, so the fast clock pushed them into the next day.

**8a. Fix the clock and copy**

- [ ] Before you start, save fingerprints of the originals:

```bash
cd "/Users/nishithnand/ChronoframeTestFixtures/Test sets/Clock fix - two cameras" && shasum -a 256 * > ~/ChronoframeTestFixtures/Results/clock-before.txt
```

- [ ] In **Preview & Copy**, choose **Fix Camera Clock…**, pick **NIKON Z 6**, and **Shift Time** by **−3 hours**. Take a screenshot of the sheet. This is the press image.
- [ ] **Check:**
  - every row shows old date, new date, old folder and new folder;
  - NIKON_0001 to 0020 move back a day;
  - the list scrolls past 250 rows.
- [ ] Apply. **Check:** the copy button refuses until you press **Rebuild Preview**.
- [ ] Rebuild Preview, then copy to a new empty folder. Compare ten rows from the sheet (include two from NIKON_0001 to 0020) with the folders the copy made.
- [ ] **Check:** the originals are unchanged. This prints nothing if they are:

```bash
cd "/Users/nishithnand/ChronoframeTestFixtures/Test sets/Clock fix - two cameras" && shasum -a 256 * | diff - ~/ChronoframeTestFixtures/Results/clock-before.txt
```

**8b. Undo the fix**

- [ ] Quit, reopen and open the same preview. Press **Undo Last Batch**, then Rebuild Preview. **Check:** every photo is back in its original folder.
- [ ] Apply again, then undo with ⌘Z instead. **Check:** same result.
- [ ] Apply again, hand-edit one photo's date, then Undo Last Batch. **Check:**
  - your hand edit stays;
  - the message says how many were left as they are;
  - the button disappears when nothing is left to undo.

**8c. Late-night travel photos**

```bash
open "/Users/nishithnand/ChronoframeTestFixtures/Test sets/Clock fix - late-night travel photos"
```

These are 20 iPhone photos taken in Tokyo between 11 pm and 1 am. IMG_7000 to 7009 are from the evening of 4 Oct; IMG_7010 to 7019 are from just after midnight, 5 Oct. If you have real late-night travel photos from your iPhone, use those instead.

- [ ] Shift by +1 hour. **Check:** IMG_7000 to 7009 move to 5 Oct (Tokyo date, not UK or US date).
- [ ] Undo, then shift by −1 hour. **Check:** IMG_7010 to 7019 move to 4 Oct. The sheet and the rebuilt preview agree.

**8d. Things that need your own files**

- [ ] **RAW+JPEG and Live Photos.** Use a real RAW+JPEG pair and a real Live Photo (photo plus video). Select only the JPEG's camera. **Check:**
  - the RAW is listed "With …" and moves with it;
  - the Live Photo's video groups under "Unknown camera" and lands with its photo.
- [ ] **An old destination still works.** Copy the `.organize_cache.db` from one of your real destinations into a new empty folder. Preview the same source into that folder. **Check:**
  - your old date edits still show;
  - this command lists the columns `batch_id`, `bucket_tz_offset` and `date_conflict_accepted_source`, and shows the version `6`:

```bash
sqlite3 <that folder>/.organize_cache.db "PRAGMA table_info(ReviewOverrides); SELECT value FROM Meta WHERE key='schema_version';"
```

**8e. Big preview**

- [ ] Preview this folder of 20,000 photos and open **Fix Camera Clock…**. **Check:** the sheet opens in under 2 seconds, and typing in a filter stays smooth.

```bash
open "/Users/nishithnand/ChronoframeTestFixtures/Test sets/Clock fix - 20000 photos"
```

To rebuild the clock folders:

```bash
cd ~/ChronoframeTestFixtures && uv run --with pillow python make_test_sets.py clock
```

---

## Section 9: Protected folders (about 40 minutes)

Tracked in [planning#19](https://github.com/Nishith/chronoframe-planning/issues/19) (rows H-PRF-1 to 7 in the [protected-folders ledger](https://github.com/Nishith/Chronoframe/blob/main/docs/plan/protected-folders/EVIDENCE_LEDGER.md)).

**You need:** the app; [Protected folders library](file:///Users/nishithnand/ChronoframeTestFixtures/Test%20sets/Protected%20folders%20library/).

```bash
open "/Users/nishithnand/ChronoframeTestFixtures/Test sets/Protected folders library"
```

This folder holds a **Library** (3,000 photos) and a **Best Of** folder:
- 150 exact copies of Library photos;
- 10 slightly edited near-copies;
- a RAW+JPEG pair (`IMG_9001`) with its `.xmp`.

`Library/Imports` holds a copy of `IMG_9001.JPG` and 40 more ordinary duplicates.

**9a. Protected files are never deleted**

- [ ] Count the Best Of files first. Note the number.

```bash
find "/Users/nishithnand/ChronoframeTestFixtures/Test sets/Protected folders library/Best Of" -type f | wc -l
```

- [ ] In **Deduplicate**, choose **Protected folders library**. Click **Add Folder…** and pick **Best Of**. Start Scan.
- [ ] Before you change anything, open a group with one copy in Best Of. **Check:**
  - the Best Of copy shows a lock and Keep;
  - the other copy is marked Delete;
  - in a near-copy group with a Best Of member, nothing is pre-marked Delete.

  Take a screenshot of each.
- [ ] Accept every group. Read the footer; it should say how many files were kept because of the protected folder. Take a screenshot. Then Move to Trash.
- [ ] Count again. **Check:**
  - the number is the same as before;
  - `IMG_9001.DNG`, `IMG_9001.JPG` and `IMG_9001.xmp` are still in Best Of;
  - no Best Of file is in the Trash.

**9b. Renamed and odd folders**

- [ ] Reset the folder:

```bash
cd ~/ChronoframeTestFixtures && uv run --with pillow python make_test_sets.py protected
```

- [ ] Add Best Of as protected, then rename it to `Best Of 2` in Finder and reopen Deduplicate. **Check:**
  - the card says it can't find the folder;
  - the commit buttons are greyed out with a "paused" line.
- [ ] Try **Add Folder…** with:
  - the Protected folders library folder itself;
  - a folder outside it;
  - a Finder alias;
  - Best Of again.

  **Check:** each is refused with a plain message.
- [ ] Remove the missing entry and add `Best Of 2`. **Check:** commit works again.

**9c. Remembered, and protecting from a group**

- [ ] Add a protected folder, quit and reopen. **Check:** the list is still there.
- [ ] Scan, mark a file Delete and pause. In that group, click **Protect This Folder** on its folder. **Check:** the file turns to Keep immediately, and the footer count updates.

**9d. The App Store version** is checked in Section 13, on the fresh account.

---

## Section 10: Google Takeout dates (about 45 minutes)

Tracked in [planning#18](https://github.com/Nishith/chronoframe-planning/issues/18) (rows H-TKO-1 to 5 in the [Takeout ledger](https://github.com/Nishith/Chronoframe/blob/main/docs/plan/takeout-dates/EVIDENCE_LEDGER.md)).

**You need:** the app; [Takeout - 200 photos](file:///Users/nishithnand/ChronoframeTestFixtures/Test%20sets/Takeout%20-%20200%20photos/); [Takeout - 20000 photos](file:///Users/nishithnand/ChronoframeTestFixtures/Test%20sets/Takeout%20-%2020000%20photos/); for 10a, a real export from [Google Takeout](https://takeout.google.com) (needs your Google account).

**10a. Your real Takeout export**

- [ ] On Google Takeout, deselect all, then select only **Google Photos**, and pick **one album** of about 50 to 200 photos. The album needs at least one long file name, one edited photo, two photos with the same name and one video.
- [ ] Download it and unzip every zip into **one** folder.
- [ ] Run this, replacing `<Takeout folder>` with that folder's path. It counts the date files by name style:

```bash
find "<Takeout folder>/Google Photos" -type f -iname '*.json' ! -iname 'metadata.json' -exec basename {} \; | awk '{ n=tolower($0) } n ~ /\.supplemental-metadata\.json$/ {a++; next} n ~ /\.supplemental-[a-z-]*\.json$/ {b++; next} n ~ /\.(jpe?g|heic|png|gif|tiff?|webp|mp4|mov|m4v|avi|3gp)\.json$/ {c++; next} {d++} END {print "supplemental:" a+0, "supplemental-cut:" b+0, "name.ext.json:" c+0, "other:" d+0}'
```

- [ ] Preview the folder in Chronoframe. Count the rows under **Conflicting dates** and **Unknown date**. Send me the numbers and the names of any "other" files. Names only, no photos.

**10b. Choose the Takeout date** (works with the practice folder or your real one)

```bash
open "/Users/nishithnand/ChronoframeTestFixtures/Test sets/Takeout - 200 photos"
```

A quarter of these photos have a date 40 days off from the date Google recorded, and half carry no date at all.

- [ ] Make a backup copy to compare with later:

```bash
ditto "/Users/nishithnand/ChronoframeTestFixtures/Test sets/Takeout - 200 photos" ~/ChronoframeTestFixtures/Results/takeout-before
```

- [ ] Preview. Open a conflicting-date row, read the line and press **Use Google Takeout Date**. Do the same on an Unknown date row. **Check:** nothing changes until you press the button.
- [ ] Copy to a new empty folder. **Check:**
  - each chosen photo is in the date folder the line showed;
  - its `.json` file sits beside it.
- [ ] **Check:** the source is untouched. This prints nothing if so:

```bash
diff -r "/Users/nishithnand/ChronoframeTestFixtures/Test sets/Takeout - 200 photos" ~/ChronoframeTestFixtures/Results/takeout-before
```

- [ ] In History, Undo that copy. **Check:** each `.json` goes with its photo, and everything else stays.

**10c. Speed with 20,000 photos**

- [ ] Preview `Test sets/Takeout - 20000 photos` and time it with a stopwatch.
- [ ] Move the date files out:

```bash
cd "/Users/nishithnand/ChronoframeTestFixtures/Test sets" && rsync -a --remove-source-files --include='*/' --include='*.json' --exclude='*' "Takeout - 20000 photos/" "Takeout json moved out/"
```

- [ ] Preview again and time it. Send me both times; you decide whether the difference is acceptable.
- [ ] Put the date files back:

```bash
cd "/Users/nishithnand/ChronoframeTestFixtures/Test sets" && rsync -a --remove-source-files "Takeout json moved out/" "Takeout - 20000 photos/"
```

---

## Section 11: VoiceOver (about 60 minutes, one sitting)

Tracked in [planning#29](https://github.com/Nishith/chronoframe-planning/issues/29), plus the VoiceOver rows in [#15](https://github.com/Nishith/chronoframe-planning/issues/15), [#16](https://github.com/Nishith/chronoframe-planning/issues/16), [#18](https://github.com/Nishith/chronoframe-planning/issues/18) and [#19](https://github.com/Nishith/chronoframe-planning/issues/19).

**You need:** the app, and the test folders from the sections above to put something on each screen.

Turn VoiceOver on and off with ⌘F5. In each area, **check** that every button, row and status line is read with a sensible name. Do each area in English, then in German where it says so.

To start the app in German:

```bash
open -n "/Users/nishithnand/ChronoframeTestFixtures/Builds/Chronoframe (main).app" --args -AppleLanguages "(de)"
```

- [ ] **"See Every File…" list and Find a Photo** (English and German): each row reads what happened, the file's role and whether it is present.
- [ ] **Duplicates:** the "restored" banner and the idle card.
- [ ] **Photos import:** the preparation panel and the Resume card. Stop, Resume and Discard are named.
- [ ] **Choose Folders:** adding and removing folders (remove buttons name their folder), the layout picker and its example (read as one sentence), the preview summary, the Next step card and the Deduplicate lanes.
- [ ] **First run:** the two questions, the over-limit preview, the completion card, the three duplicate lanes and Quick Review.
- [ ] **Verify:** the workspace, the table, filters and both confirmations.
- [ ] **Fix camera clock** (English and German): fields, filters, a row, Apply, Undo Last Batch. Each row reads the file, old date and folder, and new date and folder. **Check:** the sheet never uses the words "run", "revert", "metadata" or "safe to delete".
- [ ] **Protected folders** (English and German): the card, a protected row, Protect This Folder and the footer. **Check:** the lock isn't the only clue. Turn on System Settings, Accessibility, Display, Differentiate without color.
- [ ] **Takeout** (English and German):
  - a conflicting-date row reads the chosen date, then the alternative;
  - a no-date row reads "No date found. Alternative date Google Takeout, …".
- [ ] **NAS Library:** VoiceOver, the keyboard only, larger text and reduced motion. Start it with NAS switched on:

```bash
open --env CHRONOFRAME_ENABLE_NAS=1 "/Users/nishithnand/ChronoframeTestFixtures/Builds/Chronoframe (main).app"
```

- [ ] **In German everywhere:** note any label that's cut off.

---

## Section 12: Read the wording (about 45 minutes, no tests to run)

Tracked in [planning#31](https://github.com/Nishith/chronoframe-planning/issues/31), [#36](https://github.com/Nishith/chronoframe-planning/issues/36), [#38](https://github.com/Nishith/chronoframe-planning/issues/38) and [#40](https://github.com/Nishith/chronoframe-planning/issues/40).

Read these as if a journalist were quoting them. Note anything that's wrong, scary or unclear.

- [ ] **What's New and the App Review note, English and German:** read them in [pull request #331](https://github.com/Nishith/Chronoframe/pull/331/files). Decide whether the NAS Library line stays (only if NAS is switched on after Section 14). Merge it when you're happy.
- [ ] **Verify, in German:** every screen, the notification and the confirmations.
- [ ] **Verify, read aloud:** the "not tracked" note, the scope note and the advice on findings. **Check:**
  - no "safe";
  - no promise about damage from before tracking started;
  - nothing suggests sidecars or other files are checked.
- [ ] **Takeout:** every new screen line, plus the Takeout parts of the [FAQ](https://github.com/Nishith/Chronoframe/blob/main/docs/FAQ.md), [TROUBLESHOOTING](https://github.com/Nishith/Chronoframe/blob/main/docs/TROUBLESHOOTING.md) and [SAFETY_AND_RECOVERY](https://github.com/Nishith/Chronoframe/blob/main/docs/SAFETY_AND_RECOVERY.md) docs. **Check:** nothing says or hints that it's safe to delete anything from Google, or that the folder is a complete backup. Also approve or remove the one FAQ sentence about your Google account.
- [ ] **Photos import screen and FAQ:** the wording says edits are only included when the option is on.
- [ ] **App Store text, website and compare page:** do they use the new button names, "Choose Folders", "Preview & Copy" and "Start Copying"? List any mismatches. Read the [App Store text](https://github.com/Nishith/Chronoframe/blob/main/docs/APP_STORE_METADATA.md), the [website](https://chronoframe.app) and its compare page.

---

## Section 13: The App Store version on a fresh Mac account (about 90 minutes)

Tracked in [planning#24](https://github.com/Nishith/chronoframe-planning/issues/24), [#25](https://github.com/Nishith/chronoframe-planning/issues/25) and [#26](https://github.com/Nishith/chronoframe-planning/issues/26) (the first-run rows H-FRX-1 to 8).

**You need:** a TestFlight build made with [ui/archive-mas.sh](https://github.com/Nishith/Chronoframe/blob/main/ui/archive-mas.sh) ([release steps](https://github.com/Nishith/Chronoframe/blob/main/docs/APP_STORE_RELEASE.md)); [First run - 300 files with 20 copies](file:///Users/nishithnand/ChronoframeTestFixtures/Test%20sets/First%20run%20-%20300%20files%20with%2020%20copies/); [First run - 900 files over six months](file:///Users/nishithnand/ChronoframeTestFixtures/Test%20sets/First%20run%20-%20900%20files%20over%20six%20months/); [Duplicates - 5000 photos](file:///Users/nishithnand/ChronoframeTestFixtures/Test%20sets/Duplicates%20-%205000%20photos/); [Chronoframe Test Drive.sparseimage](file:///Users/nishithnand/ChronoframeTestFixtures/Chronoframe%20Test%20Drive.sparseimage); your real collection and your 65,000-file library (on your own account).

These checks need the real App Store build, because only it has the free limits and the sandbox.

1. **Make the build.** Run `ui/archive-mas.sh` from a checkout of `main`, upload the `.pkg` with Transporter, then install it through TestFlight.
2. **Make a fresh account.** In System Settings, open Users & Groups and click Add User. Log in to that user (Apple menu, then Log Out, or use fast user switching). Install the TestFlight build there.
3. **Copy the test folders over.** The fresh account can't read your home folder, so copy the three test sets above onto the test drive first:

```bash
open "/Users/nishithnand/ChronoframeTestFixtures/Chronoframe Test Drive.sparseimage"
```

```bash
cd "/Users/nishithnand/ChronoframeTestFixtures/Test sets" && ditto "First run - 300 files with 20 copies" "/Volumes/Chronoframe Test Drive/First run - 300 files with 20 copies" && ditto "First run - 900 files over six months" "/Volumes/Chronoframe Test Drive/First run - 900 files over six months" && ditto "Duplicates - 5000 photos" "/Volumes/Chronoframe Test Drive/Duplicates - 5000 photos"
```

On the fresh account:

- [ ] **First copy and Undo.** Organize `First run - 300 files with 20 copies` into an empty folder. **Check:**
  - the preview and the completion screen both show the "accounted for" line, and the numbers add up to 300;
  - **Undo This Copy…** removes exactly the copies;
  - the free allowance goes back to 500;
  - the source is unchanged.
- [ ] **Over the free limit.** Preview `First run - 900 files over six months`. **Check:**
  - the preview states the free limit before you click anything;
  - the suggested month is the newest one that fits;
  - the free button copies only that month after you confirm;
  - "Unlock to Copy Everything" shows the file count, the one-time line and the price;
  - **Not Now** changes nothing.
- [ ] **Free duplicate removal.** Deduplicate `Duplicates - 5000 photos` and approve more than 100 duplicates. **Check:**
  - the footer states the free limit;
  - "Move N Files to Trash Free" asks first, removes whole groups only and never goes past the limit;
  - after the next scan, the waiting groups keep your choices and nothing is pre-approved;
  - History can put the files back.
- [ ] **Guided setup.** On first launch, **check:**
  - Choose Folders shows the two questions;
  - each place button opens the picker in that place;
  - the destination step shows the folder size and the drive's free space;
  - a drive that's too small warns you but lets you continue;
  - "Use the full setup screen" switches to the old screen, and the questions never come back.
- [ ] **Protected folders in the App Store version.** Choose a Deduplicate folder on the test drive that you have never used for Organize, add a protected folder inside it, quit and reopen, then scan. **Check:** the protected folder is not shown as missing or unavailable, and Move to Trash works for files outside it.
- [ ] **Choosing folders.** Add three folders, quit and reopen. **Check:** they're still listed, and overlapping choices are refused.
- [ ] **Verify:**
  - choose a folder on the test drive, quit, reopen and Check Now without choosing it again;
  - eject the drive and Check Now, which should give a plain message;
  - run a check and **Export List…** to the Desktop. **Check:** you get a CSV file, not an error.

Back on **your own account**, with the same build:

- [ ] Your layout is still Year/Month/Day, and a new copy lands beside your existing day folders.
- [ ] **Your real collection.** Preview it (at least 20,000 files). **Check:**
  - the reading step says nothing is being copied;
  - the time is within the "5 to 15 minutes" the screen promises (note the real time);
  - the ready preview shows photos from the newest month.
- [ ] **Your 65,000-file library.** Preview & Copy into a throwaway folder. **Check:**
  - the opening sentence has the right total and date range;
  - the exception counts match the Review tab;
  - the app stays responsive.

---

## Section 14: NAS (about 2 hours, needs your Synology)

Tracked in [planning#32](https://github.com/Nishith/chronoframe-planning/issues/32). NAS is required for 2.1.

**You need:** the app; your Synology share mounted in Finder, including one share your account can only read; the detailed steps for each row in the [NAS v1 ledger](https://github.com/Nishith/Chronoframe/blob/main/docs/plan/nas-v1/EVIDENCE_LEDGER.md) (H3 to H8) and the [NAS public ledger](https://github.com/Nishith/Chronoframe/blob/main/docs/plan/nas-public/EVIDENCE_LEDGER.md) (H-NASP-3 and the flag).

Start the app with NAS switched on:

```bash
open --env CHRONOFRAME_ENABLE_NAS=1 "/Users/nishithnand/ChronoframeTestFixtures/Builds/Chronoframe (main).app"
```

The four results already recorded (H1, H2, H6, H8) are in Section 2.

- [ ] **Remembered after a restart (H3).** Choose the share, assess it, quit and reopen. **Check:** your saved review comes back. Then remount the share under a different path. **Check:** the app recognises it as the same library.
- [ ] **Read-only (H4).** Assess a share your account can only read. Compare the NAS's change history before and after. **Check:** nothing changed.
- [ ] **Disconnects (H5).**
  - Unplug the network, then sleep and wake the Mac, once during a scan and once during a copy.
  - **Check:** the scan ends with "waiting for your NAS" and loses nothing, and the copy stops cleanly and picks up again.
- [ ] **Speed (H7 and H8).** On the reference folder, note how fast buttons react (under a quarter of a second) and how fast Stop works (1 to 2 seconds). Also note Chronoframe's memory in Activity Monitor during an assessment. The VoiceOver half of H7 is in Section 11.
- [ ] **Copying into the NAS is refused (H-NASP-3).** Set the Organize destination to a folder on the share and press Preview, then Transfer. **Check:**
  - both refuse with the plain message before doing anything;
  - no report file appears on the share.
- [ ] **When all of the above pass:** tell me "switch NAS on" and I'll make the change that shows NAS Library in the release.

---

## Section 15: Things that need someone else, or your camera

- [ ] **A first-time user.** Ask someone who has never used Chronoframe to organize two folders and remove duplicates, with no help. Write down every moment they hesitate or ask what a word means. Tracked in [planning#31](https://github.com/Nishith/chronoframe-planning/issues/31). Give them the app and two folders, for example [Choose Folders practice](file:///Users/nishithnand/ChronoframeTestFixtures/Test%20sets/Choose%20Folders%20practice/) A and B.
- [ ] **New screenshots for the docs and website.** The current [docs/screenshots](https://github.com/Nishith/Chronoframe/tree/main/docs/screenshots) are from May and show old buttons. You can take them, or let an AI session do it if you answered yes to decision 3. Tracked in [planning#37](https://github.com/Nishith/chronoframe-planning/issues/37).

---

## Section 16: Things I'll run for you (5 minutes of your time each)

These are the automated screen tests. Each takes about 7 minutes. When I start one, a macOS password or Touch ID prompt appears. Approve it and don't touch the Mac until I say it's done. Tracked in [planning#30](https://github.com/Nishith/chronoframe-planning/issues/30).

- [ ] Fix camera clock screen tests.
- [ ] Protected folders screen tests.
- [ ] The full screen test suite with its accessibility audit (also covers Choosing Folders and First run).

---

## Section 17: Release day

These come last, after every section above is done.

- [ ] **Final full check.** I run the automated release gates on the exact commit that will ship ([planning#34](https://github.com/Nishith/chronoframe-planning/issues/34)). You approve the macOS prompt.
- [ ] **Walk through the reviewer sample library** from start to finish, on the release build, following the [walkthrough](https://github.com/Nishith/Chronoframe/blob/main/docs/REVIEWER_SAMPLE_LIBRARY.md). The library is already made: [Chronoframe Sample Library](file:///Users/nishithnand/ChronoframeTestFixtures/Press/Chronoframe%20Sample%20Library/) and its [zip for the press page](file:///Users/nishithnand/ChronoframeTestFixtures/Press/Chronoframe-Sample-Library-2.1.zip). Work on a copy, since the walkthrough changes the folder. Tracked in [planning#21](https://github.com/Nishith/chronoframe-planning/issues/21).
- [ ] **Make the App Store build and submit it.** Run [ui/archive-mas.sh](https://github.com/Nishith/Chronoframe/blob/main/ui/archive-mas.sh), upload with Transporter, paste What's New from [APP_STORE_METADATA.md](https://github.com/Nishith/Chronoframe/blob/main/docs/APP_STORE_METADATA.md) (after #331 merges), update the App Review note with the 2.1 addendum, and submit. Tracked in [planning#39](https://github.com/Nishith/chronoframe-planning/issues/39) and [#40](https://github.com/Nishith/chronoframe-planning/issues/40).
- [ ] **Publish the technical post and the press page.** Drafts: [technical post](https://github.com/Nishith/Chronoframe/blob/main/marketing/press-2.1/technical-post.md) and [press page](https://github.com/Nishith/Chronoframe/blob/main/marketing/press-2.1/press-page.md). Read them, tell me what to change, and I'll publish them with the sample library zip. Tracked in [planning#22](https://github.com/Nishith/chronoframe-planning/issues/22).

---

## Section 18: After 2.1 is live

These are in the 2.1 milestone but happen after the release.

- [ ] **Check the public store** in a few storefronts other than the US: listing, screenshots, preview and the free price ([planning#43](https://github.com/Nishith/chronoframe-planning/issues/43)).
- [ ] **Fresh install from the public store** on a clean account: free allowance, a real purchase and Restore ([planning#44](https://github.com/Nishith/chronoframe-planning/issues/44)).
- [ ] **Check the live website**: video, allowance terms, privacy and support links, download button ([planning#45](https://github.com/Nishith/chronoframe-planning/issues/45)). Site: [chronoframe.app](https://chronoframe.app).
- [ ] **Play the films once with sound and once muted**, on a phone too ([planning#47](https://github.com/Nishith/chronoframe-planning/issues/47)):
  - App Store preview: [with sound](file:///Users/nishithnand/Code/Chronoframe/marketing/app-preview/exports/Chronoframe-App-Store-Preview.mp4), [silent](file:///Users/nishithnand/Code/Chronoframe/marketing/app-preview/exports/Chronoframe-App-Store-Silent.mp4);
  - YouTube: [4K](file:///Users/nishithnand/Code/Chronoframe/marketing/social-video/exports/Chronoframe-YouTube-4K.mp4), [1080p](file:///Users/nishithnand/Code/Chronoframe/marketing/social-video/exports/Chronoframe-YouTube-1080p.mp4);
  - vertical: [1080x1920](file:///Users/nishithnand/Code/Chronoframe/marketing/social-video/exports/Chronoframe-Social-Vertical-1080x1920.mp4);
  - product film: [with sound](file:///Users/nishithnand/Code/Chronoframe/marketing/product-video/exports/Chronoframe-Product-Film-1080p.mp4), [silent](file:///Users/nishithnand/Code/Chronoframe/marketing/product-video/exports/Chronoframe-Product-Film-1080p-silent.mp4).
- [ ] **Upload to YouTube, unlisted first**, then publish ([planning#48](https://github.com/Nishith/chronoframe-planning/issues/48)). Files in [social-video/exports](file:///Users/nishithnand/Code/Chronoframe/marketing/social-video/exports/): the 4K video, [thumbnail](file:///Users/nishithnand/Code/Chronoframe/marketing/social-video/exports/Chronoframe-YouTube-Thumbnail.jpg), captions and the vertical video with its [poster](file:///Users/nishithnand/Code/Chronoframe/marketing/social-video/exports/Chronoframe-Vertical-Poster.png). Titles and descriptions: [publishing-copy.md](https://github.com/Nishith/Chronoframe/blob/main/marketing/social-video/publishing-copy.md).
- [ ] **Announce** on YouTube and in communities, after the store and site checks pass, saying you're the developer ([planning#49](https://github.com/Nishith/chronoframe-planning/issues/49)).
- [ ] **Watch support, reviews and crashes** daily for the first week ([planning#50](https://github.com/Nishith/chronoframe-planning/issues/50)).
- [ ] **Fill in the marketing numbers** from App Store Connect and site analytics: the baseline ([planning#51](https://github.com/Nishith/chronoframe-planning/issues/51)), the weekly rows ([#52](https://github.com/Nishith/chronoframe-planning/issues/52)) and the targets ([#53](https://github.com/Nishith/chronoframe-planning/issues/53)).

---

## What's in each test folder

All in [ChronoframeTestFixtures](file:///Users/nishithnand/ChronoframeTestFixtures/).

| Folder | What it is | Used in |
|---|---|---|
| [`H-FAA-1 10000 photos`](file:///Users/nishithnand/ChronoframeTestFixtures/H-FAA-1%2010000%20photos/) | 10,000 photos plus 100 `.xmp` sidecars, 2019 to 2024 | Section 3 |
| [`H-FAA-7 unreadable photos`](file:///Users/nishithnand/ChronoframeTestFixtures/H-FAA-7%20unreadable%20photos/) | 3 photos locked so the app can't read them | Section 3 |
| [`Chronoframe Test Drive.sparseimage`](file:///Users/nishithnand/ChronoframeTestFixtures/Chronoframe%20Test%20Drive.sparseimage) | A 2 GB pretend external drive | Sections 3, 7, 13 |
| [`PIRSmall (2 GB drive).sparseimage`](file:///Users/nishithnand/ChronoframeTestFixtures/PIRSmall%20%282%20GB%20drive%29.sparseimage) | A small drive, to run out of space | Section 6 |
| [`Test sets/Duplicates - 5000 photos`](file:///Users/nishithnand/ChronoframeTestFixtures/Test%20sets/Duplicates%20-%205000%20photos/) | 5,000 photos: 519 exact copies and 200 burst look-alikes | Sections 4, 13 |
| [`Test sets/Duplicates - two identical photos`](file:///Users/nishithnand/ChronoframeTestFixtures/Test%20sets/Duplicates%20-%20two%20identical%20photos/) | 2 identical photos, for a quick try | any |
| [`Test sets/Choose Folders practice`](file:///Users/nishithnand/ChronoframeTestFixtures/Test%20sets/Choose%20Folders%20practice/) | Folders A (with A/Inside), B, C and an empty Organized | Sections 5, 7, 15 |
| [`Test sets/Edits - organize folder`](file:///Users/nishithnand/ChronoframeTestFixtures/Test%20sets/Edits%20-%20organize%20folder/) | Photos with `.xmp` and `.AAE` sidecars, and one sidecar shared by two photos | Section 5 |
| [`Test sets/Edits - duplicates folder`](file:///Users/nishithnand/ChronoframeTestFixtures/Test%20sets/Edits%20-%20duplicates%20folder/) | Duplicate HEICs with an `.AAE`, and an edited copy | Section 5 |
| [`Test sets/Verify practice folder`](file:///Users/nishithnand/ChronoframeTestFixtures/Test%20sets/Verify%20practice%20folder/) | 30 photos, one `.xmp`, one `.txt` | Section 7 |
| [`Test sets/Clock fix - two cameras`](file:///Users/nishithnand/ChronoframeTestFixtures/Test%20sets/Clock%20fix%20-%20two%20cameras/) | 110 Canon photos (right time), 110 Nikon photos (3 hours fast) | Section 8 |
| [`Test sets/Clock fix - late-night travel photos`](file:///Users/nishithnand/ChronoframeTestFixtures/Test%20sets/Clock%20fix%20-%20late-night%20travel%20photos/) | 20 Tokyo photos taken 11 pm to 1 am | Section 8 |
| [`Test sets/Clock fix - 20000 photos`](file:///Users/nishithnand/ChronoframeTestFixtures/Test%20sets/Clock%20fix%20-%2020000%20photos/) | 20,000 photos from two cameras | Section 8 |
| [`Test sets/Protected folders library`](file:///Users/nishithnand/ChronoframeTestFixtures/Test%20sets/Protected%20folders%20library/) | Library, a Best Of folder with copies and a RAW+JPEG pair | Sections 4, 9 |
| [`Test sets/Takeout - 200 photos`](file:///Users/nishithnand/ChronoframeTestFixtures/Test%20sets/Takeout%20-%20200%20photos/) | A Google Takeout-shaped folder with `.json` date files | Section 10 |
| [`Test sets/Takeout - 20000 photos`](file:///Users/nishithnand/ChronoframeTestFixtures/Test%20sets/Takeout%20-%2020000%20photos/) | The same shape, 20,000 photos | Section 10 |
| [`Test sets/First run - 300 files with 20 copies`](file:///Users/nishithnand/ChronoframeTestFixtures/Test%20sets/First%20run%20-%20300%20files%20with%2020%20copies/) | 280 photos plus 20 exact copies | Section 13 |
| [`Test sets/First run - 900 files over six months`](file:///Users/nishithnand/ChronoframeTestFixtures/Test%20sets/First%20run%20-%20900%20files%20over%20six%20months/) | 900 photos spread over January to June 2025 | Section 13 |
| [`Press/Chronoframe Sample Library`](file:///Users/nishithnand/ChronoframeTestFixtures/Press/Chronoframe%20Sample%20Library/) | The 33-file reviewer sample library, and its zip | Section 17 |

To rebuild a folder, run the command below. Replace `protected` with one of: `verify`, `clock`, `protected`, `duplicates`, `firstrun`, `takeout`, `edits`, `folders`. To rebuild the Section 3 folders, use `uv run --with pillow python make_fixtures.py`.

```bash
cd ~/ChronoframeTestFixtures && uv run --with pillow python make_test_sets.py protected
```

When 2.1 has shipped, delete everything with `rm -rf ~/ChronoframeTestFixtures`. It's about 400 MB.
