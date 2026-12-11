# Next-half implementation plans (Nov 2026 – Apr 2027)

Status (2026-11-30): plans 1 to 3a shipped (PRs #266 to #269, follow-up #274); plan 5 was superseded by plan 6, which shipped in #307 to #311; B8 shipped as edit preservation (#299); plan 4 is not started. The rest of the 2.1 queue is in [Release 2.1 scope and press lens](#release-21-scope-and-press-lens-2026-11-30); its scope and order were approved 2026-12-01, and each card still needs an implementation plan before code is written. Prepared 2026-11-07 from the Round 3 ranking in [`docs/next-half-product-review-2026-11-07.md`](../../next-half-product-review-2026-11-07.md). A plan changes product behavior only when its orchestrator runs and Nishith merges its branch.

Owner decisions recorded 2026-11-07: ranks 1–5 at full depth, ranks 6–10 as backlog cards; finish NAS on `feature/nas-v1`, then one branch and one plan folder per feature; Opus orchestrates, Sonnet implements and reviews, Haiku does data entry; agents never touch App Review, StoreKit, hardware checks or release flag values.

## Run order

| # | Plan folder | Branch | Base | Prefix | Rank in review | Status |
|---|---|---|---|---|---|---|
| 1 | [`nas-public/`](../nas-public/) | `feature/nas-v1` (existing) | — | `NASP` | 1 — take NAS v1 public | shipped in #266 (NAS flag still off; hardware rows open) |
| 2 | [`dedupe-persistence/`](../dedupe-persistence/) | `feature/dedupe-persistence` | `main` after #1 merges | `DDP` | 2 — dedupe review survives relaunch | shipped in #267 |
| 3 | [`photos-import-resume/`](../photos-import-resume/) | `feature/photos-import-resume` | `main` after #2 merges | `PIR` | 3 — visible, cancellable, resumable Photos import | shipped in #268 |
| 3a | [`clear-path/`](../clear-path/) | `feature/clear-path` | `feature/photos-import-resume` (stacked, D-CLP-01) | `CLP` | UX review 2026-11-12 — plain-language Organize and Deduplicate flow, several folders at once | shipped in #269, follow-up #274 |
| 4 | [`find-and-account/`](../find-and-account/) | `feature/find-and-account` | `main` after #3 merges | `FAA` | 4 — item-level reconciliation and original-name lookup | not started |
| 5 | [`first-ten-minutes/`](../first-ten-minutes/) | `feature/first-ten-minutes` | `main` after #4 merges | `FTM` | 5 — preflight, free batch, proof | superseded 2026-11-28 by docs/plan/first-run-experience (D-FRX-08). Not built. |
| 6 | [`first-run-experience/`](../first-run-experience/) | `feature/first-run-trust`, `feature/first-run-duplicates`, `feature/first-run-guided` (stacked, D-FRX-01) | `main` after #299 | `FRX` | six onboarding recommendations approved 2026-11-28 | shipped in #307 to #309, follow-ups #310 and #311; owner rows H-FRX-1 to H-FRX-8 not run |
| 6a | [`edit-preservation/`](../edit-preservation/) | `feature/edit-preservation-impl` | `main` after #298 | `EPR` | 9 (B8) plus edited Photos versions | shipped in #299 (INV-31) |

Each plan is self-contained: `CONTRACTS.md`, `DECISIONS.md`, `IMPLEMENTATION_PLAN.md`, `PROGRESS.md`, `ACCEPTANCE_MATRIX.md`, `BLOCKED.md`, `EVIDENCE_LEDGER.md`. Shared files live here: [`AGENT_RULES.md`](AGENT_RULES.md), [`bin/cf_swift.sh`](bin/cf_swift.sh), [`ORCHESTRATOR_KICKOFF.md`](ORCHESTRATOR_KICKOFF.md), [`claude-config/`](claude-config/) (install into the gitignored `.claude/`).

Plan 3a (added 2026-11-12, now shipped) rewrote the Setup, Run, Health and Deduplicate review screens' copy and layout and adds a folder list to Setup. Plans 4 and 5 were written before it: their line references into `Views/Setup/`, `Views/Run/`, `SetupCoordinator.swift`, `RunSessionStore.swift` prompt text and `RootSplitView.swift`, and any UI copy they specify (for example "Start Transfer", now "Start Copying"), must be refreshed against the code before either runs.

Plans 2–5 may be reordered by the owner; each `DECISIONS.md` D-01 names its base and must be edited if the base changes. Plan 4 reuses the receipt-mapping index that plan 3's checkpoint file does not need, so they are independent; plan 5 reads plan 3's staging estimate and plan 4's outcome index when present, and degrades to "not estimated" when absent (its contracts say how).

## Preconditions that are not plans

- **App Review and App Store metadata.** Owner-only; V2 (build 511) was approved and released on 2026-10-22. No plan edits StoreKit configuration, purchase code, or App Store metadata.
- **NAS hardware checks H1–H8.** Owner-only; procedures in `docs/plan/nas-v1/EVIDENCE_LEDGER.md`, results in `docs/plan/nas-public/EVIDENCE_LEDGER.md` (H1 failed on the Synology profile; several rows still open).
- **Release flag flips** (`NASCapability.isEnabled` release value). Owner-only, after the ledger rows read `pass-hardware`.

## Release 2.1 scope and press lens (2026-11-30)

Status: **approved 2026-12-01** (prepared 2026-11-30). Owner decisions: 2.1 ships when ranks 1 to 11 and everything added here are done, with no date; press outreach follows 2.1; the build order, the press scope additions and cards B12 to B14 are accepted; NAS public is required for 2.1. On 2026-12-10 the owner moved B11 and B12 to 2.2; NAS public stays. Each card still needs its own implementation plan and approval before code is written. Statuses below were checked against `git log origin/main` and each plan's `PROGRESS.md` on 2026-11-30; nothing was built or run.

State for every item, the owner checks still owed and the release gates are tracked in [`../release-2.1/PROGRESS.md`](../release-2.1/PROGRESS.md). This section holds scope and order only.

### The story 2.1 has to carry

One sentence a writer can repeat: **Chronoframe organizes a photo archive and can show that every file is accounted for and unchanged.** Each remaining item is judged by whether a reviewer can see that for themselves in a few minutes.

| Audience | Outlets on the outreach list | What they need to see | Carried by |
|---|---|---|---|
| Mac generalists | Six Colors, 9to5Mac, TidBITS | A plain job done safely; proof, not claims | Find and account, B9, B11 |
| Technical | Michael Tsai, TidBITS | How verification, receipts and undo work | B9, B14 post |
| Automation | MacStories, MacSparky | Shortcuts actions with usable output | B12 |
| Photographers | Thomas Fitzgerald | RAW and sidecar safety, clock repair | Edit preservation (shipped), B6 |

### Build order

One branch and one plan folder per item, each based on `main` after the previous one merges unless its plan's D-01 says otherwise. Items with no dependency between them may be reordered.

| Order | Item | Plan folder (prefix) | Depends on | Press role | State |
|---|---|---|---|---|---|
| 1 | Find and account (rank 4) | `find-and-account/` (`FAA`) | none | The demo: "where did IMG_1234 go" | Plan written 2026-11-07, not started. Refresh before running (see below). |
| 2 | B9 Verify my archive | `guardian-verify/` (`GVF`) | none; FAA records not read (D-GVF-153) | The headline for Mac and technical press | Built on `feature/guardian-verify` (2026-12-02, not pushed, not verified in the app); plan refreshed 2026-12-05; merges after #315. Owner rows H-GVF-1 to H-GVF-11 run before merge. |
| 3 | B6 Batch camera-clock correction | `batch-clock/` (`BCL`) | none | The photographer feature | Card only |
| 4 | B11 Already-archived view in Photos import | `photos-archived-view/` (`PAV`) | FAA index; plan 3 checkpoint | Leaving iCloud, the most common reader job | Moved to 2.2 (owner, 2026-12-10) |
| 5 | B10 Takeout rescue | `takeout-dates/` (`TKO`) | companion rule (shipped in #299) | Leaving Google Photos | Card only |
| 6 | B7 Protected folders, then keeper preference | `protected-folders/` (`PRF`) | none | None; built for users | Card only |
| 7 | B12 Shortcuts actions and Finder Quick Actions | `shortcuts-actions/` (`SCA`) | FAA, B9, B6 | Required for MacStories and MacSparky | Moved to 2.2 (owner, 2026-12-10) |
| 8 | B13 Reviewer sample library | `press-kit/` (`PRK`) | every item above | Lets a writer see the value in five minutes | New card |
| 9 | B14 Technical post and press page | `press-kit/` (`PRK`) | B9, FAA | What Tsai and TidBITS link to | New card |
| owner | NAS public (rank 1) | `nas-public/` | hardware rows H1 to H8, flag flip | Second angle for NAS owners, stated as "organize the photos on your NAS onto a drive, and check a NAS library"; never "organize onto a NAS" | Merged, flag off. Required for 2.1 (owner, 2026-12-01). Copying into an SMB share is refused by design (D-NASP-130, D-NASP-131). |

Changes from the Round 4 order: B9 moves from rank 10 to second, because it is the headline and nothing blocks it; B10 is no longer "first to drop", since 2.1 has no capacity limit and leaving Google Photos is a broad reader job; B7 moves last among features because it has no press role. B11 stays behind FAA because it needs the mapping index.

### Before each implementation plan is written

- **Find and account.** The plan predates clear-path, first-run experience and edit preservation. Refresh every line reference into `Views/Setup/`, `Views/Run/`, `SetupCoordinator.swift` and `RunSessionStore.swift`, and all UI copy. Decide how companions and edited variants appear in the outcome record. INV-30 is reserved for it (D-EPR-12); `AGENTS.md` has no INV-30 yet.
- **B9.** Read `GuardianScheduler`, `GuardianStore` and `SwiftGuardianEngine` to list what the scrub-only workspace reuses. Confirm `GuardianManifestUpdater.accept` covers a first baseline of a whole existing folder (press scope below).
- **B6.** Confirm `ReviewOverrides` can record which batch wrote an override, so undo removes exactly that batch.
- **B11.** Answer the card's open question: whether the Photos asset identifier is persisted with the destination mapping.
- **B12.** List what each intent returns and which intents may run without the app in front. No intent may purchase (existing CI guard) or mutate without the same lock and receipt path as the app.

### Press scope added to existing cards

These widen the cards below. Accepted 2026-12-01.

- **B9, start from an existing archive.** The card baselines only from a verified Organize receipt, so a reviewer could verify nothing but what Chronoframe copied. Add an explicit "Start tracking this folder as it is today" action that records the current digests through `GuardianManifestUpdater.accept`. INV-23 already allows trust by explicit user acceptance. Copy must say it records today's state and proves nothing about earlier damage.
- **B9, results a writer can quote.** The report names each changed or missing file with its path, the date it was last verified and the date the change was found, and exports as CSV.
- **B6, the before and after is the screenshot.** The preview shows old date, new date and the destination folder each item moves to, for the whole batch.
- **B10 and B11, wording.** Neither may say or imply "safe to delete" from Google or iCloud. This is unchanged from Round 4 and matters more when a journalist is quoting the screen.
- **Find and account, a visible answer.** Typing an original file name returns where it is now, which run put it there and whether it is still present.

### Considered for the press lens and declined

- **Guardian mirror and restore.** The Round 4 reasons stand: largest expansion of responsibility, and a same-drive mirror is not a backup. B9 tells the same story for a fraction of the risk.
- **Card ingest with a "safe to format" verdict.** Conflicts with the "never imply safe to delete" rule and serves working professionals, who are not the primary customer.
- **Library timeline with gaps.** Overlaps the "reviewed through" calendar and space report removed in Round 3.
- **Metadata-complete export from Photos, direct iPhone import.** PhotoKit cannot deliver the first in full; the second carries a high support cost and no proof story.

### Owner decisions (2026-12-01)

1. Build order accepted as written.
2. B12, B13 and B14 are 2.1 scope, including the technical post and the press page.
3. B9 gets the "start from an existing archive" action.
4. NAS public is required for 2.1; the release waits for its hardware rows.

## Backlog cards (ranks 6–11 and press additions B12–B14)

Each card is the seed of a future plan folder. Scope lines are the Round 3 boundaries; nothing below is approved for implementation.

Order after Round 4 (2026-11-10): **B11** (rank 6), B6 (7), B7 (8), B8 (9), B9 (10), B10 (11). Card IDs are unchanged so existing references stay valid. The 2.1 build order in the section above supersedes this order (2026-11-30); B8 has shipped.

### B11 — Already-archived view and date-range selection in Photos import (`feature/photos-archived-view`)
- **Job:** "I offload from iCloud every few months; show me what is already in my archive and import only the rest."
- **Evidence:** Round 4 of the product review (r/ApplePhotos thread, 2026-11-04).
- **Builds on:** plan 3's checkpoint (`exportedAssetIDs`), plan 4's media-mapping index, the existing album and smart-album browser.
- **Scope:** record the Photos asset identifier with each verified destination mapping; in the Photos import browser, mark an asset "In archive" only when its recorded destination still passes an identity check, otherwise "Not confirmed"; select by capture-date range in addition to albums; offer "skip items already in archive" so they are not exported or downloaded again; show counts of archived, not confirmed and new for the selection.
- **Out:** any write to Photos (no albums, no deletion), any "safe to delete" wording, pre-export size totals (no public PhotoKit size, D-PIR-05), folder-side junk detection.
- **Open question:** whether the asset identifier is persisted with the destination mapping today.
- **Invariants to tag:** Photos read-only (22); source read-only.

### B6 — Batch camera-clock correction (`feature/batch-clock`)
- **Job:** a camera's clock was wrong for a trip; shift every selected item's capture time by one offset, or assign one date, with before/after preview and one-step undo.
- **Builds on:** per-item date editing in `PreviewReviewPanel`, durable `ReviewOverrides`, the conflicting-date review (shipped in #261 and #272).
- **Scope:** selection by folder, camera model or date range inside the current preview; offset shift preserves relative times; assignment sets one date; preview lists before/after date and destination folder per item; accept writes overrides, never source metadata; undo removes exactly the overrides the batch wrote.
- **Out:** editing EXIF, cross-run batches, Live Photo halves getting different offsets (units move together).
- **Invariants to tag:** source read-only; review gate before copy.

### B7 — Protected folders, then keeper preference (`feature/protected-folders`)
- **Job:** "never Trash anything in my curated album" and, later, "when copies are equivalent, keep the one in this folder".
- **Builds on:** `DeduplicateModels` keeper-priority substrate; `DeduplicationPlanner.plan` as the single plan source.
- **Scope, slice 1 (protection):** a protected-subfolder list within the selected dedupe root; the planner refuses any destructive target inside a protected path and any pair/sidecar unit that contains one; the commit footer shows protected counts. **Slice 2 (preference):** a preferred-subfolder list that only breaks ties among equivalents.
- **Out:** cross-root protection, Organize-source protection (sources are already read-only), near-duplicate auto decisions.
- **Invariants to tag:** Trash-only; plan integrity/expected identity; Keep-wins pair/sidecar.

### B8 — Existing XMP companions travel with organized photos (shipped in #299 as `edit-preservation/`)
- **Job:** a Lightroom user's `.xmp` ratings and edits are left behind by Organize today.
- **Builds on:** dedupe's sidecar discovery; `MediaDiscovery` extension allowlist; collision renaming in `CopyPlanBuilder`.
- **Scope:** discover `.xmp` whose basename matches exactly one supported media file in the same directory; copy unchanged beside the owner, renamed in lockstep on collision; verified, receipted and reverted with the owner; ambiguous or orphan companions listed as unresolved in the plan.
- **Out:** parsing or rewriting XMP, shared RAW+JPEG sidecars with two owners (unresolved), other sidecar formats.
- **Invariants to tag:** no overwrites; receipt before mutation; revert hash checks.

### B9 — Verify my archive (scrub-only Guardian) (`feature/guardian-verify`)
- **Status:** built on `feature/guardian-verify` on 2026-12-02 (compiled and tested, not verified in the app, never pushed); plan refreshed 2026-12-05 in [`../guardian-verify/`](../guardian-verify/) for a merge after #315. Release gate is a new `GuardianVerifyCapability`, on in release (`GuardianCapability` stays off). Includes the 2026-12-01 press additions. Scope below is the original card; the contracts in the plan folder are authoritative.
- **Job:** "has anything in my archive changed or gone missing since I last checked?"
- **Builds on:** `GuardianLibraryProbe`, `GuardianIntegrityClassifier`, `GuardianManifestStore`, `GuardianScheduler`.
- **Scope:** a Verify workspace behind a new `GuardianVerifyCapability` flag: establish a trusted baseline from a verified Organize receipt, scrub on demand or on the in-app schedule, report unchanged / changed / missing with dates and the exact paths, export the list. Copy for a changed or missing file says to restore it from a backup; it never offers restore.
- **Out:** mirror, restore, any write to the library, a single "safe" score, a background daemon.
- **Invariants to tag:** Guardian scrub read-only; newly observed files never gain trust automatically.

### B10 — Google Takeout rescue, narrow (`feature/takeout-dates`)
- **Job:** an extracted Takeout folder where JSON sidecars carry the real capture dates.
- **Builds on:** the conflicting-date review and alternative-date action (shipped in #261 and #272); B8's companion rule.
- **Scope:** for `name.ext` match exactly one of `name.ext.json`, `name.ext.supplemental-metadata.json` or the truncated-name variant Google documents, in the same directory; read `photoTakenTime.timestamp` as an alternative date shown in the existing conflicting-date review, never applied automatically; copy the JSON as a companion when B8 exists, otherwise leave it and say so.
- **Out:** Google login, album JSON, edited-variant `-edited` files, any date rewrite without review.
- **First to drop** if customer recruitment finds no demand.

### B12 — Shortcuts actions and Finder Quick Actions for the 2.1 capabilities (`feature/shortcuts-actions`)
- **Status:** accepted as 2.1 scope 2026-12-01 (added 2026-11-30 from the press lens; promoted from the maintenance bucket in the product review). No implementation plan yet.
- **Job:** "run my archive chores from Shortcuts and use the result in the next step."
- **Builds on:** `OrganizeFolderIntent` (the only intent today), the FAA lookup index, the B9 scrub, B6 overrides.
- **Scope:** Verify Archive (returns counts and the list of changed or missing files), Find Photo (original name in, current location and presence out), Preview Organize (dry run, returns counts and the report file). Each returns typed output another action can consume, and result text is localized.
- **Finder Quick Action, folder (accepted 2026-11-30):** right-click a folder, "Preview Organize in Chronoframe" opens the app with that folder staged as the source and the preview running. It copies nothing from Finder.
- **Finder Quick Action, files (accepted 2026-12-01, owner idea):** right-click one or more photos or videos, "File in Chronoframe Archive" copies them into their dated place in the default destination. It is a verified copy through the same engine, lock, receipt and free limit as a run, so it appears in History and can be undone; the original stays where it is. It completes from Finder only when every item has a certain date, no conflicting-date warning and no name collision, and then posts a notification with Reveal and Undo. Otherwise it opens the app's preview with the items staged. Companions and RAW+JPEG partners in the same folder travel with the selected file. With no default destination set, it opens Setup.
- **Out:** any intent that deletes, deduplicates or purchases; any intent that copies without the app's lock, receipt and free-limit path; background scheduling.
- **Open questions:** whether a clock-correction intent is useful without the preview, or should be left out; how a sandboxed Finder extension receives access to the selected files and the bookmarked destination.
- **Invariants to tag:** Guardian scrub read-only (23); source read-only; App Intents never purchase (existing guard).

### B13 — Reviewer sample library (built on `claude/press-kit-library-b3ddbc`; planned as `feature/press-kit`)
- **Status:** accepted as 2.1 scope 2026-12-01. Built 2026-12-10 on `claude/press-kit-library-b3ddbc`: `ChronoframeSampleLibraryTool` (`generate`, `damage`, `restore`) and `docs/REVIEWER_SAMPLE_LIBRARY.md`. It is a Swift tool rather than the owner's Python builder because that builder needs Pillow from PyPI. In-app walkthrough steps for #316, #317 and #318 still need an owner check.
- **Job:** a writer with no messy archive to hand sees every 2.1 capability in a few minutes.
- **Scope:** a script that generates a small folder from synthetic, license-free images: exact and near duplicates, a RAW+JPEG pair, an `.xmp` and an `.aae` companion, a batch with a wrong camera clock, a Takeout-style JSON pair, and a conflicting-date file. A second step changes one byte in one organized file so Verify has something to find. A one-page walkthrough lists the steps and what each shows.
- **Out:** real photographs, anything bundled in the app, any network download at run time.
- **Reuses:** existing test fixture builders where they already produce these shapes.

### B14 — Technical post and press page (`feature/press-kit`)
- **Status:** accepted as 2.1 scope 2026-12-01. Documentation and site work; no app code.
- **Scope:** one post explaining receipts, verified copies, undo and the scrub, written from `docs/SAFETY_AND_RECOVERY.md` and `docs/TECHNICAL.md`; a press page with the one-sentence story, screenshots, pricing, the sample library link and contact.
- **Out:** claims not backed by a tagged invariant test; competitor comparisons beyond the hand-checked compare page.
