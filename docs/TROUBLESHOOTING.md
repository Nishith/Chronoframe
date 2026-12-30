# Troubleshooting Guide

## Installation & Launch

### App crashes on launch

**Problem:** The app opens briefly then closes.

**Solution:**
1. Make sure you're on **macOS 14 or later** (`About This Mac` → System Report)
2. Try removing and reinstalling the app
3. Check the system logs for crash details (`Console.app` → `Chronoframe`)

If the issue persists, [report it on GitHub](https://github.com/Nishith/Chronoframe/issues).

---

## Preview Issues

### History asks to reconnect an archive folder

Chronoframe could not access the selected archive. This does not mean its media or receipts were deleted.

1. Connect and unlock the drive if the archive is on an external disk.
2. In **Organize → History**, click **Choose Folder…** under **Reconnect your archive folder**.
3. Select the same archive folder shown in the message. Chronoframe saves refreshed access and reloads History automatically.

Choosing a different folder leaves the current archive unchanged and explains which folder to select. Previously loaded entries remain visible but unavailable until access returns. You do not need to copy again, reset settings or grant Full Disk Access. Keep `.organize_logs/` and its receipts intact.

### Preview is taking too long

**Problem:** The preview has been running for 10+ minutes.

**Solution:**
- Large libraries (50K+ files) naturally take longer; 5–15 minutes is normal. See the [FAQ](./FAQ.md#performance--system-requirements) for ways to speed it up.
- Check the **Activity** tab under **Details** on the **Preview & Copy** screen to see progress.
- If there is no progress for several minutes, force-quit and try again.

### Preview failed with a read error

**Problem:** Preview shows errors for some files.

**Solution:**
- Those files are likely corrupted or locked by another app
- In **Review**, choose the **Needs Attention** filter to see which files could not be read. The **Problems** tab lists warnings and errors
- You have three options:
  1. Leave it skipped and inspect it with another media app
  2. Make a separate backup, then move it out of the folders you are organizing yourself if you do not want it included
  3. Check if the file is locked (right-click → Get Info → Locked) and unlock it

### Preview shows "Unknown Date" for many files

**Problem:** Many photos are going to the `Unknown_Date/` folder.

**Solution:**
- Click the **Unknown Date** filter in Review to see them
- For each item, you can:
  1. **Edit the date** directly in Review and click **Save**
  2. **Check the filename** for date patterns
  3. Leave it as it is if you're okay with putting it in `Unknown_Date/`
- Click **Rebuild Preview** after edits (button is at top of Review tab)

<!-- takeout:begin -->
### A photo from Google Takeout has no suggested date

**Problem:** You organized a Google Takeout folder, but a photo does not offer **Use Google Takeout Date**.

**Reasons:**
- The photo's `.json` is in a different folder. Extract every Takeout zip into one folder, so each photo and its `.json` sit together. A `.json` in another folder is not used.
- The photo has a numbered duplicate name such as `Photo(1).jpg`. Numbered duplicates get no Takeout date in this version.
- The photo is an edited copy (`-edited`). Edited copies get no Takeout date in this version.
- The `.json` has a shortened name, and the file name recorded inside it does not match the photo. Chronoframe leaves it out rather than guess, and lists it as left out in the Copy Summary.
- The `.json` is damaged, larger than 1 MiB, or not a Google Takeout file. It is left out. A `.json` that is readable but has no usable date still copies beside its photo.
- A photo has two `.json` files (`name.ext.json` and `name.ext.supplemental-metadata.json`) that disagree on the date. Chronoframe offers no date, and both files still copy.
- The `.json` has the photo's exact name, but the file name recorded inside it names a different file. Chronoframe leaves it out rather than guess.
- The date in the `.json` is within one calendar day of the date Chronoframe found, so there is nothing to review. A date of 0, before 1900, or more than a day after the scan is ignored, and that `.json` still copies.
<!-- takeout:end -->

### Fix Camera Clock… could not save or says it can't open the folder

**Problem:** After you click **Fix Camera Clock…** and apply a correction, Chronoframe says it couldn't save the correction, or that it can't open the folder the photos came from.

**Solution:**
- Nothing was changed. A correction is saved all at once or not at all, and your original photos and their dates are never touched.
- If it can't open the folder, choose that source folder again in **Choose Folders**, then try again. Chronoframe needs to read it to tell which files belong together (a RAW and its JPEG, a Live Photo and its video).
- If it couldn't save, check that the destination folder is connected and writable, then try again.
- After a correction, the preview is out of date on purpose, so a copy can't start until you click **Rebuild Preview**. That is also where you see the final file names.
- **Undo Last Batch** leaves alone any photo whose date you changed yourself afterward, and the message says how many. It keeps the last 20 corrections, so an older one can't be undone from there.

---

## Copy Issues

### Copying failed partway through

**Problem:** Copying stopped with errors.

**Solution:**
- Check the **Activity** tab under **Details** on the **Preview & Copy** screen to see what went wrong, and the **Problems** tab for warnings and errors
- **Permission errors?** Check that you have write access to destination folder
- **Disk full?** Free up space and try again
- **File locked?** Close other apps using destination files and retry
- **Network drive slow?** Copy to a local drive instead

You can safely retry the copy—Chronoframe will skip files already in destination and copy the rest.

If the app or Mac stopped unexpectedly, reconnect the destination drive before reopening Chronoframe. The app reconciles recorded copy state on launch. Check **History** for the recovered or pending copy before removing `.organize_cache.db` or anything in `.organize_logs/`.

### "Chronoframe can't reach the source folder any more"

**Message:** "Chronoframe can't reach the source folder any more, so it stopped copying: *folder*. Reconnect the NAS or drive, then preview again to copy the rest. Copies made so far are kept, and your originals were left untouched."

**Problem:** The folder you're copying from went away during the copy. A NAS share disconnected, or an external drive was unplugged or went to sleep. Chronoframe stops at the next file instead of skipping the rest.

**Solution:**
- Reconnect the share in Finder (**Go** → **Connect to Server**), or plug the drive back in
- Preview again, then copy. Files that were already copied show as already there and aren't copied twice
- If a file is unreadable but the folder is still there, Chronoframe skips just that file, lists it under **Problems** and keeps going. Files the preview couldn't read are left out from the start and never stop the copy. If five files in a row become unreadable after the preview, the copy stops, because that usually means the drive is failing. This message only appears when the folder itself can't be reached

### "Another Chronoframe operation is already using this destination"

**Problem:** A preview, copy, deduplicate commit, undo, reorganize, CLI command, or system action refuses to start.

**Solution:**
- Let the active Chronoframe operation finish, then try again
- Check other Chronoframe windows and Terminal sessions using `ChronoframeCLI`
- If another Mac is writing to the same network destination, stop that run first
- Do not delete `.chronoframe-operation.lock` to force progress; the live operating-system lock, not the file's text, controls ownership
- If no operation is running after a crash, reopen Chronoframe normally—the operating system releases abandoned locks automatically

### Destination folder has permission issues

**Problem:** "Permission denied" when trying to write to destination.

**Solution:**
1. Open Finder, right-click the destination folder
2. Click **Get Info** → **Sharing & Permissions**
3. Make sure your user account has **Read & Write** access
4. Close the info window and try again in Chronoframe

### Copy finished but some files are missing

**Problem:** Fewer files copied than expected.

**Solution:**
- Check **History** → **Reports and Logs** for the report to see what was skipped
- In the **Review** tab, these labels explain why a file was not copied:
  - **Already There** — file was found in your organized library before the copy
  - **Exact Copy** — an exact copy of another file, set aside in the `Duplicate` folder
  - **Needs Attention** — file couldn't be read (corrupted or locked)
- Review the detailed report to see which files were affected

### Undo failed or left files behind

**Problem:** Undo didn't remove the copy completely.

**Solution:**
- Undo is **hash-verified** — it only deletes files whose content still matches what was copied
- If a file has been modified or deleted since the copy, undo won't touch it
- Check **History** to see which files were undone
- You can manually delete the remaining files if needed

---

## Deduplicate Issues

### Deduplicate didn't find duplicates

**Problem:** You know there are duplicate photos, but Deduplicate found none.

**Solution:**
- Chronoframe uses **content hashing**, not filename matching
- Two files are duplicates only if their **bytes are identical**
- If duplicates have different:
  - Compression settings (JPEG quality)
  - Metadata (photographer name, date, etc.)
  - Format (one JPG, one PNG of the same image)
  - …they won't match
- **Try adjusting detection:**
  1. On the Deduplicate setup screen, switch the **Detection** preset from **Balanced** to **Similar shots** (more options live in **Settings → Deduplicate**)
  2. Start a new scan

### Similarity detection isn't working

**Problem:** "Similar Photos" mode found nothing or very few.

**Solution:**
- First scan creates a cache. **Second scans are much faster.**
- Adjust the similarity preset:
  1. Open **Settings → Deduplicate** (or use the Detection presets on the setup screen)
  2. Try **Balanced** or **Similar shots** for more matches (but more false positives)

### "Move to Trash" button is grayed out

**Problem:** You can't apply your deduplicate choices.

**Solution:**
- Make sure you've **selected keep/delete choices** for at least one group
- Click a group on the left and choose which items to keep and which to delete (or use **Accept Identical Copies** for groups of identical copies)
- The **Move to Trash** button activates once at least one file is marked for removal

### Deduplicate says removal is paused because of a protected folder

**Problem:** While you review groups, the **Move to Trash** buttons are off, and a line above them says removal is paused (naming the folder), or that Chronoframe couldn't read your list or reach the folder. **Protected Folders** on the Deduplicate start screen shows the cause.

**Solution:**
- Choose **Show Protected Folders** under that line. It takes you to the Deduplicate start screen, the only place the list can be changed, and keeps your choices: fix the folder there, then choose **Return to Scan**.
- This is on purpose, and nothing was changed. If Chronoframe can't be sure a protected folder is still where you left it, it pauses removal for every file, not only the files in that folder.
- A row marked **Can't find this folder** means the folder was renamed, moved or deleted, or its drive isn't connected. Reconnect the drive or put the folder back, or choose **Remove** next to it.
- A row marked **Can't check this folder** means Chronoframe couldn't look at it, for example because macOS denied access. Fix the access, or remove the entry.
- If it says **We can't reach this folder**, the folder you are cleaning up is out of reach, usually because its drive isn't connected. Connect the drive or choose the folder again. Your list isn't damaged, so Chronoframe doesn't offer to start a new one.
- If Chronoframe couldn't read the list at all, choose **Start a New List**. After you confirm, the old entries are dropped and those folders are no longer protected, so add them again.
- Removal stays blocked until the folder is reachable or removed. Chronoframe checks the list again when a drive is connected, when you switch back to the app and when you start a removal.

### My protected folders list is empty

**Problem:** You protected folders before, but **Protected Folders** shows nothing for this folder.

**Solution:**
- Chronoframe ties the list to the folder you are cleaning up, so renaming it or moving it elsewhere on the same drive keeps the list.
- A folder you deleted and created again, or copied or moved to another drive, is a new folder and starts with an empty list. Chronoframe can't tell it is the same one, so it does not pause removal. Add the protected folders again before you scan.
- On a drive macOS gives no volume ID (some network shares), the list is tied to the folder's path. Renaming or moving the folder, or reconnecting the share under another name, loses it. Add the folders again.
- The list is stored on this Mac, outside your photo folders. A different Mac or user account has its own.

### Deduplicate says a file changed after the scan

**Problem:** A planned file, pair, or sidecar was skipped as stale when you clicked **Move to Trash**.

**Solution:**
- Chronoframe intentionally stops that mutation because the live content no longer matches the reviewed plan
- Close any editor, sync client, or metadata tool changing the folder
- Start a new Deduplicate scan and review the updated group
- Do not rename quarantine-looking files manually; if a commit was interrupted, reopen Chronoframe and let recovery reconcile them

### History shows an interrupted recovery badge

**Problem:** An entry shows **Interrupted · Needs Drive**, **Trash Location Unverified**, or **Manual Recovery Needed**.

**Solution:**
- **Needs Drive:** reconnect and unlock the named external volume, then reopen Chronoframe or refresh History
- **Trash Location Unverified:** keep the receipt and journal in place; do not empty Trash until the state is resolved
- **Manual Recovery Needed:** preserve `.organize_cache.db`, `.organize_logs/`, and any reported path, then contact support with sanitized logs
- Never treat a permission prompt or disconnected drive as a missing file and clean up the evidence by hand

---

## Verify Issues

Verify only reads the folder it checks, so a check never changes a file, and nothing here asks you to delete anything. Other parts of Chronoframe can move or remove files you are tracking; see [Files are listed as missing after Reorganize, Deduplicate or Undo](#files-are-listed-as-missing-after-reorganize-deduplicate-or-undo).

### Verify says the folder hasn't been recorded yet

**Problem:** After a check, the Verify screen says Chronoframe hasn't recorded this folder yet.

**Solution:**
- Verify can compare a file only with an earlier record of it. Choose **Start Tracking This Folder as It Is Today** and confirm. The button appears once **Check Now** has finished and read the whole folder.
- Tracking records each photo and video that has no record yet. It can't tell whether a file was already damaged before today.
- Photos and videos that match a completed Chronoframe copy receipt are recorded from that receipt. One that no longer matches its receipt is recorded from the receipt too and listed as changed, because it changed after Chronoframe copied it.

### "Some folders couldn't be read, so this check is incomplete"

**Problem:** A check finished with this message, or **Start Tracking** isn't offered.

**Solution:**
- Nothing in the folder was changed. Because part of it couldn't be read, Verify reports no file as missing and doesn't start tracking.
- The files it could read were still checked. If one is listed as **Changed**, take it seriously: that result is real.
- Check that the drive is connected and unlocked, and that macOS lets Chronoframe read the folder (**System Settings → Privacy & Security → Files and Folders**, or choose the folder again with **Choose Folder…**). Then run it again.
- If Chronoframe can't open the folder at all, it says so and asks you to connect the drive. Verify keeps the folder you chose, so connect the drive and choose **Check Now** again.

### Some files are "not tracked yet"

**Problem:** The summary says some files aren't tracked yet.

**Solution:**
- Those files were added since you last started tracking, so Verify has no record of them. Until it does, it can't tell you if one of them changes or goes missing.
- Run **Check Now**, then choose **Start Tracking This Folder as It Is Today** again. It records only the files that have no record. Files already tracked, changed or missing keep the record they have.

### Files are listed as missing after Reorganize, Deduplicate or Undo

**Problem:** You used Chronoframe to reorganize the folder, remove duplicates or undo a copy, and the next check lists files as **Missing**.

**Solution:**
- Verify keeps its own record and isn't told about these changes. A file that Reorganize moved is listed as missing at its old place and not tracked yet at its new one. A file that Deduplicate moved to the Trash, or that Undo removed, is listed as missing.
- Don't restore these from your backup; you would get duplicates. Check in History that they are the files that run moved or removed.
- Select them and choose **Mark as Expected…**, so Verify stops expecting them.
- After Reorganize, also choose **Start Tracking This Folder as It Is Today**, so the files are tracked at their new places.

### A file is listed as changed, and I edited it on purpose

**Problem:** Verify lists a file as **Changed** after you edited or replaced it yourself.

**Solution:**
- Verify never accepts a change for you. A changed or missing file stays listed, with its old record, until you decide.
- Select the files you changed on purpose and choose **Mark as Expected…**, then confirm. Chronoframe records the current bytes of changed files and stops expecting files you removed.
- If a file changed that you did not change, restore it from your own backup. Verify has no restore, and nothing in the folder is repaired or replaced.
- A file that changes again after you reviewed it is listed as changed at the next check.

### Some files show "Couldn't check" or "Not downloaded from iCloud"

**Problem:** The **Couldn't check** filter lists files, and the summary says some couldn't be checked.

**Solution:**
- **Not downloaded from iCloud** means only a placeholder is on this Mac. Download the file in Finder, then check again. Verify doesn't download files.
- **Couldn't be read** means the file couldn't be opened, for example because macOS denied access or another app has it locked. Fix that and check again.
- **Changed while being checked** means the file was being written during the check. Check again later.
- A file Verify couldn't check is never reported as missing, and its record is unchanged.

### Export List… won't save where I chose

**Problem:** **Export List…** says to choose a location outside the archive folder.

**Solution:**
- Verify doesn't write into the folder it checks, so it refuses a save location inside it. Choose another folder, such as Documents or Desktop.

### A file that isn't a photo or video isn't listed

**Problem:** You expected Verify to notice a change to an `.xmp` sidecar or another file.

**Solution:**
- Verify checks photos and videos only. Other files in the folder, including edit sidecars such as `.xmp`, aren't checked, so a change to one is not reported.
- A file that was never tracked and then disappears isn't reported as missing, because there is no record of it to compare against.

### Checks don't run on their own

**Problem:** You turned on **Check automatically while Chronoframe is open**, but no check ran.

**Solution:**
- Scheduled checks run only while Chronoframe is open, every week or every month as you chose, and only for a folder you have started tracking. A check that came due while the app was closed runs after you open it. If a scheduled check couldn't finish (the drive wasn't connected, for example), Chronoframe tries again within a day. A notification appears only when something changed or went missing.
- The setting is off by default.

---

## Photos Import Issues

### Imported photos do not show my edits

**Problem:** A photo you cropped or filtered in Photos looks unedited after import.

**Solution:**
- This is expected. By default, Chronoframe imports the original photo or video, and edits made in Photos, such as crops and filters, are not included. Your Photos library is never changed, so the edited version is still there.
- To save the edits too, turn on **Include edited versions** on the Photos screen and import the photo again. The edited version is saved as a separate `<name>-edited` file. Edited videos and Live Photos are not included.

### The import stopped. Do I have to start over?

**Problem:** A Photos import stopped because you pressed **Stop**, the app quit, or it crashed while items were still being prepared, and you are not sure what was kept.

**Solution:**
- No. Chronoframe keeps every item that finished preparing, in a staging folder under its Application Support folder, and says, for example, "Import stopped. 12 of 480 items are ready and were kept. Resume whenever you like. Your Photos library was not changed."
- Choose **Resume Import** to prepare only the remaining items
- Resume needs Photos access; without it Chronoframe says "Chronoframe needs access to Photos to continue this import."
- Resume stays unavailable while the destination differs from the one the import started with. Choose that destination again, or choose **Discard**
- Resume removes any leftover of the item that was in flight when the app stopped, so a half-copied item is never imported
- If a prepared file is missing or has a different size, Chronoframe discards that interrupted import and you need to start a new one
- An item that could not be read or written is recorded as failed and skipped; it is not retried automatically. Select it again in a new import
- Only the newest interrupted import is kept; starting a new one replaces it

### Chronoframe says the drive is almost full

**Problem:** A Photos import paused with "Chronoframe paused the import because the drive holding its staging folder is almost full."

**Solution:**
- Chronoframe checks before preparing each item and pauses when the drive holding the staging folder has less than 2 GiB free. That drive is the one holding Chronoframe's Application Support folder, not necessarily your destination
- The message states how many items "are ready and were kept". Free up space on that drive, then choose **Resume Import**
- Your Photos library was not changed

---

## NAS And Network Folder Issues

The NAS Library workspace isn't available in release builds yet. The copy rules, copy-records check, and command-line refusal below apply to every network destination now.

### "Waiting for your NAS"

**Message:** "Waiting for your NAS. Reconnect the share, then choose Reconnect. Nothing was changed."

**Problem:** NAS Library couldn't reach the saved folder, or the share disappeared during an assessment.

**Solution:**
- Reconnect the share in Finder (**Go** → **Connect to Server**), then choose **Reconnect**
- If **Reconnect** still can't find it, choose **Choose Folder…** and pick the same folder; Chronoframe keeps your saved choices when it recognizes the same library
- Assess again to finish an interrupted scan; files that haven't changed aren't re-read

### "Choose a folder on a network share"

**Message:** "Choose a folder on a network share. For folders on this Mac, use Deduplicate."

**Problem:** NAS Library only accepts folders on a network share. A folder on this Mac, or on a volume macOS can't identify, is refused and nothing is saved.

**Solution:** Pick the top folder of your collection on the mounted share. Use **Deduplicate** for folders on this Mac.

### "...can't guarantee that a copy never replaces an existing file"

**Message:** "This network folder can't guarantee that a copy never replaces an existing file, so Chronoframe stopped before placing it: *path*. Your originals were untouched."

**Problem:** The share doesn't support the no-replace rename Chronoframe requires for network destinations. Chronoframe stops the run instead of using a weaker method.

**Solution:**
- Copy to a folder on a local drive instead, or to a share whose server supports it
- Files already copied and verified stay in place; nothing was overwritten
- Running again against the same share will stop the same way

### "This network folder can't guarantee that a copy never replaces an existing file, so Chronoframe won't organize into it"

**Message:** "This network folder can't guarantee that a copy never replaces an existing file, so Chronoframe won't organize into it. Choose a folder on this Mac or an attached drive. Nothing was copied, and your originals were untouched."

**Problem:** Before it plans a preview or a copy into a network folder, Chronoframe checks that the share supports a rename that refuses to replace an existing file. macOS does not offer that rename on SMB connections, so Chronoframe stops before scanning or copying instead of using a weaker method. This comes from macOS, not from your NAS brand or its settings; it was confirmed on a Synology share and applies to SMB shares in general.

**Solution:**
- Choose a destination folder on this Mac or an attached drive
- Copying from the share to a folder on this Mac is not affected
- Changing settings on the NAS will not help. Chronoframe checks again each time, so if a future macOS version adds support, the same folder will start working without an update

### "The network folder ... disconnected or changed"

**Message:** "The network folder at *mount point* disconnected or changed, so Chronoframe stopped before the next copy. Your originals were untouched."

**Problem:** The share was unmounted, or a different volume is now at the destination path, partway through a copy run.

**Solution:** Reconnect the share, then copy again. Chronoframe resumes from its recorded queue and skips files already copied.

### "...copy records on this network folder"

**Message:** "Chronoframe couldn't open its copy records on this network folder safely, so it didn't copy anything. Another app or Chronoframe window may be using them. Your originals were untouched."

**Problem:** Chronoframe keeps its copy records (`.organize_cache.db`) in the destination. On a network folder it must switch them to a rollback journal and confirm the switch, and that failed.

**Solution:**
- Close other Chronoframe windows, Terminal sessions, and any other app or Mac that may have the destination's `.organize_cache.db` open
- Try again
- Don't delete `.organize_cache.db` or its `-wal`, `-shm`, or `-journal` files to force it

### "Choose a folder on this Mac or an attached drive"

**Message:** "Choose a folder on this Mac or an attached drive. Deduplicate can't move files on a network share to the Trash safely yet, so nothing was changed." Builds where NAS Library is available add: "For a NAS, use NAS Library."

**Problem:** Deduplicate moves files to the macOS Trash, and Chronoframe has not verified that Trash on a network share can put files back. It refuses any folder that isn't on this Mac or an attached drive, including a folder on a volume macOS can't identify, before it scans or changes anything.

**Solution:**
- Pick a folder on this Mac or on an attached drive
- To look for duplicates on a NAS, use NAS Library where it is available; it only reads your library and changes nothing on the NAS

### Command-line tool says it can't write to a network folder

**Message:** "Chronoframe's command-line tool can't write to a network folder in this version: *path*. Use the Chronoframe app for NAS destinations. Nothing was changed."

**Problem:** `ChronoframeCLI` refuses network destinations before it scans, locks, or writes anything. This includes a named `--profile` whose destination is on a network share, even if `--dest` is local, and `--revert` for a receipt in a network destination. It exits with code 2.

**Solution:** Run the organize or undo from the Chronoframe app. Using a NAS as the **source** with a local destination still works in the command line.

---

## Performance

### App is slow or unresponsive

**Problem:** Chronoframe is sluggish, especially with large libraries.

**Solution:**
1. Lower **Files at Once** in **Settings → Performance**; more isn't always better
2. Close other apps to free up memory
3. Use a local SSD rather than a network drive
4. Organize smaller batches at a time

### Hashing is slow

**Problem:** The **Now** line on the **Preview & Copy** screen stays on "Reading your originals…".

**Solution:**
- BLAKE2b hashing can be slow on large files (videos, RAW photos)
- This is normal for libraries with 100K+ files
- You can't skip hashing (it's how Chronoframe finds duplicates safely)
- Performance improves on subsequent previews thanks to caching

---

## File Access

### "Permission denied" for some files

**Problem:** Chronoframe can't read certain files in your folders.

**Solution:**
- The file might be **locked** by another app or macOS
- Check if the file is **Locked** (right-click → Get Info → Locked checkbox)
- Unlock it and try again
- Or simply skip those files (Chronoframe skips read errors gracefully)

### Can't add a folder or choose the destination

**Problem:** The folder picker is disabled or doesn't open.

**Solution:**
1. Re-select the folder with Chronoframe's standard folder picker
2. Check **System Settings → Privacy & Security → Files and Folders** if macOS previously denied access
3. If the folder is on an external drive, make sure it's mounted and unlocked
4. Try closing and reopening the app

### "…is already covered because it is inside…"

**Message:** "“*name*” is already covered because it is inside “*parent*”."

**Problem:** You tried to add a folder that sits inside a folder already in the **Folders to organize** list on **Choose Folders**. Chronoframe doesn't add that folder, and it stops adding the rest of that selection.

**Solution:**
- Nothing is needed if you want the whole listed folder: it already covers the inner one
- To organize only the inner folder, remove the larger folder with the minus button on its row, then add the inner folder
- Adding a folder that contains folders you already listed replaces them with the larger folder, and adding the same folder twice does nothing

### "…and the destination overlap…"

**Message:** "“*name*” and the destination overlap. Choose a destination outside the folders you are organizing; nothing was changed."

**Problem:** A folder you are organizing and the destination are the same folder, or one sits inside the other. Chronoframe checks this when you add the folder (once a destination is chosen) and when you choose the destination, for every folder in the list. The engine checks again before a preview or a copy; if it finds an overlap then, it stops with "A folder you chose to organize is inside the destination folder, so Chronoframe would see its own copies as new files. Choose a folder outside the destination. No files were changed." or "The destination folder is inside a folder you chose to organize, so copies would land back inside the folder being organized. Choose a destination outside it. No files were changed."

**Solution:**
- Choose a destination folder that is not inside any folder you are organizing, and that does not contain one
- Or remove the overlapping folder from the **Folders to organize** list
- Your original folders were not changed

### "…was moved or renamed and is now at…"

**Message:** "“*name*” was moved or renamed and is now at *folder*. Chronoframe is using it there."

**Problem:** A folder you chose earlier was renamed or moved on the same drive. Chronoframe followed it and says so once. This covers the folders you are organizing, the destination, the Deduplicate folder, the folder Verify checks and watched folders.

**Solution:**
- Nothing is needed if that is the folder you want
- Otherwise choose another folder where you set it

### External drive isn't showing up

**Problem:** Your external drive doesn't appear in the folder picker.

**Solution:**
- Make sure the drive is **mounted** in Finder
- Try unplugging and replugging the drive
- Check that the drive's file system is supported (macOS works with most formats)
- If the drive is encrypted, unlock it first

---

## Data & Privacy

### Where is my data stored?

**Answer:** Your original folders stay where they are, and most of Chronoframe's support files live in your destination folder. A few records are kept on this Mac instead. See the [FAQ](./FAQ.md#advanced) for what each file is and when it is safe to remove.

### How can I delete Chronoframe?

**Answer:**
1. **Quit the app** (Cmd+Q)
2. Open Finder → Applications
3. Right-click **Chronoframe** → Move to Trash
4. Empty Trash

Chronoframe doesn't install anything system-wide. Removing the app leaves your photos, the support files in your destination folder, and its records on this Mac where they are. Keep the destination's support files if you may want to undo a copy later.

---

## Still Stuck?

If your issue isn't covered here:
1. Check the [FAQ](./FAQ.md) for general questions
2. Review the [Technical Documentation](./TECHNICAL.md) for command-line and architecture details
3. Read [Safety and Recovery](./SAFETY_AND_RECOVERY.md) before manually changing files from an interrupted copy
4. [Open a GitHub issue](https://github.com/Nishith/Chronoframe/issues) with details about what's happening

**When reporting a bug, include:**
- Your macOS version and hardware (Intel vs. Apple Silicon)
- The error message or steps to reproduce
- The **Activity** tab on the **Preview & Copy** screen, or relevant `.organize_logs/` files
