# Chronoframe Quick Start

This guide follows version 2.1, which is not on the Mac App Store yet (checked December 23, 2026). In version 2.0, some screens and names differ.

Get your photos organized in 5 minutes.

## Installation

1. [Download Chronoframe from the Mac App Store](https://apps.apple.com/us/app/chronoframe/id6771245052?mt=12)
2. Open the app on macOS 14 or later

## Organize Photos

Use this when you want Chronoframe to copy messy folders into a cleaner date-based library.

### Step 1: Choose Folders

When you open Chronoframe with nothing set up, **Choose Folders** asks two questions instead of showing the full screen:

- **Where are most of your photos?** Click **Pictures Folder**, **Desktop**, **Downloads**, **An External Drive** or **Somewhere Else…**. The first four open the folder picker at that place (**An External Drive** opens the list of drives); **Somewhere Else…** opens it where it usually starts. You still choose the folder in the picker. Chronoframe only reads it. If your photos are in the Apple Photos app, click **My photos are in the Apple Photos app** instead.
- **Where should the organized copy go?** Click **Choose a Folder…**. Chronoframe shows how much your folder holds, with the number of files when it could read everything, and how much free space the destination drive has. The size is an estimate ("about"), and when Chronoframe cannot read everything it says "at least". If the folder may not fit, it warns you but does not stop you. The screen says the copy pauses safely if space runs out. Click **Look at My Photos** to build the preview. Nothing is copied. A very large collection can take 5 to 15 minutes to read. For Apple Photos, the button is **Choose Photos to Copy**, which opens the Apple Photos screen instead of building a preview. No folder size is shown for Photos.

**Use the full setup screen** is on both questions and takes you to the full **Choose Folders** screen, and the questions do not come back. If you quit before finishing, the questions return on the next launch only when you had not yet chosen a folder; once a folder is chosen you see the full screen from then on. If you already have folders, history or saved setups, you see the full screen from the start. The numbered steps below are the full screen.

1. Open **Organize → Choose Folders**
2. Click **Add Folders…** and choose the folders that hold your photos. You can pick more than one — see [Organizing several folders at once](#organizing-several-folders-at-once)
3. Click **Choose Destination…** and choose where organized photos should go
4. A new install organizes into **Year / Month** folders (`YYYY/MM`) by default. If Chronoframe finds folders saved from earlier use, the default stays **Year / Month / Day** (`YYYY/MM/DD`). A layout you chose yourself is never changed. To use **Year / Month / Day**, **Year / Month**, **Year**, **Year / Month / Event** or **One folder**, change the **Folder layout** menu under the destination, or change it in **Settings → Layout**. When the preview is ready, you can also switch between **Year / Month**, **Year / Month / Day** and **Year** there (see step 6).

### Step 2: Preview Your Plan

5. Click **Preview Plan**
   - Chronoframe scans your folders, resolves dates, and builds a plan — nothing is copied yet. While it works, the screen says your originals are never changed, and you can keep using your Mac
   - This takes 10–60 seconds depending on your library size
6. When it finishes, **Preview & Copy** shows the plan: a headline saying how many photos and videos will be copied, a **What will happen** card that lists anything unusual, a timeline of your library, and counts for what was found, what will be copied, what is already there, exact copies, and problems
   - The first line of the **What will happen** card says whether every photo and video Chronoframe found is listed below. If the numbers do not add up, the line says how many do not add up and asks you to rebuild the preview before copying
   - The newest month is selected in the timeline, so a sample from that month is on screen when the preview opens. Select another month to see a sample from it
   - **How your library will be arranged** shows the newest folders the copy will make and how many new files each gets, in three layouts: **Year / Month**, **Year / Month / Day** (a line notes each day gets its own folder) and **Year**. Click a layout to use it. Chronoframe rebuilds the preview, and nothing is copied. While a copy or Deduplicate is running, or when the preview cannot be rebuilt, the layouts cannot be changed. If the preview came from a watched folder or the Apple Photos app, or you use **Year / Month / Event** or **One folder**, it shows your layout on one line instead, and you change it in **Settings**. Under it: "You can change this later with Reorganize, which needs the unlock."
   - **Status, reports and logs** is closed on a ready preview. Open it for the **Status** card and **Reports and Logs**, with buttons to open the destination and the preview report

### Step 3: Review (Optional)

7. In the **Review** tab, pick a filter to see:
   - **Needs Attention**: Photos with no date, a date Chronoframe is unsure about, or a file it could not read
   - **Unknown Date**: Photos with no date, which go to the `Unknown_Date` folder unless you set one
   - **Low Confidence**: Photos with a date Chronoframe is unsure about
   - **Duplicates**: Exact copies of another file, set aside in the `Duplicate` folder
   - **Skipped**: Files that are already in your organized library
   - **Ready**: Photos ready to copy

8. For uncertain items, you can edit the date or event right in Review and click **Save**
9. Click **Rebuild Preview** after any edits

### Step 4: Copy

10. Review the plan one more time
11. Click **Start Copying** on the **Preview & Copy** screen (or choose **Start Copying** from the **Organize** menu), then confirm in the **Start copying?** prompt
    - Files are copied to destination, written safely, and verified
    - You'll see live progress and a summary when done
    - If the plan is larger than your free limit, **Start Copying** is replaced by a free copy of one month and an unlock button. See [If your plan is larger than the free limit](#if-your-plan-is-larger-than-the-free-limit)

### Step 5: Keep Your Originals Safe

12. **Your original folders stay untouched.** Nothing is deleted or modified. Preview Plan copies nothing; Chronoframe copies only after you click **Start Copying** and confirm.
13. You can review the report and the receipt for each copy under **History**
14. If something went wrong, click **Undo This Copy…** on the completion screen, or open **History** and click **Undo** next to the copy in the **Undo Center**
15. If a copy was interrupted, reopen Chronoframe with the destination drive connected. History will reconcile recorded work or show **Needs Drive** / **Manual Recovery Needed** when it cannot safely finish on its own.

That's it. Your photos are now organized.

## Organizing several folders at once

Use this when your photos are spread across more than one folder.

- **Build the list.** In **Organize → Choose Folders**, the **Folders to organize** list holds every folder you add. **Add Folders…** opens a folder picker where you can select several folders at once. You can also drag folders onto the Choose Folders window; dropped folders are added to the list, not swapped in for it.
- **Remove a folder.** Click the minus button on its row. Rows can't be removed while a preview or copy is running or while a saved profile is selected.
- **Folders inside folders.** Adding a folder that is already inside a listed folder is refused with a message, because the listed folder already covers it. Adding a folder that contains folders you already listed replaces those with the larger one. Adding the same folder twice does nothing.
- **Keep the destination apart.** A listed folder and the destination can't be the same folder, and neither may sit inside the other. Chronoframe refuses the folder when you add it, or the destination when you choose it, and the engine checks again before a preview or a copy.
- **The list is remembered.** Chronoframe restores your list when you reopen it. A folder it can no longer find is dropped from the list.
- **Profiles hold one folder.** A saved profile stores a single folder, so Chronoframe won't save a profile while two or more folders are listed. It keeps remembering the list instead.

## If your plan is larger than the free limit

This applies to the Mac App Store build while its free allowance is in use. Scanning and previews are always free.

When a plan has more files than the free allowance has left, the **Preview & Copy** screen says so before you click anything: it shows how many files you can copy free and how many the plan has. **Start Copying** is not shown. You get these instead:

- **Copy {Month Year} Free…** copies one whole month of new photos and videos for free. Chronoframe suggests the newest month that fits in what is left. If no month fits, it suggests the first days of the newest month instead.
- **Choose Another Month** lists each month that has new photos or videos, with its file count. A month that is too large for the free limit is greyed out unless it is the suggested one.
- **Unlock to Copy Everything** opens the unlock sheet. It says how many files unlocking lets you organize, and that it is a one-time purchase with Family Sharing and no subscription.

A free month holds only new photos and videos and their edit and metadata (sidecar) files. It never includes exact copies of other files, and it never includes files with no date.

Pressing **Copy {Month Year} Free…** copies nothing. A sheet opens with the files listed under **Show these {N} files**, and Chronoframe copies only those files after you click **Copy These {N} Files**. If your free copies are already used up, the screen says so and shows only **Unlock to Copy Everything**. If no month has new dated files, only **Unlock to Copy Everything** is shown.

After a free copy, the completion screen says how many photos and videos it handled and how many are waiting for the next copy, with an **Unlock to Copy the Rest** button while the free limit applies.

## What happens after a copy

When a copy finishes, the **Preview & Copy** screen says **Copy complete** and how many photos and videos are now in your organized library. Your originals were not changed.

- **Is everything accounted for?** The first line of the **Summary** card says whether every photo and video Chronoframe found is accounted for: copied, already in your library, or could not be read. If the numbers do not add up, the line says so and points you to **History** for the full record. If some planned files were not copied, it says how many, says your originals were not changed, and points you to **Problems**. After a free copy, it says how many are waiting for the next copy.
- **Receipt and undo.** The report and the receipt for undoing that copy are in **History**. You can also click **Undo This Copy…** in the **Summary** card. It asks you to confirm, then does the same thing as **Undo** in **History**: it removes only the files that copy made, and only if their contents still match the receipt. The button appears once History has found the receipt.
- **More folders.** Click **Add Another Folder** to go back to **Choose Folders**. Photos already in your library are skipped.
- **Next step.** If at least one file was copied, a **Next: remove extra copies** card appears directly under the **Copy complete** message. If the copy set aside exact copies, it says how many went to the `Duplicate` folder. Click **Find Duplicates** to open **Deduplicate**.
- **Find Duplicates only opens Deduplicate.** It doesn't start a scan or change the folder to scan; you choose that and click **Start Scan** yourself. Deduplicate removes nothing until you approve it, and approved files go to the macOS Trash.

## Deduplicate Photos and Videos

Use this when you want Chronoframe to find exact photo and video copies plus similar photos so you can choose what to keep.

1. Open **Deduplicate**
2. Click **Choose Folder…** to pick the folder to scan, or reuse a recent one
3. Pick a **Detection** preset (**Exact copies**, **Balanced**, or **Similar shots**) and click **Start Scan**
4. Review each group — compare candidates side by side and choose what to keep
5. Click **Accept Identical Copies** to accept the groups whose files are the same file, byte for byte, then click **Move to Trash** to remove the files you approved

Review sorts the groups into three lanes:

- **Identical copies.** Every file in the group is the same file, byte for byte. **Accept Identical Copies** accepts all of these groups in one step.
- **Nearly identical.** These groups are still labelled Safe, but the files are not the same byte for byte. **Quick Review** walks you through them one at a time. After the first group, **Accept the Rest (N)** appears, and it accepts every nearly identical group you have not reviewed yet.
- **Look-alikes and less certain groups.** You look at these one by one; **Quick Review** opens them too. Every photo in them starts on **Keep**, so nothing is selected until you mark a photo **Delete** or accept the suggestion.

Accepting only marks the files. Nothing moves to the Trash until you click **Move to Trash** and confirm.

Chronoframe always suggests keeping one photo in every group. If a group you have accepted has every photo marked Delete, the screen says so and skips that group until you mark one photo Keep. Its photos stay even when their RAW+JPEG or Live Photo partners are being removed in another group.

Chronoframe does not permanently delete files from Deduplicate. It sends selected files to the macOS Trash. Similar-photo, burst, RAW+JPEG, and Live Photo analysis applies to photos. Exact video copies are always detected, and an off-by-default setting can surface visually similar transcodes and re-exports for review; visual video matches are never auto-accepted.

The commit summary and executor use the same content-verified plan. If a planned file or pair changes after the scan, Chronoframe leaves it untouched and asks you to scan again.

### If your reviewed groups are more than the free allowance

This applies to the Mac App Store build while its free allowance is in use. When the groups you reviewed hold more files than the free allowance has left, the footer says how many duplicates you can remove free and how many your reviewed groups hold. If at least one whole group fits, **Move N Files to Trash Free** moves whole groups, up to the limit, after the usual confirmation, and **Unlock to Remove All N** opens the unlock sheet. When no free removals are left, the footer says so.

After a free removal, the choices you made for the groups still waiting are saved. Scan the same folder again and they come back, only for files that have not changed. Restored choices are only a starting point, and nothing moves to the Trash until you confirm.

## Import from Apple Photos

Set up your organize destination first; imports land there.

1. Open **Photos** and allow access to your library. macOS has no read-only choice, but Chronoframe only reads
2. Select photos and videos. Turn on **Include edited versions** if you also want the edited version of each edited still photo, saved as `<name>-edited` beside the original. Edited videos and Live Photos are not included
3. Choose **Review & Import**, check the preview, then start the copy

If preparing the items stops partway, choose **Resume Import** to carry on. See [Photos import issues](./TROUBLESHOOTING.md#photos-import-issues).

## Watch folders for new photos

In **Organize → Watched Folders**, add the folders that keep receiving photos. Chronoframe shows about how many new items each one has. Nothing is copied on its own: choose **Review & Import** to see the exact plan, then confirm it.

## Check an archive with Verify

1. Open **Verify**, choose the folder, and click **Check Now**
2. After the first complete check, choose **Start Tracking This Folder as It Is Today**
3. Check again later, or turn on **Check automatically while Chronoframe is open**. Verify lists photos and videos that changed or went missing

Verify only reads the folder, and it is free. It can't repair a file, so restore a damaged one from your own backup. See the [FAQ](./FAQ.md#features--capabilities).

## Find where a photo went

Open **History**, choose **Find a Photo**, and type the original file name. Each result shows where the file is now, which copy put it there, and whether it is still there.

## Tips

- **Edit uncertain dates.** If a photo has an unknown date, fix it in Review and Chronoframe will use your correction.
- **Review duplicate groups carefully.** Exact copies are straightforward, but similar shots still need your judgment.
- **Keep destination support files during recovery.** Do not remove `.organize_cache.db` or `.organize_logs/` while a copy is active or History shows interrupted work.
- **Chronoframe never deletes or changes your originals.** Copying leaves them where they are, so whether to keep them afterwards is your decision. Check the organized library first if you want to be sure everything looks right.
- **Keyboard shortcuts** (once you're comfortable):
  - `Cmd+R` to preview
  - `Cmd+Return` to start copying
  - `Cmd+,` for Settings, `Cmd+?` for Help

## Need Help?

- **Preview taking a long time, or “already using this destination”?** See [Troubleshooting](./TROUBLESHOOTING.md).
- **Other questions?** See the [FAQ](./FAQ.md) or the [README](../README.md).
