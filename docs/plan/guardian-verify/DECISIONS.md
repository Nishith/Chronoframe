# Verify my archive (B9) — decisions

Status: **plan approved 2026-12-02.** Base `origin/main` at d3ad03fe. "Approved" marks the owner's answers of 2026-12-02; "orchestrator" marks choices made by the tie-break rule, for the owner to review.

Prefix `GVF`. Runtime decisions are appended as `D-GVF-1NN`.

## Tie-break rule for new gaps
Keep every invariant (INV-23 and the new INV-33 above all); never edit an existing `Guardian*.swift` engine file in Core; fewest changed lines; copy the named reference pattern (`GuardianStore`, `NASCapability`, `SwiftGuardianEngine`); fail closed (report "couldn't check" rather than infer). Log as `D-GVF-1NN`.

## Owner answers, approved 2026-12-02
- **D-GVF-01 Gate (approved).** A new `GuardianVerifyCapability`, **on in release** (owner chose "new flag, on in release" over the recommended "off in release"). A DEBUG-only `isEnabledOverride` lets tests hide it. `GuardianCapability` stays `false`; no existing capability value changes. Consequence: the Verify workspace is visible in the release build as soon as this branch merges, so the owner rows in `EVIDENCE_LEDGER.md` should be run before merge, not after.
- **D-GVF-02 Navigation (approved).** Its own sidebar item, "Verify", directly after Deduplicate. The hidden Guardian item is untouched and unreachable.
- **D-GVF-03 Baseline (approved).** One user action, "Start Tracking This Folder as It Is Today": files whose current identity equals a completed Organize receipt entry are trusted with `verifiedTransfer` provenance (`seedTrusted`); the remaining eligible files are trusted as today's state (`accept`, `userAccepted`). Only after a complete scan; only files with no trusted or pending-review baseline (C-02, INV-33). The copy says it records today's state and proves nothing about earlier damage.
- **D-GVF-04 Findings (approved).** "Mark as Expected…" with a confirmation: a changed file's current bytes become its record (`accept`), a missing file stops being expected (`acknowledgeDeletions`). Only changed and missing rows can be selected. Copy tells the user to restore from their backup; Chronoframe never offers restore.
- **D-GVF-09 Schedule (approved).** In-app only, off by default, every week or every month, one catch-up check on launch (`GuardianScheduler`), a notification only when something changed or went missing. Its own preference keys (`verifyAutoCheckEnabled`, `verifyCheckIntervalSeconds`); the hidden Guardian preferences are untouched.
- **D-GVF-10 Invariant (approved).** New INV-33 (C-09), with a CI guard script (C-10). INV-30 stays reserved for find-and-account; ids are never renumbered.
- **D-GVF-11 Pricing (approved).** Free for everyone. Verify never reads or writes entitlement state, never counts against the free limit, and no StoreKit or purchase code is touched.
- **D-GVF-06 Folders (approved).** One folder at a time with its own picker (bookmark key `verify.library`), starting at the Organize destination. Each folder keeps its record when the user switches. Identity reuses `AppState.guardianLibraryIdentity(for:)`, so Verify and the hidden Guardian share one manifest per folder path.

## Orchestrator choices (settled in Phase 0, for owner review)
- **D-GVF-05 find-and-account records are not read.** FAA is not merged; its `run_outcome_*.json` records derive from the same receipts. Verify reads completed `audit_receipt_*.json` only, so it behaves the same with or without FAA. A later plan may read FAA records for Photos asset identifiers; nothing here depends on it.
- **D-GVF-07 "Change found" date lives in a change log beside the manifest.** `verify_changes.json` in the folder's Guardian state directory (Application Support), written with `ReceiptDurability.durablyWrite`. The manifest schema (`GuardianManifestStore`, schema 1) is not changed. An unreadable change log is treated as empty: the worst case is a later "found" date, never a lost finding (the finding itself comes from the manifest).
- **D-GVF-08 No lock on the checked folder.** Matching `docs/SAFETY_AND_RECOVERY.md` ("Guardian scrub: no library lock"): acquiring `DestinationOperationLock` would write into `.organize_logs` of a folder Verify promises not to write. A copy running into the same folder at the same time shows up as new files or "changed while being checked", never as damage. Verify's state writes happen only under Application Support; the engine refuses if that state directory is inside the checked folder.
- **D-GVF-12 CSV format.** English header and status tokens (stable for scripts and Shortcuts in B12), paths relative to the folder, ISO 8601 UTC dates, formula prefixes neutralised. The file is saved where the user chooses, never inside the checked folder.
- **D-GVF-13 Partial scans never change trust.** Tracking (both receipt seeding and "as it is today") is refused after an incomplete scan, following INV-23's "partial scans never change trust". The user is told which situation it is and that nothing changed.
- **D-GVF-14 Change detail keeps corrupt vs modified.** Both are "changed" in counts and CSV `status`; the row detail and CSV `detail` column keep the classifier's distinction ("content changed, date unchanged" reads as silent damage).

## Runtime decisions
