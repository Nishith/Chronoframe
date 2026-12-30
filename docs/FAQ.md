# Frequently Asked Questions

These answers follow version 2.1, which is not on the Mac App Store yet (checked December 23, 2026). Version 2.0 does not have every feature described here.

## Safety & Originals

**Q: Will Chronoframe delete or modify my original photos?**

A: No. Chronoframe only *reads* the folders you add to organize. Your originals are never moved, modified, or deleted. You control when (and whether) to delete them.

**Q: What if something goes wrong while Chronoframe is copying?**

A: Chronoframe writes files atomically (to a temporary location, then renames them into place), records mutation state durably, and reconciles interrupted work on the next launch. A completed copy is re-hashed by default; an incomplete temporary copy is never presented as a finished media file. Use **History** to review what was recovered, resume pending work, or **Undo** supported copies.

**Q: What if an external drive disconnects during a run?**

A: Chronoframe does not treat a disconnected or permission-denied drive as proof that files disappeared. Reconnect and unlock the drive, reopen Chronoframe, and refresh **History**. An interrupted entry may show **Needs Drive**, **Trash Location Unverified**, or **Manual Recovery Needed** until the filesystem state can be proven safely.

**Q: Why does Chronoframe say another operation is using the destination?**

A: Only one organize, deduplicate, reorganize, undo, CLI, or system-integrated mutation can use a destination at a time, so two valid plans can't race each other. See [Troubleshooting](./TROUBLESHOOTING.md#another-chronoframe-operation-is-already-using-this-destination).

**Q: Can I undo an organize operation?**

A: Yes. Open **Organize** → **History** and click **Undo** next to the copy you want to undo in the **Undo Center**. You can also open the ⋯ menu on a receipt in **Reports and Logs** and choose **Undo…**. Right after a copy finishes, the **Summary** card on the completion screen has an **Undo This Copy…** button that does the same thing; it appears once History has found the receipt. Chronoframe will delete only the files it copied (not anything that was already in the destination). Undo verifies content hashes, so it won't delete files if they've been modified since the copy.

**Q: How do I know what Chronoframe will copy?**

A: **Preview Plan** shows the exact plan before anything is copied. You can review the plan and edit uncertain dates in the **Review** tab on the **Preview & Copy** screen. **Start Copying** uses the same plan you approved. The first line of the **What will happen** card also says whether every photo and video Chronoframe found is listed below. If the numbers do not add up, it says how many do not add up and asks you to rebuild the preview before copying. While the preview is being built, the screen says your originals are never changed and nothing is copied yet. When it is ready, the newest month is selected so a sample from that month is on screen, and **How your library will be arranged** shows the newest folders the copy will make and how many new files each gets.

---

## Performance & System Requirements

**Q: What are the system requirements?**

A: macOS 14.0 or later. Chronoframe works on Intel and Apple Silicon Macs.

**Q: How much disk space do I need?**

A: Enough for your destination folder to hold copies of your original files. Chronoframe doesn't compress; it copies files as-is. You'll need roughly the same amount of free space as the size of the folders you are organizing. The first-time setup shows this for you: once you have chosen the folder to organize it shows how much it holds (an estimate, counted in files), and once you choose the destination it shows how much free space that drive has. If your folder may not fit, it warns you but never stops you. The screen says the copy pauses safely if space runs out.

**Q: Why is the first scan taking so long?**

A: Scanning reads metadata, computes content hashes, and resolves dates. Large libraries (50K+ photos) can take 5–10 minutes. Once done, Preview rebuilds are faster because destination metadata is cached in `.organize_cache.db`.

**Q: Can I speed things up?**

A: Yes—
- Open **Settings → Performance** and raise **Files at Once**, or turn on **Parallel Copies** (the **Standard** preset turns them on and sets 8 workers).
- Pre-filter your folders into smaller batches
- Keep your library on a local SSD rather than a network drive
- If Chronoframe feels sluggish instead, lower **Files at Once** and close other apps

---

## Dates & Organization

**Q: How does Chronoframe figure out photo dates?**

A: It checks in this order:
1. Photo metadata (EXIF capture time)
2. Filename patterns (e.g., `2024-01-15_photo.jpg`)
3. File creation date (from the filesystem)
4. File modification date (fallback)
5. **Your override** (if you edit it in Review)

Each source gets a confidence level (high, medium, low, unknown). Photos with unknown dates go to `Unknown_Date/` unless you provide an override.

**Q: Why did a photo taken near midnight land in a different date folder than I expected?**

A: When a photo's EXIF metadata includes a timezone offset, Chronoframe files it by the photographer's **local calendar day** at capture time, not the UTC day. A shot at 11 PM in a UTC-5 timezone stays on that local date even though its UTC instant has already rolled into the next day. Photos without an offset-tagged timestamp keep using the source's own day boundary as before. This only affects which date folder a file lands in — sorting and duplicate detection still use the exact capture instant.

**Q: Can I edit dates before organizing?**

A: Yes. In the **Review** tab on the **Preview & Copy** screen, change an item's date with its date picker and click **Save**. Chronoframe saves your correction; click **Rebuild Preview** to see the plan with your changes.

<!-- takeout:begin -->
**Q: Can Chronoframe use the capture dates from a Google Takeout?**

A: Yes, as a suggestion. A Google Takeout export puts a small `.json` file beside each photo. Chronoframe reads only two things from it: the date the photo was taken and the file name recorded in it. When that date falls more than one calendar day from the date Chronoframe found, the photo appears under **Conflicting Dates** in **Preview & Copy**, and its row offers a **Use Google Takeout Date** button. Nothing changes until you press that button for that photo, and you can undo your choice.

When Chronoframe finds no date inside the photo or in its name, it shows the file's own date, with low confidence. In a Takeout that file date is usually the day the export was made or unzipped, so the photo is planned into that day. It also appears under **Conflicting Dates** when the Takeout date differs by more than a day. Press **Use Google Takeout Date** on the photo to use the date Google recorded. There is no button that does this for every photo at once.

Chronoframe also copies the matched `.json` beside its photo, named after the photo's new name plus `.json` (or `.supplemental-metadata.json`). It is verified and listed in the receipt like the photo, and undo takes the `.json` away with its photo as long as the `.json` is unchanged.

Extract every Takeout zip into one folder, so each photo and its `.json` sit in the same folder. A `.json` in a different folder is not used. Photos with numbered duplicate names such as `Photo(1).jpg`, and edited copies (`-edited`), get no Takeout date in this version. The date folder uses the UTC day of the recorded time, so the offered day can differ from the day your clock showed. This works for folders you choose (Organize, the command line and Watched Folders) with no setting, and never for Apple Photos imports. See [Technical Documentation](./TECHNICAL.md#takeout-dates) for the matching rules.

**Q: Does Chronoframe check my Google account or Google Photos?**

A: Chronoframe only reads the folder you give it. It does not sign in to Google and does not compare the folder with what is in Google Photos.
<!-- takeout:end -->

**Q: What does "Low Confidence Date" mean?**

A: It means Chronoframe isn't sure about the date—maybe the filename looks like a date but doesn't match metadata, or it's relying on filesystem dates. You can accept it or override it in Review.

**Q: Which folder layout does Chronoframe use, and can I change it?**

A: A new install uses **Year / Month** (`2019/07`). If Chronoframe finds folders saved from earlier use, the default stays **Year / Month / Day** (`2019/07/14`). A layout you chose yourself is never changed. You can change it in **Settings → Layout**, with the **Folder layout** menu on **Choose Folders**, or, once a preview is ready, by clicking **Year / Month**, **Year / Month / Day** or **Year** under **How your library will be arranged**. That rebuilds the preview, and nothing is copied. If the preview came from a watched folder or the Apple Photos app, or you use **Year / Month / Event** or **One folder**, it shows your layout on one line instead, and you change it in **Settings**. To change the layout of a library you have already copied, use Reorganize, which needs the unlock.

**Q: My camera's clock was wrong. Can I fix the dates for a whole trip?**

A: Yes. Build a preview, open the **Review** tab and click **Fix Camera Clock…**. Choose **Shift Time** to move every selected photo by the same amount (for example 3 hours earlier), or **Set Date** to give them one day. Pick the photos by folder, by camera, or by a range of days. The list shows each photo's date and folder now and what they will be afterward, so you can check them before you click **Apply to N Items**. Photos that belong together (a RAW and its JPEG, a Live Photo and its video) and exact copies of a selected photo change together. Click **Rebuild Preview** afterward to see the final file names. Your original files and their dates are never changed: Chronoframe saves the corrected dates in its own records for the destination folder. **Undo Last Batch** puts the dates back as they were. It leaves alone any photo whose date you changed yourself afterward, and it keeps the last 20 corrections.

**Q: Why do my RAW and JPEG files have the same number after Organize?**

A: Files are numbered per day. When a RAW file and its JPEG or HEIC partner (same source folder, same file name apart from the extension) are both new copies filed on the same day, Chronoframe gives them one number, for example `2024-06-15_011.DNG` and `2024-06-15_011.JPG`. That keeps the pair together in your organized library, and Deduplicate can still see them as a RAW+JPEG pair later. Partners that land on different days, copies that go to `Duplicate/`, and two files with the same extension are numbered on their own. This applies to new copies only: files already in your library, and copies made before this change, are not renamed.

**Q: Can I use custom event names?**

A: If your folder layout is `YYYY/Mon/Event`, Chronoframe suggests event names based on proximity and source folder names. You can accept suggestions in Review, or manually edit them.

---

## Features & Capabilities

**Q: What formats does Chronoframe support?**

A: Files with these extensions:
- **Photos:** `.jpg`, `.jpeg`, `.heic`, `.png`, `.gif`, `.bmp`, `.tiff`, `.tif`
- **RAW:** `.dng`, `.nef`, `.cr2`, `.cr3`, `.arw`, `.raf`, `.orf`, `.rw2`
- **Videos:** `.mov`, `.mp4`, `.m4v`, `.avi`, `.mkv`, `.wmv`, `.3gp`

Edit sidecars (`.xmp`, `.aae`) and matched Google Takeout `.json` files are copied beside their photo. Other files are left where they are and listed under **Left Out** in the Copy Summary.

**Q: Can I organize several folders at once?**

A: Yes. **Add Folders…** in **Organize → Choose Folders** accepts several folders. See [Organizing several folders at once](./QUICK_START.md#organizing-several-folders-at-once) for the overlap rules.

**Q: What happens after a copy finishes?**

A: The **Preview & Copy** screen shows **Copy complete**. The first line of the **Summary** card says whether every photo and video Chronoframe found is accounted for (copied, already in your library, or could not be read). If the numbers do not add up, it says so and points you to **History**. If some planned files were not copied, it says how many and points you to **Problems**. The card also has **Undo This Copy…** and **Add Another Folder** buttons, and the report and undo receipt are in **History**. See [What happens after a copy](./QUICK_START.md#what-happens-after-a-copy).

**Q: What does See Every File… show?**

A: A list of every photo, video, and sidecar file Chronoframe found in that copy, one line each, with what became of it: **Copied**, **Already There**, **Not copied**, **Could not read file**, **Sidecar not copied**, **Waiting for the next copy**, or **Not confirmed**. **Left Out** lists what Chronoframe never planned to copy, such as hidden files, files that are not photos or videos, links, files not downloaded from iCloud, and folders it could not read. **Copied** means the receipt lists the file. **Not confirmed** means nothing shows what happened to the file, for example because the copy was stopped; Chronoframe does not guess that it was copied, so choose **Rebuild Preview** to see what is left. The button is on the **Summary** card after a copy that wrote files, and the same list opens from the **Copy Summary** entry in **History**. It does not appear after a copy that had nothing to copy. Your originals are never changed. See [The Copy Summary, Find a Photo and Undo](./SAFETY_AND_RECOVERY.md#the-copy-summary-find-a-photo-and-undo).

**Q: Where did IMG_1234 go?**

A: Open **History**, choose **Find a Photo**, and type the original file name, for example `IMG_1234`. Each row shows the original name, where the file is now, which copy put it there and when, and whether it is still there. A sidecar file (`.xmp`, `.aae`) is found by its own name, and its row says it is a sidecar. A file Chronoframe copied once and met again in a later copy appears twice: **Copied on…** and **Already in your library on…**. **Open Receipt** opens that copy's receipt when it is in the History list. For an Apple Photos import, the row says **From Apple Photos** and matches the name of the file Chronoframe prepared from it. **Present** means the file is there now. **Missing** means Chronoframe could reach the folder and the file is not in it. **Unavailable** means Chronoframe can't reach the folder or drive right now, for example because it is not connected. It does not mean the file is gone. Reconnect the drive and look again. Find a Photo knows only the files from copies Chronoframe made, and only in destinations you have opened in History on this Mac. It keeps its list on this Mac only.

**Q: What can I copy for free in the Mac App Store build?**

A: Previews are always free. When a plan has more files than your free allowance has left, the **Preview & Copy** screen says so before you click anything, and **Start Copying** is replaced by **Copy {Month Year} Free…**, **Choose Another Month**, and **Unlock to Copy Everything**. See [If your plan is larger than the free limit](./QUICK_START.md#if-your-plan-is-larger-than-the-free-limit).

**Q: Can Chronoframe find duplicate photos?**

A: Yes. Use the **Deduplicate** workspace:
- Finds **exact photo and video copies** using content hashing (BLAKE2b)
- Finds **similar photos** using on-device Vision analysis
- Optionally finds **visually similar video transcodes and re-exports** using sampled frames
- Detects **burst groups** using capture-time proximity
- Recognizes **RAW+JPEG pairs** and **Live Photo pairs**

Visual video matching is off by default. Enable it in **Settings → Deduplicate** with the Balanced or Similar Shots preset. These groups are always review-only and never accepted automatically.

The lanes bar at the top of review starts with identical copies. **Accept Identical Copies** accepts, in one step, only groups whose files are the same file byte for byte. Nearly identical groups, still labelled Safe, go through **Quick Review**, where **Accept the Rest (N)** appears after the first group. Look-alikes and less certain groups are looked at one by one. Accepting only marks files; nothing moves to the Trash until you confirm **Move to Trash**.

**Q: Does Deduplicate guarantee that a photo is kept from every group?**

A: Yes. Chronoframe always suggests keeping one photo in every group. If a group you have accepted has every photo marked Delete, the screen shows a notice and skips that group until you mark one Keep. Its photos stay even when their RAW+JPEG or Live Photo partners are being removed in another group. Check the file count in the confirmation before you move anything to the Trash.

**Q: What can I remove free in Deduplicate in the Mac App Store build?**

A: When your reviewed groups hold more files than the free allowance has left, the footer says so. If at least one whole group fits, **Move N Files to Trash Free** moves whole groups, up to the limit, after the usual confirmation, and **Unlock to Remove All N** opens the unlock sheet. Your choices for the groups still waiting are saved and come back after the next scan, only for files that haven't changed. Restored choices are only a starting point. Nothing moves to the Trash until you confirm.

**Q: Will Deduplicate remove the edited versions Photos import saved?**

A: No. An edited version is saved as `<name>-edited.<ext>` beside the original, and Deduplicate never selects it on its own. It stays when its original is deleted, and the commit footer says how many edited versions were kept. It moves to the Trash only if you mark that exact file Delete. A file you named that way yourself, beside one with the same name, is protected too.

**Q: Can I stop Deduplicate from touching certain folders?**

A: Yes. On the Deduplicate start screen, use **Protected Folders** and **Add Folder…** to choose folders inside the one you are cleaning up. A file inside a protected folder is never moved to the Trash by Deduplicate, whatever you mark in review: its row shows a lock and reads Keep. When the copies are exact identical copies in a group Chronoframe rates high confidence, and one of them is protected, Chronoframe suggests keeping the protected one. A RAW+JPEG or Live Photo partner and any `.xmp` or `.aae` sidecar of a protected file stay with it. Folder names match without regard to upper and lower case, so Chronoframe may protect slightly more than you expect, never less. **Protect This Folder** on a photo's context menu adds the folder it sits in.

If Chronoframe can't read your list, or a protected folder is missing or can't be checked (a renamed folder or an unplugged drive, for example), it pauses all removal until you fix or remove the entry, and nothing is changed. Protected folders apply to Deduplicate only: Organize, Reorganize, undo and Library Guardian ignore them, so Reorganize can still move files in a protected folder. The list is stored on this Mac, outside your photo folders, and is not part of the free allowance in the Mac App Store build. On most drives it stays with the folder you clean up if you rename it or plug its drive in under another name. It starts empty, and the Protected Folders card shows it empty, in two cases: when that folder is deleted and made again, or copied or moved to another drive; and, on a network share that doesn't report a volume ID (some don't), whenever the folder's path changes, because you renamed or moved it or a folder above it, or because the share was mounted under another name. Check the card before you remove anything, and add the folders again in those cases. See [Protected folders](./SAFETY_AND_RECOVERY.md#protected-folders).

**Q: Can I deduplicate a folder on my NAS?**

A: No, not for now. Deduplicate moves files to the macOS Trash, and Chronoframe has not verified that files moved to the Trash from a network share can be put back, so it refuses any folder that isn't on this Mac or an attached drive. Nothing is changed. NAS Library, which only reads your library, isn't available in release builds yet. See [Troubleshooting](./TROUBLESHOOTING.md#choose-a-folder-on-this-mac-or-an-attached-drive).

**Q: Can I organize into a folder on my NAS?**

A: Not over SMB, which is how a Mac normally connects to a NAS. Chronoframe copies into a network folder only when it can use a rename that refuses to replace an existing file, and macOS does not offer that on SMB connections. This comes from macOS, not from your NAS brand or its settings, so there is no NAS option to change. Chronoframe checks before it plans anything and stops; nothing is copied, and your originals are untouched. Copying from a share to a folder on this Mac is not affected, so you can organize the photos on a NAS onto this Mac or an attached drive. See [Troubleshooting](./TROUBLESHOOTING.md#nas-and-network-folder-issues).

**Q: What if a file changes after a deduplicate scan?**

A: Chronoframe's commit summary and executor use the same immutable plan with the expected content identity for every target. Before Trash, the app quarantines and verifies each mutation unit without following symlinks. If a file, pair partner, or owned sidecar no longer matches, Chronoframe leaves or restores the unit and reports it as stale instead of deleting it.

**Q: What happens if Deduplicate is interrupted while moving files to Trash?**

A: Deduplicate writes a pending receipt and append-only recovery journal before and during the commit. On relaunch, Chronoframe checks the original path, quarantine path, and recorded Trash candidates by content. It restores or finalizes only when the evidence is unambiguous; otherwise History preserves the record and asks for a drive or manual action.

**Q: I quit halfway through reviewing duplicates. Is my work gone?**

A: No. Chronoframe saves your Keep and Delete choices and the groups you marked as reviewed on this Mac, outside your photo folder. Scan the same folder again and your review comes back: any scan of that folder restores it, so **Scan and Restore Review** on the "Pick up where you left off" card and the normal **Start Scan** do the same thing. A choice returns only for files that haven't changed. A changed file loses its choice, its group needs another look, and the "Your earlier review was restored." banner tells you how many. Groups you had reviewed stay reviewed, and nothing moves to the Trash until you prepare the commit and confirm. To start fresh, choose **Discard Saved Review** before you scan. Your photos aren't touched either way.

**Q: Can I organize into a folder that already has photos?**

A: Yes. Chronoframe detects existing files and won't overwrite them. If a destination collision happens, it gives the new file a distinct name (for example, `2024-06-15_001_collision_1.jpg`).

**Q: Does Chronoframe work with cloud drives (iCloud, Google Photos, OneDrive)?**

A: It works with cloud folders that appear in Finder, but only with files already downloaded to your Mac. A file that iCloud has not downloaded is skipped and listed under **Left Out** in the Copy Summary, so download the folder in Finder first. Chronoframe does not sign in to Google Photos, OneDrive or any other service. A local or external drive is faster and more predictable.

**Q: What is Verify?**

A: **Verify** checks an archive folder for photos and videos that changed or went missing since Chronoframe last recorded them. Choose the folder and choose **Check Now**. The first check offers **Start Tracking This Folder as It Is Today**, which records each photo and video; later checks compare against that record. You can also turn on **Check automatically while Chronoframe is open** (every week or every month, off by default). Photos you add later are counted as not tracked yet, and Verify can't report a change to them until you run a check and choose **Start Tracking This Folder as It Is Today** again, so do that after adding photos. Findings are listed by file, with the date the change was found, and you can save the list with **Export List…** to a place outside the checked folder. Verify is free: it doesn't use the Mac App Store free allowance. It reads the folder and never changes, moves, replaces or deletes anything in it, so it can tell you which file to restore from your backup but can't restore it for you. A file that changed on purpose, such as one you edited, stays listed until you select it and choose **Mark as Expected…**. Verify checks photos and videos only; edit sidecars such as `.xmp` aren't checked. Its records are kept on this Mac, outside the folder. See [Safety and Recovery](./SAFETY_AND_RECOVERY.md#verify) and [Troubleshooting](./TROUBLESHOOTING.md#verify-issues).

**Q: What does "Start Tracking This Folder as It Is Today" mean in Verify?**

A: It records what each photo and video that isn't tracked yet looks like right now, so later checks can tell you which of them changed or went missing. Other files in the folder, including edit sidecars such as `.xmp`, aren't checked. Photos and videos that match a completed Chronoframe copy receipt are recorded from that receipt. One that no longer matches its receipt is recorded from the receipt as well and listed as changed, because it changed after Chronoframe copied it. The rest are recorded as they are today. It does not prove that any file was undamaged before you started tracking, because there is nothing earlier to compare against. It also does not change your files: Verify only reads the folder and keeps its records in Application Support. If some folders couldn't be read, tracking doesn't start. See [Safety and Recovery](./SAFETY_AND_RECOVERY.md#verify).

**Q: Can I import from my Apple Photos library?**

A: Yes. Open the **Photos** tab, grant read access, pick photos and videos, and choose **Review & Import**. Chronoframe copies the originals into your organized library through the same preview → confirm → verified-copy flow as everything else. It only ever *reads* your Photos library — it never changes, moves, favorites, or deletes anything there. Live Photos keep their photo and movie together, and iCloud-only originals are downloaded on demand. Imports land in your active organize destination, so set that up first.

**Q: Will importing from Photos change or remove anything in my Photos library?**

A: No. The Photos import is strictly one-directional and read-only. Chronoframe never writes back to your Photos library — it only exports copies out of it.

**Q: Does importing from Photos keep my edits?**

A: Only if you ask for them. By default, Chronoframe imports the original photo or video, so edits made in Photos, such as crops and filters, are not included. Turn on **Include edited versions** on the Photos screen to also save the edited version of each edited still photo as a separate `<name>-edited` file beside the original. Edited videos and Live Photos are not included. Your Photos library is never changed either way.

**Q: The import stopped, or the drive is almost full. Do I have to start over?**

A: No. Chronoframe keeps every item that finished preparing, and **Resume Import** carries on with the rest. See [Troubleshooting](./TROUBLESHOOTING.md#photos-import-issues).

---

## Common Issues

**Q: Chronoframe is asking for permission to access a folder. Why?**

A: Chronoframe runs in the macOS App Sandbox, so it can open only the folders you choose in the folder picker, plus your Photos library if you allow it. It remembers that access. If you rename or move a folder on the same drive, Chronoframe follows it and tells you once where it is now. A folder you copied to another drive is a different folder, so choose it again. macOS can also ask you to choose a folder again after its drive was reconnected.

**Q: The app says "Permission Denied" for some files.**

A: Chronoframe can't read every file in your folders, for example when a file is locked or another app is using it. See [Troubleshooting](./TROUBLESHOOTING.md#permission-denied-for-some-files).

**Q: Deduplicate didn't find duplicates I know exist.**

A: Exact matching uses content hashing, so two files match only if their bytes are identical. Files that were recompressed or re-exported need the **Balanced** or **Similar shots** **Detection** preset. See [Troubleshooting](./TROUBLESHOOTING.md#deduplicate-didnt-find-duplicates).

**Q: Can I organize into one of the folders I am organizing?**

A: Not recommended. It's confusing and risky. Always use a different destination folder. Chronoframe refuses a destination that is the same as a folder you are organizing or sits inside or around one; see [Organizing several folders at once](./QUICK_START.md#organizing-several-folders-at-once).

---

## Advanced

**Q: Can I use Chronoframe from the command line?**

A: Yes. Use the SwiftPM CLI executable:

```bash
# Preview only
swift run --package-path ui ChronoframeCLI --source ~/Photos/Unsorted --dest ~/Photos/Organized --dry-run

# Copy files
swift run --package-path ui ChronoframeCLI --source ~/Photos/Unsorted --dest ~/Photos/Organized

# Undo a run
swift run --package-path ui ChronoframeCLI --revert ~/Photos/Organized/.organize_logs/audit_receipt_*.json
```

See the [Technical Documentation](./TECHNICAL.md#command-line) for all flags.

**Q: Is Chronoframe available in other languages?**

A: The app is in English, and in German from version 2.1. It follows your Mac's language setting. Some Shortcuts results and technical error messages are still in English.

**Q: Can I automate repeated runs?**

A: Yes. Save a **Profile** in **Settings → Profiles** with a folder and a destination, then switch between saved pairs with one click. A profile holds one folder. The Swift CLI can load the same profiles with `--profile NAME`.

**Q: Where does Chronoframe store its data?**

A: Inside your destination folder: `.organize_cache.db` (metadata cache, review edits, dedupe cache), `.organize_logs/` (receipts, recovery journals, reports) and `.organize_log.txt`. Keep them while an operation is active or History shows interrupted work; removing them can discard resume, recovery, history, or undo evidence. A few records live on this Mac instead, outside your folders: saved Deduplicate reviews, the protected folders list, Verify's records, watched-folder checkpoints, a Photos import in progress, and the Find a Photo list. See [Technical Documentation](./TECHNICAL.md#generated-files).

---

**Still have questions?** Check the [README](../README.md), [Safety and Recovery](./SAFETY_AND_RECOVERY.md), [Troubleshooting](./TROUBLESHOOTING.md), or [Technical Documentation](./TECHNICAL.md).
