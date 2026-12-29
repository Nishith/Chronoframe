# Reviewer sample library

A 41-file folder that shows every Chronoframe 2.1 capability in about ten minutes, for anyone without a messy photo archive to hand. Every picture is drawn by a small tool from a number (coloured shapes and a "Sample · …" caption). There are no photographs and no downloads, and nothing comes from the app bundle. The free version covers all of it: the library is well under the 500-file and 100-duplicate free allowances.

If you downloaded the library as a zip, unzip it anywhere and go straight to [the walkthrough](#walk-through-it-in-the-app). Nothing needs Terminal.

## Make the library

This is only for building the library yourself. You need the Xcode Command Line Tools and a checkout of this repository. From the repository root:

```bash
swift run --package-path ui ChronoframeSampleLibraryTool generate ~/Desktop/Sample\ Library
```

The folder must be new or empty: the tool never overwrites anything. It prints what it wrote, grouped by what each file shows. Each seed picks the same shapes and colours every time, and the files repeat byte for byte on one Mac and toolchain. Another macOS version can encode the same pictures to different bytes, so build the zip for the press page once and publish that one.

| Folder | What is in it | What it shows |
|---|---|---|
| `iPhone/` | 12 photos from a Lisbon trip, 14–16 June 2024, with the right clock (+01:00) | Ordinary dated photos; a burst (`IMG_0110`–`0112`, a second apart); look-alikes (`IMG_0115`, `IMG_0116`, twenty seconds apart); `IMG_0107.AAE`, an edit sidecar |
| `Canon/` | 8 photos from the same trip, camera "Canon EOS R6" | A camera clock that was **1 day 3 hours behind** for the whole trip |
| `Leica/` | `L1000042.DNG` + `L1000042.JPG`, and `L1000042.DNG.xmp` | A RAW+JPEG pair and an `.xmp` edit sidecar (darktable naming) |
| `Old laptop backup/` | Byte-for-byte copies of `IMG_0101`, `IMG_0104` and the Leica JPEG | Exact duplicates, one of them half of a RAW+JPEG pair |
| `Trip friends/` | 4 photos from the same trip on Nikon, Sony, Fujifilm and Samsung cameras, with the make and model as each writes them | A camera list with several brands |
| `From friends/` | `IMG_20190814_103000.JPG`, whose name says 14 Aug 2019 and whose EXIF says 2 Mar 2021 | Conflicting dates |
| `Takeout/Google Photos/Photos from 2019/` | `harbour.jpg` + `harbour.jpg.json` (dates agree); `market.jpg` (no date inside; file dates are the export day, 2 Nov 2024) + `market.jpg.supplemental-metadata.json` (21 Sep 2019); the album's `metadata.json` | A Google Takeout export |
| `Takeout/Google Fotos/Fotos von 2019/` | `Strand.jpg` + `Strand.jpg.json`, `Berge.jpg` + `Berge.jpg.supplemental-metadata.json` (dates agree) | The same from an account set to German |

## Walk through it in the app

Use a second, empty folder as the destination, for example `~/Desktop/Sample Library Organized`.

1. **Preview.** Open **Organize**, then **Choose Folders**. Set the source to `Sample Library` and the destination to the empty folder, then click **Preview**. Nothing is copied yet. What it shows:
   - 34 photos, plus 6 sidecar files (`.xmp`, `.AAE` and four Takeout `.json`) that will be copied with their photos: 40 files ready. The Takeout album's `metadata.json` is left out.
   - **Duplicates**: the 3 files in `Old laptop backup`, planned into the destination's `Duplicate/` folder.
   - **Conflicting Dates**: `IMG_20190814_103000.JPG`. Its EXIF date (2 Mar 2021) is used, and **Use Filename Date** offers 14 Aug 2019.
   - **Low Confidence**: `market.jpg`, which has only the Takeout export day (2 Nov 2024).
   - The Canon photos fall on 13–15 June, while the iPhone photos from the same trip fall on 14–16 June.
   - `market.jpg` also appears under **Conflicting Dates**, and **Use Google Takeout Date** offers 21 Sep 2019.
2. **Fix the camera clock.** In the preview, click **Fix Camera Clock…**. Under **Which Files**, pick the camera **Canon EOS R6** (or the `Canon` folder). Choose **Shift Time**, **Later**, 1 day, 3 hours. The sheet lists the old date, new date, old folder and new folder for all 8 photos. Apply it, then rebuild the preview: the Canon photos now sit on 14–16 June beside the iPhone photos. The correction can be undone. Chronoframe never edits the original files.
3. **Copy.** Click **Start Copying**. Every file is copied and verified, and a receipt is written. Open the **Copy Summary** and click **See Every File…** to see each file found, where it went, and what was left out and why.
4. **Find a photo.** Go to **History**, open **Find a Photo** and search for `IMG_4003` or `harbour`. It shows where that file went.
5. **Verify my archive.**
   1. Open **Verify** and choose the destination folder. Click **Check Now**, then **Start Tracking This Folder as It Is Today**, then **Check Now** again. Every tracked photo and video matches its record.
   2. Change one organized photo. Without Terminal, open one in Preview, rotate it and save it; the next check lists it as *Content and modification date changed*, and you can skip the two commands below. To imitate silent damage instead, use Terminal and a checkout of this repository to change one byte:
      ```bash
      swift run --package-path ui ChronoframeSampleLibraryTool damage ~/Desktop/Sample\ Library\ Organized
      ```
      The tool names the file it changed (with the default year/month/day folders, `2019/08/03/2019-08-03_001.jpg`). It keeps the file's dates, the way silent disk damage does. It writes down what it changed in `.organize_logs/.chronoframe-sample-damage.json` (a hidden file Chronoframe does not count as a photo), and it refuses to run again until you restore. It also refuses any folder that has no `.organize_logs` folder or holds no sample-library photo, so it cannot change a real photo.
   3. Click **Check Now** again. That file is listed under **Changed**, as *Content changed, date unchanged*. Then put the byte back:
      ```bash
      swift run --package-path ui ChronoframeSampleLibraryTool restore ~/Desktop/Sample\ Library\ Organized
      ```
      `restore` goes to the file and offset the record names, checks the byte there is still the one `damage` wrote, writes the original back and deletes the record. A further Check Now should list nothing as changed.
6. **Deduplicate.** Open **Deduplicate**, click **Choose Folder…**, pick the original `Sample Library` folder (not the organized copy) and click **Start Scan**. What it shows:
   - **Exact duplicates**: three groups, one for each backup copy. The Leica JPEG's group keeps the RAW+JPEG pair together.
   - **Bursts**: `IMG_0110`–`IMG_0112`.
   - **Look-alikes**: `IMG_0115` and `IMG_0116`.

   Files you remove go to the Trash, and History can undo the removal.
7. **Undo.** In **History**, find the copy from step 3 in the **Undo Center**, click **Undo** and confirm. Chronoframe removes only files whose contents still match the receipt. If you ran step 5 and did not run `restore`, it leaves the changed file where it is.

## How this was checked

The generator's tests (`ui/Tests/ChronoframeSampleLibraryToolTests`) read the generated files with Chronoframe's own code, so a change on either side that breaks this walkthrough fails a test. They cover:

- dates, offsets and camera models, and the name the camera list shows for each brand;
- English and German Takeout year folders, which are never offered as event names, and the step 1 counts;
- the conflicting-date flag and its filename alternative;
- which owner each sidecar resolves to;
- the RAW+JPEG pair, exact copies, and the real Deduplicate scanner's groups;
- the one-byte change, its record, and `restore` putting it back (and refusing when the byte is not the one `damage` wrote).

Step 1's counts are checked by a test that plans the generated library (2026-12-29: 40 files ready). Step 3 was last run as a real copy on 2026-12-19, after #316 to #318 and #326 merged, with the library's earlier 33 files: 32 copied, and the RAW and its JPEG shared a number. On-screen steps 2, 5 and 6 still need a check in the app.

## For maintainers

- **Why a Swift tool.** The owner's fixture builder (`~/ChronoframeTestFixtures/make_test_sets.py`) needs Pillow from PyPI, which is a download at run time. ImageIO writes EXIF and a TIFF-bodied `.DNG` with nothing to install. The tool keeps that builder's shapes: random-shape scenes, bursts made by jitter and brightness, `.xmp`/`.aae` text, and Takeout `.json`. It is a local-only executable like `ChronoframeNASProbeTool`, and the app does not link it.
- **Takeout names** follow the #318 matching rules: `name.ext.json` and `name.ext.supplemental-metadata.json`, a `title` naming the photo, and `photoTakenTime.timestamp` as a string of Unix seconds. An album `metadata.json` is not a photo sidecar.
- **Organize gives a RAW and its JPEG one number** (`2024-06-15_011.DNG`, `2024-06-15_011.JPG`, INV-37), so Deduplicate still sees the pair after organizing. Step 6 scans the original folder because that is where the backup copies sit beside their originals.
