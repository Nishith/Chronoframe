# Google Takeout dates — evidence ledger (owner rows)

Status: plan written 2026-12-06. Results are in the table; only Nishith marks a row. Never open a real Google account for these rows; use a Takeout export you already downloaded, and never commit any photo or `.json` from it (record file **names** and counts only).

| Row | What to run | Pass when | Status | Evidence |
|---|---|---|---|---|
| H-TKO-1 | Take one real Takeout export (about 50 to 200 photos from one album, including at least one long file name, one edited photo, one duplicate-named photo and one video). Extract every zip into **one** folder. Count the sidecar name forms with the command under the table. Then run Organize Preview on the folder and count rows in the Conflicting Dates and Low Confidence filters. Reworded 2026-12-28 (#122): a photo with no date inside it or in its name shows the file's own date, so it is not under Unknown Date | The four counts add up to the number of `.json` files. Every `other` file is either an album `metadata.json`, a numbered duplicate (`name.ext(1).json`) or a name the fixtures TF-01 to TF-08 do not model; list any unmodelled name in the evidence note (file name only) and log it as a proposal, not a fix. Photos with a `name.ext.json` or `name.ext.supplemental-metadata.json` beside them show a Takeout alternative when their date differs by more than a day | todo-hardware | counts and a list of unmodelled names; agent-run 2026-12-28, awaiting owner: not run, needs a real export |
| H-TKO-2 | In the same preview: open a conflicting-date row, read the line, press "Use Google Takeout Date"; do the same on a conflicting-date row that reads "Created Date · Low" (a photo with no date inside it or in its name). Note the new date folder. Start Copying to a temporary destination. `ls` the date folder beside each chosen photo. Then History → Undo that copy. Reworded 2026-12-28 (#122): there is no Unknown date row for such a photo | Both rows offer the date and change nothing until chosen; each chosen photo lands in the UTC day shown in the line; every matched sidecar is beside its photo as `<photo name>.json` or `<photo name>.supplemental-metadata.json`; the source folder is byte-for-byte unchanged (`diff -r` against a copy made before); Undo removes each sidecar with its photo and leaves everything else | pass-hardware (2026-12-30, Nishith) | 2 screenshots, `ls`, `diff -r` exit code; 2.1 (608, Debug, main `60d39e84`), agent run 2026-12-30 on test sets, accepted by the owner: dates changed only when chosen, 400 of 400 files identical, each .json beside its photo, undo removed all 400 and kept an unrelated file |
| H-TKO-3 | Organize Preview of a Takeout of about 20,000 photos, once with the `.json` files and once with them moved out of the folder | Preview finishes both times without error; record both times and the difference. The plan sets no threshold; the owner decides whether the difference is acceptable | pass-hardware (2026-12-30, Nishith) | two timings; 2.1 (608, Debug, main `60d39e84`), agent run 2026-12-30 on test sets, accepted by the owner: 20,200 photos, about 14 s with the .json files and 10 s without; the owner finds the difference acceptable |
| H-TKO-4 | Read every new on-screen string, the FAQ entries, the TROUBLESHOOTING entry and the SAFETY_AND_RECOVERY paragraph between the `takeout:begin` and `takeout:end` markers, as if quoted by a journalist | Nothing says or implies it is safe to delete, remove, close or cancel anything in Google, or that the folder is a complete or backed-up copy. The one FAQ sentence about the Google account (D-TKO-18) is approved or removed | pass-hardware (2026-12-30, Nishith) | note; agent-run 2026-12-28: pass except #122, since closed; the owner approved the FAQ entry about the Google account as written, 2026-12-30 |
| H-TKO-5 | VoiceOver through a conflicting-date row and a row for a photo with no date inside it, English and German. Reworded 2026-12-28 (#122) | The chosen source, the alternative's source and date are read in order; the row for the photo with no date inside it reads "Chosen date Created Date, <date>. Alternative date Google Takeout, <date>" ("No date found" appears only if the file has no usable file date either); no clipped German | todo-hardware | note; heard by the owner in English and German on 2.1 (609), 2026-12-30. The German button "Datum aus Google Takeout verwenden" was cut off (the 2026-12-28 note was wrong); fixed in #388 and not yet seen in the app |

### Command for H-TKO-1

Pipes sit in a code block because a table cell would split on them. Replace `<Takeout>` with the extracted folder.

```bash
find "<Takeout>/Google Photos" -type f -iname '*.json' ! -iname 'metadata.json' \
  -exec basename {} \; \
  | awk '{ n=tolower($0) } n ~ /\.supplemental-metadata\.json$/ {a++; next} n ~ /\.supplemental-[a-z-]*\.json$/ {b++; next} n ~ /\.(jpe?g|heic|png|gif|tiff?|webp|mp4|mov|m4v|avi|3gp)\.json$/ {c++; next} {d++} END {print "supplemental:" a+0, "supplemental-cut:" b+0, "name.ext.json:" c+0, "other:" d+0}'
```

It prints four counts: `supplemental` (`name.ext.supplemental-metadata.json`), `supplemental-cut` (that suffix shortened), `name.ext.json`, and `other`. The awk part was run against sample names on 2026-12-06 and printed `supplemental:1 supplemental-cut:1 name.ext.json:2 other:2`; the `find` part was not run.

## Merge steps (owner)

1. Assign the invariant number `N` (next free after the highest bullet in `AGENTS.md` on the merge base; 32 was the highest on 2026-12-06, and find-and-account, guardian-verify and batch-clock may take numbers first).
2. Rename the tags: `grep -rl "AGENTS-INVARIANT: TKO-A" ui/Tests | xargs sed -i '' "s/AGENTS-INVARIANT: TKO-A/AGENTS-INVARIANT: N/"`.
3. Append the bullet from `CONTRACTS.md` C-09 to `## Safety Invariants` in `AGENTS.md` with `INV-TKO-A` replaced by `INV-N`.
4. `script/check_agents_invariants_have_tests.sh` must exit 0 and report the new count.
5. Mark the `docs/plan/release-2.1/PROGRESS.md` row 5 owner-check counts after rows H-TKO-1 to H-TKO-5 are recorded here.
