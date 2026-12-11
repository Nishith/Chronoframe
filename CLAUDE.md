# CLAUDE.md

This file provides guidance to Claude Code (claude.ai/code) when working with code in this repository.

> `AGENTS.md` is the authoritative project-memory document — safety invariants, detailed architecture, CI notes, and packaging details all live there. This file focuses on commands and orientation for Claude Code.

## Commands

All commands run from the repo root unless noted.

### SwiftPM tests (authoritative unit-test lane)

CI uses fresh-process XCTest shards because a hosted Swift 6 runner (Swift 6.0.3 on the retired macos-14 image) could stop advancing in one long-lived test process. Use the same lane for final validation:

```bash
/bin/zsh -lc "HOME=$PWD/.tmp/home XDG_CACHE_HOME=$PWD/.tmp/home/Library/Caches CLANG_MODULE_CACHE_PATH=$PWD/.tmp/modulecache SWIFTPM_MODULECACHE_OVERRIDE=$PWD/.tmp/modulecache script/run_swift_test_suites.sh"
```

Use a direct SwiftPM run with the same local home and module cache while iterating:

```bash
/bin/zsh -lc "HOME=$PWD/.tmp/home XDG_CACHE_HOME=$PWD/.tmp/home/Library/Caches CLANG_MODULE_CACHE_PATH=$PWD/.tmp/modulecache SWIFTPM_MODULECACHE_OVERRIDE=$PWD/.tmp/modulecache swift test --package-path ui"
```

Run a single test class or method with `--filter`:

```bash
/bin/zsh -lc "HOME=$PWD/.tmp/home ... swift test --package-path ui --filter ChronoframeCoreTransferExecutorBehaviorTests"
/bin/zsh -lc "HOME=$PWD/.tmp/home ... swift test --package-path ui --filter ChronoframeCoreTransferExecutorBehaviorTests/testAtomicCopyVerification"
```

### Coverage gate

```bash
script/swift_meaningful_coverage.sh
```

This enforces 95%+ on deterministic domain logic only (planning, hashing, executors, receipt writers, user-facing formatting). Raw SwiftPM aggregate coverage (~62%) is misleading because SwiftUI view bodies are counted but not unit-tested. Don't claim project-wide coverage above 95% unless the metric scope is clear.

### Safety invariant check

```bash
script/check_agents_invariants_have_tests.sh
```

Every bullet under `## Safety Invariants` in `AGENTS.md` must have at least one test tagged `// AGENTS-INVARIANT: N`. Run this after touching executor, revert, or deduplication code.

### App-layer test guard

```bash
script/check_app_layer_changes_have_tests.sh [BASE_REF]   # BASE_REF defaults to origin/main, then main
```

Fails if a branch diff touches App-layer source (`ChronoframeApp/**` or `ChronoframeAppCore/Stores/**`) without changing any test. This layer (views, view-models, coordinators, stores) is where bugs slip past the coverage gate, which only meaningfully reaches `ChronoframeCore`. Add or update a test for App-layer behavior changes. For genuinely test-free edits (pure copy, styling, asset, comment), put `[skip-app-test-check]` in a commit message and say why. Runs in CI on pull requests; Core-only changes are out of scope.

### Build and run the app

```bash
script/build_and_run.sh          # build then launch
cd ui && ./build.sh              # build only
open ui/build/Chronoframe.app    # launch the already-built app
```

### Xcode build (required for CodeQL; keep in sync with SwiftPM)

```bash
xcodebuild -project ui/Chronoframe.xcodeproj -scheme Chronoframe -configuration Debug \
  -derivedDataPath .tmp/ChronoframeDerivedData \
  -destination "generic/platform=macOS" CODE_SIGNING_ALLOWED=NO build
```

### CLI

```bash
swift run --package-path ui ChronoframeCLI --source ~/Photos/Unsorted --dest ~/Photos/Organized --dry-run
swift run --package-path ui ChronoframeCLI --revert ~/Photos/Organized/.organize_logs/audit_receipt_*.json
```

### Icon regeneration

The app icon's source of truth is the committed 1024px master, `ui/Resources/Assets.xcassets/AppIcon.appiconset/icon_512x512@2x.png`. It is raster artwork, not generated from code. To regenerate every smaller size from it:

```bash
swift ui/Tools/RestoreIconAlpha.swift <master-1024.png> <output-dir>
```

That tool also repairs artwork that arrives flattened onto white — a past export lost the squircle's transparent corners, which macOS 14 and 15 draw as a white tile around the icon. It refuses artwork whose corners are already transparent, so it is safe to re-run.

`ChronoframeIconTool` renders a **retired** hexagon design, not the shipping icon, and regenerating the catalog from it would revert the app icon. It refuses to write into `AppIcon.appiconset` for that reason. It remains the starting point if the icon is ever moved back into code.

### Bundle validation

```bash
swift run --package-path ui ChronoframePackagingTool ui/build/Chronoframe.app
```

### Pre-commit

```bash
git diff --check
```

## Architecture

Chronoframe is Swift-only. The old Python backend has been retired.

```
ui/Sources/
  ChronoframeCore/       Pure domain engine — no AppKit/SwiftUI deps
  ChronoframeAppCore/    Stores, services, and the OrganizerEngine protocol
  ChronoframeApp/        SwiftUI views and app entry point
  ChronoframeCLIKit/     CLI parser and runners (shares ChronoframeCore)
  ChronoframeCLI/        CLI executable entry point
  ChronoframePackaging/  App bundle validation helpers (+ ChronoframePackagingTool)
  ChronoframeIconTool/   Procedural renderer for the retired hexagon icon (local-only)
  ChronoframeVideoCalibrationTool/  Video-dedupe threshold calibration (local-only, not CI)
  ChronoframeNASProbeTool/          Real-share NAS qualification evidence (local-only, not CI)
  ChronoframeSampleLibraryTool/     Reviewer sample library generator (local-only; its tests run in CI)
```

### Layer boundaries

`ChronoframeCore` contains all the stateless domain algorithms: `MediaDiscovery`, `MediaDateResolver`, `DryRunPlanner`, `CopyPlanBuilder`, `TransferExecutor`, `RevertExecutor`, `ReorganizeExecutor`, `DeduplicateScanner`, `DeduplicationPlanner`, `DeduplicateExecutor`, `LibraryHealthScanner`, `MutationRecoveryCoordinator` and `DestinationOperationLock`. Also here: Watched Sources freshness (`WatchedSourceFreshness`, `FileSystemMonitor`, `WatchedSourceCheckpointDatabase`), Photos export planning (`PhotosExportPlanner`), and the NAS classifier and remote copy policy (`NASAssessmentScanner`, `NASVolumeClassifier`, `NASRemoteCopyPolicy`, `NASCopyDestinationQualifier`). Library Guardian's engine also lives here: `GuardianLibraryProbe` (I/O collector) → `GuardianIntegrityClassifier` (pure) → `GuardianManifestUpdater`, plus `GuardianMirrorPlanner`/`GuardianMirrorExecutor`, `GuardianRestorePlanner`/`GuardianRestoreExecutor`, the `GuardianManifestStore` (SQLite), and `GuardianMultiRootLock`. It has no AppKit dependency and is tested entirely with SwiftPM unit tests.

`ChronoframeAppCore` wraps the core in `@MainActor` stores (`RunSessionStore`, `SetupStore`, `HistoryStore`, `PreviewReviewStore`, `DeduplicateSessionStore`, `WatchedSourcesStore`, `PhotosImportStore`, `NASWorkspaceStore`, `GuardianStore`, etc.) and defines the `OrganizerEngine` protocol. `SwiftOrganizerEngine` is the concrete implementation; `MockOrganizerEngine` (in `Tests/`) is the test double. The `GuardianEngine` protocol (`SwiftGuardianEngine` concrete) follows the same pattern, with `GuardianBookmarkResolving`/`GuardianNotifying` seams the App target implements. Library Guardian ships behind the disabled `GuardianCapability.isEnabled` flag until its UI lands; the NAS Library workspace is likewise off in release builds (`NASCapability.isEnabled`; DEBUG with `CHRONOFRAME_ENABLE_NAS=1`), while the remote copy policy is always active.

`ChronoframeApp` contains the SwiftUI views. `AppState` is the root `@MainActor ObservableObject` that holds all stores and wires coordinator objects (`SetupCoordinator`, `RunCoordinator`, `HistoryCoordinator`) which encapsulate multi-step flows and navigate between views.

### On-disk artifacts (all inside the destination folder)

| Path | Purpose |
|------|---------|
| `.organize_cache.db` | SQLite: `FileCache`, `CopyJobs`, `DedupeFeatures`, `DedupeVideoFeatures`, `ReviewOverrides`, `ReviewOverrideBatches`, `ReviewOverrideBatchItems` |
| `.organize_logs/audit_receipt_*.json` | Organize transfer receipt (used by revert) |
| `.organize_logs/dedupe_audit_receipt_*.json` | Deduplicate receipt |
| `.organize_logs/dedupe_audit_receipt_*.json.spool` | Versioned append-only dedupe recovery journal, retained when needed |
| `.organize_logs/reorganize_audit_receipt_*.json` | Reorganize receipt |
| `.organize_logs/.chronoframe-operation.lock` | Cross-process destination mutation lock and diagnostics |
| `.organize_logs/dry_run_report_*.csv` | Dry-run plan export |
| `.organize_logs/preview_review_*.jsonl` | Review tab data |
| `.organize_logs/run_outcome_*.json` | Copy Summary: one outcome per file found, bound to the receipt (INV-30) |
| `.organize_log.txt` | Plain run log |

Library Guardian state lives **outside** the protected library, under Application Support keyed by library identity — `guardian/<libraryID>/manifest.db` (trusted-digest manifest), `guardian_mirror_receipt_*.json` / `guardian_restore_receipt_*.json` (+ journals), `schedule.json` (next-run / last-attempted / last-succeeded), `verify_schedule.json` (Verify's own schedule, so it never overwrites the hidden Guardian workspace's), and `verify_changes.json` (Verify's change log: when each changed or missing file was first found). The mirror is a separate writable volume holding the bit-for-bit second copy. Restore is the only Guardian surface that writes the library; a scrub is read-only and a mirror pass writes only the mirror. See `docs/SAFETY_AND_RECOVERY.md` for the trust model and crash-recovery states.

NAS assessment state also lives **outside** the assessed library, under Application Support `nas/` (`libraries.json`, `libraries/<uuid>/assessment.db`, `leases/`). Other app-side state: `dedupe_reviews/*.json` (saved review state, never execution authority), `dedupe_folder_rules/*.json` (protected folders per dedupe root, INV-35 working id: an unreadable list or a missing protected folder blocks every Deduplicate removal, and `NativeDeduplicateEngine.commit` refuses a plan that contains a protected path), `watched_sources.db`, `photos_import_staging/<uuid>/`, and `lookup/index.db` (file-name index for History's Find a Photo; a cache rebuilt from Copy Summary records and receipts).

## Critical notes

**SwiftPM ↔ Xcode project sync.** Both sides discover most files automatically now, so adding a source file usually needs no project edits at all:

| What you're adding | What to edit |
|---|---|
| A Swift file under `ui/Sources/` (any target) | **Nothing.** No target in `ui/Package.swift` uses an explicit `sources:` list, so SwiftPM auto-discovers; and `ui/Chronoframe.xcodeproj` is `objectVersion = 70` with a `PBXFileSystemSynchronizedRootGroup` for `ChronoframeApp`, `ChronoframeAppCore`, and `ChronoframeCore`, so Xcode picks the file up from disk. |
| A Swift test file under `ui/Tests/…` | **Nothing.** All four are SwiftPM test targets declared with a `path:` and no `sources:` list, so `swift test` discovers them. |
| A Swift file under **`ui/Xcode/UITests/`** | **`ui/Chronoframe.xcodeproj/project.pbxproj`.** `script/check_uitest_membership.sh` fails CI if you forget. See below. |
| A new SwiftPM target, or changed target settings (dependencies, resources, linker flags) | **`ui/Package.swift`.** |

**The UI-test gap is the one real trap.** `ui/Xcode/UITests/` is not a SwiftPM target, so `swift test` never sees it, and Xcode compiles only what `project.pbxproj` references — an unregistered UI-test file would be silently never built or run while every other CI lane passed. `script/check_uitest_membership.sh` closes that: it resolves the `ChronoframeUITests` target's own Sources build phase, follows each build file through its `fileRef` to a path, and fails if a file on disk is not compiled by that target (or if the target references a file that no longer exists).

`ui/Tests/ChronoframeAppTests/` files are also individually referenced in `project.pbxproj`, but that is vestigial: the shared scheme's only `TestableReference` is `ChronoframeUITests.xctest`, so CI's Xcode lane does not run that target at all — SwiftPM does. Adding a new file there to the project is optional and changes nothing in CI.

Do not hand-edit `project.pbxproj` to add app or library sources — the synchronized groups already cover them, and inventing UUIDs risks corrupting the project.

**Safety invariants.** Before weakening any invariant (source read-only, no overwrites, Trash-only delete, receipt-before-mutation, revert hash-checks), confirm it's an explicit product change. Invariants carry permanent `INV-NN` ids in `AGENTS.md`; add `// AGENTS-INVARIANT: N` (the number from the id) to at least one test covering it and re-run `script/check_agents_invariants_have_tests.sh`. Never renumber or reuse an id.

**Lock and recovery lifecycle.** Every destination-changing surface must acquire `DestinationOperationLock` and hold its lease through prompts, execution, receipt finalization, and recovery. Use `MutationRecoveryCoordinator` for pending-state reconciliation. Never infer that an inaccessible path is missing, and never delete pending receipts, journals, or quarantine paths as generic cleanup.

**Dedupe plan integrity.** `DeduplicationPlanner.plan` is the single source of truth for the commit footer and executor. Plans derive from immutable scan snapshots, and every mutation target requires an expected identity. Preserve Keep-wins pair/sidecar behavior, quarantine plus `O_NOFOLLOW` verification, and unit rollback.

**User-facing error text.** Use `UserFacingErrorMessage.swift` to format technical errors. Keep wording plain, specific, and reassuring. When a run fails, copy must note that originals were untouched. Never surface raw `NSError`, POSIX codes, SQLite messages, or Swift decoding language directly in the UI.

**UI language.** Chronoframe uses a restrained, work-focused "Meridian" visual language — native controls, no decorative gradients or orb backgrounds, no instructional text describing obvious UI mechanics. The amber waypoint dot is the brand motif.

**Localization.** German ships in both `Localizable.xcstrings` (App) and `LocalizableCore.xcstrings` (Core, via `CoreL10n.text`). SwiftUI literals localize automatically but plain `String` values, interpolated sentences and AppKit controls do not: look up a template with `%@` first (`AppLocalization.format`) and fill it in afterwards, never look up an interpolated sentence. Check changes with:

```bash
xcodebuild -project ui/Chronoframe.xcodeproj -scheme Chronoframe -configuration Debug -derivedDataPath .tmp/ChronoframeDerivedData -destination "platform=macOS,arch=arm64" CODE_SIGNING_ALLOWED=NO SWIFT_EMIT_LOC_STRINGS=YES build
python3 script/check_german_localization.py --baseline-ref origin/main --stringsdata-directory .tmp/ChronoframeDerivedData/Build/Intermediates.noindex/Chronoframe.build/Debug/ChronoframeApp.build/Objects-normal/arm64
```

Baseline catalog keys must be preserved (the script fails if one disappears), so retire a key by leaving it in place.

**CI toolchain gap.** CI selects the newest installed Xcode that ships Swift 6 on `macos-15` (Swift 6.1.2 as of December 2026; the job log prints the choice); local toolchains are newer and more lenient. Actor-isolation errors (for example reading `@MainActor` view properties in an `XCTAssert` autoclosure of a non-isolated `XCTestCase`) can pass locally and fail in CI: mark such test classes `@MainActor`. Guard cross-module imports with `#if canImport(...)` so the single-target Xcode build compiles, and use the `Motion` helpers instead of raw `withAnimation` (`script/check_no_raw_animations.sh`).

**CI guards.** `script/check_*.sh` run in CI and are cheap to run locally: invariant tags, raw animations, Photos import read-only, Guardian restore verification, authorizer has no default, no `await` inside `XCTAssert`, App Intents never purchase, recovery goes through the helper, UI-test membership, MAS build lane, StoreKit config matches policy, test dirs are targets, detail views set a navigation title, and app-layer changes have tests.

## Change discipline

**Surgical changes in safety-critical code.** When editing executor, revert, or deduplication code, every changed line must trace directly to the request. Don't opportunistically tighten error handling, rename variables, or clean up adjacent logic in the same change. Safety-critical diffs are audited, and noise obscures what actually changed. If you notice something worth fixing nearby, flag it — don't fold it in.

**Goal-driven execution for invariant work.** For any change that touches a safety invariant's behavior, the definition of done is not "code matches the description" — it's "the invariant script passes with a new or updated tagged test." Concretely:

```
1. Identify which AGENTS-INVARIANT number(s) apply
2. Write or update a test tagged // AGENTS-INVARIANT: N that fails before your fix
3. Make the change
4. Confirm script/check_agents_invariants_have_tests.sh passes
```

For bug fixes generally: write a test that reproduces the failure first, then fix it.

## Work tracking

Pending work lives as issues in the private `Nishith/chronoframe-planning` repository, not in files here (see **Work Tracking** in `AGENTS.md`). Run `script/backlog_snapshot.sh` at the start of a session and after compaction; it writes the active issue and the open backlog to `.tmp/BACKLOG.md`. In a cloud session, attach `Nishith/chronoframe-planning` first, otherwise the script reports that it could not read the tracker. Keep the issue body's checklist and `State` section current; do not add status tables or remaining-work lists. The one exception is a plan run under `docs/plan/next-half/ORCHESTRATOR_KICKOFF.md`, which keeps its `<PLAN_DIR>/PROGRESS.md` as a working log until `chronoframe-planning#63` is decided.

## Ignore these paths

`.claude/worktrees/`, `.codex/environments/environment.toml`, `.tmp/`, `ui/.build/`, `ui/build/`, `htmlcov/`
