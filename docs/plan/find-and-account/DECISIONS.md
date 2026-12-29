# Find and account — decisions

Status: **plan approved 2026-12-01.** Refreshed against `origin/main` at d3ad03fe. "Approved" marks the owner's answers of 2026-12-01; "orchestrator" marks choices made by the tie-break rule, for the owner to review.

Prefix `FAA`. Runtime decisions appended as `D-FAA-1NN`.

## Tie-break rule for new gaps
Keep every invariant (INV-08, INV-09, INV-26 and the new INV-30 above all); fewest changed lines; copy the named reference pattern; fail closed (report unresolved rather than infer). Log as `D-FAA-1NN`.

- **D-FAA-01 Branch.** `feature/find-and-account` from `origin/main` at d3ad03fe (2026-12-01). `fix/release-2.1-second` is on it as squash merge #313. Never push.
- **D-FAA-02 One index, two faces.** Reconciliation after a run and cross-run lookup read the same `RunOutcomeRecord`; the lookup index is a derived cache in Application Support rebuilt from records and receipts. Deleting `lookup/index.db` loses nothing.
- **D-FAA-03 Receipt is the only proof of a copy.** The record never upgrades a `CopyJobs` COPIED row to `copiedVerified` without a receipt entry (AGENTS.md, "Organize crash recovery has two independent tracks"). Such a row becomes `unresolved` with detail "copied but not in the receipt; verify in History".
- **D-FAA-04 Record is written by the engine, not the executor.** `SwiftOrganizerEngine` owns it so `TransferExecutor` (safety-critical) is untouched. The record is best-effort: a write failure is a warning, never a run failure.
- **D-FAA-05 Record location.** `<destination>/.organize_logs/run_outcome_<stem>.json`, written with `DestinationMetadataFile.replaceFile` (INV-26). It is an artifact like the receipt and is indexed by `RunHistoryIndexer` as `runOutcome`.
- **D-FAA-06 "Changed" outcome. Withdrawn 2026-12-01 (D-FAA-103).** `CopyJobs` has no message column, so a changed file cannot be told from another failure; both are `.failed`.
- **D-FAA-07 Exclusions are counted fully and listed up to 5,000 paths.** Beyond that, counts only, and the record says so in the UI ("and N more").
- **D-FAA-08 Presence never deletes and never follows links.** `POSIXFilesystemPresenceChecker` (lstat semantics) is the single presence primitive for revert, viewer and lookup.
- **D-FAA-09 Revert change is reporting-only.** Inaccessible paths are skipped and counted as `unavailableCount`; nothing about the hash gate (INV-08) changes. The WP is still treated as safety-critical with an orchestrator diff review.
- **D-FAA-10 Legacy receipts index as copiedVerified only.** Runs before this plan have no outcome record; their receipts are indexed so lookup works for old archives, with no claims about non-copied items.
- **D-FAA-11 Search scope.** Substring, case-insensitive, over the original filename; optional source-folder prefix and date range. No fuzzy matching, no content search, no thumbnails.
- **D-FAA-12 Multi-destination.** The index spans every destination the History tab has indexed. History itself stays single-root; Find a Photo shows the destination per hit. A file in a destination the app cannot reach right now (not mounted, or outside the sandbox scope) reads "Unavailable", never "Missing".
- **D-FAA-13 Test placement.** Core: `ui/Tests/ChronoframeAppCoreTests/ChronoframeCoreRunOutcome*Tests.swift`, `ChronoframeCoreMediaLookupIndexTests.swift`; AppCore: `MediaLookupStoreTests.swift`, additions to `HistoryStoreTests.swift`; App: `RunOutcomeCopyTests.swift`, `RunOutcomeDetailSheetTests.swift`, `MediaLookupViewTests.swift`, additions to `ReceiptVerificationTests.swift`, `RunWorkspaceModelTests.swift`, `RunHistoryViewTests.swift`.

## Runtime decisions
- **D-FAA-100 Invariant number (2026-11-27).** INV-30 belongs to this plan. `edit-preservation` takes INV-31 for edited variants (D-EPR-12). Ids are permanent: whichever plan lands first, neither renumbers.

### Owner answers, approved 2026-12-01
- **D-FAA-120 One source for the headline (approved).** The accounted-for line shipped in first-run (`RunAccounting`, `RunAccountingText`) stays the only headline and is not changed. The outcome record sits under it as the per-file list and must reconcile with it (`RunOutcomeReconciliation`, C-01); a disagreement is shown, never hidden, and the sheet has no total of its own.
- **D-FAA-121 Sidecars and edited versions (approved).** Each `.xmp`/`.aae` companion and each `-edited` version is its own item with a role and its owner's path. It is listed under its photo, found by its own name, and left out of the headline counts, which stay media-only. Sidecars that were not copied are listed with the reason.
- **D-FAA-122 Record location and contents (approved).** `<destination>/.organize_logs/run_outcome_<stem>.json`, version 1, shown in History as a new kind. It holds the Photos asset identifier for Photos-import items (B11 needs it) and up to 5,000 left-out file paths.
- **D-FAA-123 Where search lives (approved).** Inside History, a segmented control "Reports and Logs | Find a Photo". No new tab.
- **D-FAA-124 Button wording (approved).** "See Every File…" on the Summary card; sheet title "Every File in This Copy".
- **D-FAA-125 INV-30 and revert (approved).** INV-30 is added with the C-09 text unchanged. Revert counts an unreachable path as "couldn't be checked" instead of "already missing"; no deletion path changes (C-07).

### Orchestrator decisions, 2026-12-01 (for owner review)
- **D-FAA-101 Shipped vocabulary.** Outcome titles reuse shipped words: "Copied", "Already There", "Not copied", "Could not read file", "Waiting for the next copy"; an item without evidence is "Not confirmed" (the word card B11 uses). The History kind is "Copy Summary", not "Run Summary" (clear-path glossary). Exact copies are not a separate outcome because they are copied like any other file; the record keeps the preview status for a later badge.
- **D-FAA-102 Free batch.** Files outside a free batch are `waiting`, not `unresolved`, matching the shipped "waiting for the next copy" sentence. The record's scope is `freeBatch`.
- **D-FAA-103 No "changed" outcome.** See D-FAA-06.
- **D-FAA-104 Resumed copies.** A continued copy has no preview in memory, so its record is built from job rows and receipts only, marked `resumed`, written beside the first record and never over it. The sheet says the list is partial; the index upserts those rows.
- **D-FAA-105 Exclusions travel on the planning result.** The planner collects what discovery left out (counts complete, list capped at 5,000) and the paths of unreadable folders on `DryRunPlanningResult`, instead of threading a callback through `plan`/`planAsync`. Fewer changed lines, and the engine gets the folder paths that today are dropped.
- **D-FAA-106 Photos items.** The identifier comes from the import checkpoint through an optional map on the run configuration; no export code changes. The original Photos file name is not persisted today, so search matches the staged name derived from it; rows say "From Apple Photos" because the staging folder is deleted after the copy. Persisting the true original name is left to B11.
- **D-FAA-107 Which copy put it there.** A hit shows the finish date of its copy and opens that copy's receipt when it is in the current History list. A file copied once and seen again later yields two rows: "Copied on …" and "Already in your library on …".
- **D-FAA-108 No record without a transfer.** The three early endings (empty free batch, unreadable-only, already up to date) write no record in this release: nothing was copied and there is no receipt to join. The Summary card then shows no "See Every File…" button. Follow-up candidate, and a cheap one: these endings do hold the destination lock (corrected 2026-12-01; this entry first said they did not, which the WP-07 reviewer disproved).
- **D-FAA-109 Resume sets `receiptPath`.** `resumeTransfer` never set it, so Undo This Copy was not offered after a continued copy. WP-02 sets it together with `outcomeRecordPath`. Flagged because it changes shipped first-run behaviour.
- **D-FAA-110 lstat in revert.** The presence check uses the lstat-based checker. A dangling link at a receipt path used to count as "already missing"; it now reaches `safeRevert`, whose `O_NOFOLLOW` open refuses it and counts it as preserved. Nothing is deleted in either case.
- **D-FAA-111 No presence column in the sheet.** The sheet lists what the copy did; "is it still there" belongs to Find a Photo, which checks at most 200 rows per search. This keeps the sheet inside H-FAA-1's two seconds.
- **D-FAA-112 One search field.** History's existing search field is reused in Find a Photo with a different prompt, so the UI test that takes the first search field keeps working.
- **D-FAA-113 Undo wording with an unreachable drive.** When some copies could not be checked the message says so and that nothing there was removed; when none could be undone the title is "Undo not finished" instead of "Undo complete".
- **D-FAA-114 German.** Model-translated in the "du" voice and gated by `script/check_german_localization.py`; there is no native reviewer.
- **D-FAA-115 UI-test lane.** New controls carry identifiers and accessibility labels; `ui/Xcode/UITests/` and the accessibility baseline are not edited. Running that lane is owner row H-FAA-5.

### Runtime decisions during the build (orchestrator, from implementer proposals)
- **D-FAA-130 (WP-01).** `RunOutcomeRecordIOError { unsupportedVersion(Int), invalidStem }` is public. `invalidStem` refuses an empty stem or one with "/" or NUL, so the record cannot be written outside `.organize_logs`.
- **D-FAA-131 (WP-01).** The new record types have public memberwise initialisers; AppCore builds them.
- **D-FAA-132 (WP-01).** `RunOutcomeRecordIO.write` adds the `_resumed` suffix itself from `record.scope`; callers pass the plain stem.
- **D-FAA-133 (WP-01).** Drop-manifest discovery also reports hidden, system and non-media entries, so a staged Photos source does not under-count what was left out. Reporting only.
- **D-FAA-134 (WP-01).** A manifest entry outside the root, or a link or package in a manifest, is listed both as left out and as "couldn't be read", because the planner already raises a folder issue for it. The record is then not complete, which fails closed. The sheet must not show the same path twice.
- **D-FAA-135 (WP-01).** Order: owner, its edited versions (each with its sidecars), the owner's sidecars, then leftovers by path. A duplicated source in the receipt or job input keeps its first entry.
- **D-FAA-136 (WP-01).** Photos identifier matching resolves links only when the map is non-empty.
- **D-FAA-140 (WP-02).** The CLI's `artifacts.receipt` and `artifacts.outcome_record` are JSON null when absent (C-03); the older keys are still omitted when absent.
- **D-FAA-141 (WP-02).** When one receipt of a copy cannot be read, the record is still written with one warning; only readable receipts are listed, and files from the unreadable one read "Not confirmed".
- **D-FAA-142 (WP-02).** A continued copy whose job rows carry no run ID (rows older than run IDs) gets a record built from receipts only.
- **D-FAA-143 (WP-02).** The warning is emitted just before the copy completes, with the other issues.
- **D-FAA-144 (WP-02, revises D-FAA-109).** A continued copy sets `receiptPath` only when its run ID has exactly one receipt. A real stop-and-continue leaves two receipts, and Undo This Copy would have undone only the second part, so in that case the path stays unset, as it was before this plan, and Undo is offered per receipt in History. `outcomeRecordPath` is always set. Found by the WP-02 reviewer.
- **D-FAA-150 (WP-02b).** The staged-path-to-asset map is built inline where `PhotosImportStore` builds the import context; the checkpoint file and format are untouched. A continued import keeps identifiers for assets exported before the stop.
- **D-FAA-151 (WP-02b).** `RunConfiguration` is never written to disk or logged, so asset identifiers reach disk only through the outcome record and the existing Photos checkpoint.
- **D-FAA-160 (WP-03).** A legacy receipt is indexed under its own run ID; one without a run ID gets a stable ID derived from its destination and file name, so indexing it twice changes nothing.
- **D-FAA-161 (WP-03).** A legacy receipt never overwrites a row that came from an outcome record.
- **D-FAA-162 (WP-03).** A search hit links to a receipt only when its record joins exactly one receipt. A copy that was stopped and continued has two, the record cannot say which lists a given file, so those hits carry no link and the customer uses History. Found by the WP-03 reviewer.
- **D-FAA-163 (WP-03).** Search dates are inclusive; the source-folder filter is a string prefix and, like the name match, ignores ASCII case; results are fully ordered.
- **D-FAA-164 (WP-03).** Index rows this version cannot interpret (written by a newer app) are left out of results, not guessed.
- **D-FAA-165 (WP-03).** An empty destination path reads as "no copy", not as "Missing".
- **D-FAA-166 (WP-03).** `MediaLookupIndexError` has one case; its text is English-only and never shown: the store shows its own localised sentence (C-06). `hasRecord` means "the run has any rows", so WP-04 decides which receipts are legacy from the History list itself (D-FAA-170).
- **D-FAA-170 (WP-04).** Which receipts are "legacy" is decided once per History load from the file names in the list: a receipt is indexed on its own only when no Copy Summary file carries its run ID. Both receipts of an old stopped-and-continued copy are indexed.
- **D-FAA-171 (WP-04).** `MediaLookupStore.defaultIndexURL()` is `nonisolated`.
- **D-FAA-172 (WP-04).** A Copy Summary file that cannot be decoded still keeps its copy's receipts from being indexed on their own; the file is retried on the next load. Until then that copy's files are absent from search, and nothing wrong is claimed.
- **D-FAA-173 (WP-04).** The index-failure message stays until a search succeeds.
- **D-FAA-174 (WP-04).** A History entry with no known size is not indexed.
- **D-FAA-175 (WP-04).** The History hook runs after entries are published, with the destination scope open and the destination lock already released; indexing reads the destination and writes only Application Support.
- **D-FAA-176 (WP-04). Known gap: moved or renamed destination.** Records keep the destination path they were written with. After a rename, search rows for older copies still show the old path and read "Unavailable" or "Missing" there; the records are re-read once per app session. Rewriting rows to the current root is left for a follow-up (it needs an index API change). Found by the implementer and the WP-04 reviewer.
- **D-FAA-180 (WP-05).** An entry that could not be checked does not advance revert's progress counter, like a missing one.
- **D-FAA-181 (WP-05).** `unavailableCount` sits after `missingCount` in `RunMetrics` and `RunPhaseResult`, and last in `RevertExecutionResult`; all defaulted.
- **D-FAA-184 (WP-05, orchestrator, amends C-07 and C-05). Unmounted destination.** The presence primitive answers "missing" for a path whose drive is not mounted, which is the main case INV-30 is about. Revert and search therefore first ask whether the destination itself can be reached: if not, a path under it is "couldn't be checked", never "missing". Cost: a destination folder the customer really deleted also reads "couldn't be checked"; that fails closed. In revert this adds one check before the loop and one condition on the missing branch; no deletion path changes. Found in the orchestrator's safety review. **For owner review: it goes beyond the C-07 text approved on 2026-12-01.**
- **D-FAA-185 (WP-05).** Three call-count assertions in `MediaLookupStoreTests` now count per-hit checks apart from destination-root probes; expected values (2, 2, 200) are unchanged.
- **D-FAA-186 (WP-05). Known limit of D-FAA-184.** The destination check does not follow links. A destination that is a link to an unmounted drive reads as reachable, so files under it still read "missing". Nothing is deleted either way. Found by the WP-05 reviewer.
- **D-FAA-191 (WP-06a).** A folder that could not be opened is listed as "Could not read folder".
- **D-FAA-193 (WP-06a).** The "could not be confirmed" note counts sidecars too; a sidecar the planner never planned appears only under "Not copied".
- **D-FAA-195 (WP-06a).** Timeline line for an undo with unchecked copies: "Some copies could not be checked, so they were left where they are."
- **D-FAA-196 (WP-06a).** In the receipt viewer a dangling link at a receipt path now reads "Modified" instead of "Missing" (same cause as D-FAA-110). `verifyStatus` keeps an unused `fileManager:` parameter so call sites are unchanged.
- **D-FAA-197 (WP-06a, revises D-FAA-113).** The title is "Undo not finished" whenever any copy could not be checked, including when others were undone: an undo that has to be repeated is not complete. The hero's "Now" row, the status tile ("Needs attention") and VoiceOver follow. With nothing unchecked every string is as shipped. Found by the WP-06a reviewer (the "Now" row still said "Revert complete").
- **D-FAA-198 (WP-06a). Left as is.** The plain log still writes "Revert complete: …" and "Finished: Revert complete" for every undo, as before this plan; `RunAnnouncementPlanner.Snapshot.revertedCount` is carried but no longer read. Both are small follow-ups.
- **D-FAA-200 (WP-06b).** Under XCTest or a UI-test scenario the file-name index lives in a temporary folder, never in the real Application Support, following the existing pattern for the dedupe review store.
- **D-FAA-201 (WP-06b).** A row with no copy ("No copy was made") or one whose presence has not been checked yet shows no presence badge; it is never shown as "Missing". Presence for rows past the first 200 is checked when the row appears.
- **D-FAA-202 (WP-06b).** "Open Receipt" is offered only when the hit links to exactly one receipt and that receipt is in the History list currently shown for the same destination.
- **D-FAA-203 (WP-06b).** "No file with that name…" is shown only after a search for the name now typed has finished with no result; until then the list shows progress. `MediaLookupStore.lastCompletedName` was added for this. Found by the WP-06b reviewer.
- **D-FAA-204 (WP-06b). Left as is.** Switching between "Reports and Logs" and "Find a Photo" keeps the filter and timeline selection but resets the scroll position.
- **D-FAA-205 (WP-07, clarifies D-FAA-121).** "Headline counts stay media-only" means sidecars are left out. An edited version is a photo and is counted, as the shipped accounted-for line already does.
- **D-FAA-206 (WP-07).** German: the "could not be checked" sentence is number-neutral ("Nicht geprüft: %@, weil …") because the count arrives as "1 Kopie" or "%@ Kopien"; "could not be confirmed" adds "Datei/Dateien". 47 new keys, model-translated and model-reviewed (D-FAA-114).
- **D-FAA-207 (WP-07). Known items, not fixed.** Find a Photo returns at most 500 rows per search and shows no "more results" note (documented in `SAFETY_AND_RECOVERY.md`); the warning revert raises for an unchecked path is English-only because `ChronoframeCore` has no localisation, like its neighbours; History's search matches kind titles in English only; `docs/TECHNICAL.md` lines 346 and 350 list event keys that were already stale before this plan.

### Owner review of the build, approved 2026-12-01 (second batch)
- **D-FAA-210 (approved).** D-FAA-184 stays as built: a path under an unreachable destination is "couldn't be checked" in revert and in search.
- **D-FAA-211 (approved).** D-FAA-197 stays: "Undo not finished" whenever any copy could not be checked.
- **D-FAA-212 (approved).** D-FAA-144 stays: no Undo This Copy on the Summary card for a continued copy; each receipt is undone from History.
- **D-FAA-213 (approved, reverses D-FAA-108).** The three endings that copy nothing ("Already up to date", an empty free batch, an unreadable-only copy) also write a Copy Summary. Built as WP-08.
- **D-FAA-214 (approved, closes D-FAA-176).** Find a Photo follows a renamed or moved destination: rows are stored under the destination History is showing. Built as WP-09. Receipts older than Copy Summary records keep the paths written in them.
- **D-FAA-215 (approved).** When a search is cut off at 500 rows the list says so. Built as WP-10.
- **D-FAA-216 (approved).** D-FAA-106 stays: the true original Photos file name is left to B11.
- **D-FAA-217 (approved).** BLOCKED B-1 is closed by the owner running H-FAA-1 and H-FAA-2; it stays open until he records them.

### Runtime decisions, follow-ups
- **D-FAA-220 (WP-08).** The run ID is created before the three no-copy endings so their record can carry it; a real copy still uses that one ID for its reservation, job rows and receipt. A no-copy ending never reserves or charges anything.
- **D-FAA-221 (WP-08).** After "Already up to date" and an empty free batch the Summary card shows "See Every File…". After a copy that could read nothing the status is "failed", which shows no Summary card, so that Copy Summary is opened from History. Changing the card for failed copies is not part of this plan.
- **D-FAA-222 (WP-08).** In a clean re-run a sidecar beside an already-present photo is not listed (the planner does not plan it), so the list never says something "could not be confirmed" after a clean re-run. An empty-free-batch list shows the planned photos as waiting but not their sidecars.
- **D-FAA-223 (WP-09, orchestrator; consequence of D-FAA-213).** Every re-run of a folder now writes a record, so the same file would appear in Find a Photo once per re-run. Search shows every "Copied" row but only the newest row of any other kind per file and destination. **For owner review, not changed:** each re-run still adds a record file to `.organize_logs` (the WP-08 reviewer estimates about 350 bytes per file, so about 7 MB per re-run of a 20,000-file folder; not measured). Options are to keep only the newest no-copy record per source folder, or to stop writing one when nothing changed since the last.
- **D-FAA-230 (WP-09).** Ties between "seen again" rows go to the greatest run ID; the newest such row is chosen among rows that pass the search filters, so a date or outcome filter never hides the only answer; rows whose outcome this version cannot read are left out before ranking.
- **D-FAA-233 (WP-09, orchestrator, refines D-FAA-223).** A file is never listed as not copied, not confirmed or waiting once a later copy of it succeeded. A "seen again" row after the copy is still shown.
- **D-FAA-234 (WP-09, orchestrator).** A receipt older than Copy Summary records, read again after its destination was renamed, moves its rows to the new destination and is not listed twice. This works only for receipts that carry a run ID; the oldest receipts stay listed once per destination that read them.
- **D-FAA-235 (WP-09, orchestrator).** A file whose recorded path lies outside the destination now shown (an old receipt after a rename) reads "Unavailable", never "Missing": Chronoframe cannot tell whether it is gone.
- **D-FAA-236 (WP-09). Known limits.** After a rename and a rename back, rows under the in-between name remain and read "Unavailable". A duplicated library folder is indexed under each copy as History shows it. A receipt that was indexed on its own, later gained a Copy Summary, and also exists in a second copy of the library without that summary can lose its rows from search until the index is rebuilt; no normal path produces this. Rows a newer app wrote with a role or source kind this version cannot read can hide an older row of the same file.
- **D-FAA-237 (WP-09). Process.** WP-09 needed three review rounds; after the second "changes required" the orchestrator applied the reviewer's two fixes itself (BLOCKED B-2).
- **D-FAA-241 (WP-10).** The search asks for one row more than it shows to know whether the list was cut off; the note names the number of rows shown.

## Owner answers, third batch (approved 2026-12-01)
- **D-FAA-250 (approved).** WP-09 is accepted as built, with D-FAA-233 and D-FAA-234. BLOCKED B-2 stays for Nishith to mark.
- **D-FAA-251 (approved).** Keep only the newest no-copy Copy Summary per source folder: WP-11, C-16. Records of copies that copied files are never touched.
- **D-FAA-252 (approved).** "See Every File…" appears after a failed copy whenever a Copy Summary exists: WP-12, C-17. Replaces the last sentence of D-FAA-221.
- **D-FAA-253 (approved).** Rows under an in-between destination name after a rename and rename back stay a known limit (D-FAA-236).
- **D-FAA-254 (orchestrator, WP-11).** "Same source folder" means equal `sourceRoot`, `scope` and `sourceKind`. A free-batch ending and a full ending keep one record each. An Apple Photos import stages to a new folder each time, so its records never match and are all kept.
- **D-FAA-255 (orchestrator, WP-11).** A record whose run has any receipt file on disk is skipped by file name, without being read: a copy whose receipt could not be read lists no receipt in its record and must not be mistaken for a no-copy ending. This also keeps the pass from reading large records.
- **D-FAA-256 (orchestrator, WP-11).** Find a Photo forgets a removed record's rows only when the logs folder is reachable and the file is confirmed missing. This also covers a record the person deleted by hand.
- **D-FAA-257 (orchestrator, WP-11, from review).** A Copy Summary with any item that could not be confirmed (`unresolved`) is never removed either. This covers a copy whose receipt could not be read and was later deleted by hand; a clean no-copy ending never has such an item (D-FAA-222).
- **D-FAA-258 (WP-12).** After a failed copy the button is a row directly under the status card on the Run screen, not inside it: the status card is shared by every state and was left unchanged. The single sheet moved from the Summary card to the Run screen so both buttons open it.
- **D-FAA-259 (chronoframe-planning#89, 2026-12-29).** Start Copying is off in the menu whenever the button is off, so a preview that plans nothing cannot start a copy. The preview itself says "Already up to date" (only when every file was read and found in the library) and offers "See Every File…", which opens the Review tab with all files instead of the Copy Summary sheet: no copy ran, so there is no Copy Summary to open. With nothing found at all it offers Choose Folders. The steps of H-FAA-1 and H-FAA-7 follow; the "nothing to copy" and failed-copy results stay for copies whose files change after the preview.
