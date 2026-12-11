# Protected folders, then keeper preference — contracts

Status: **plan approved 2026-12-06.** Nothing in this folder has been built or run. Line references are from `feature/find-and-account` at 58f4f350 (the code PR #315 lands); the dedupe files named here are not touched by that branch, but WP-00 re-checks every quoted declaration against `main` after #315.

Plan prefix `PRF`. Read `docs/plan/next-half/AGENT_RULES.md` first. Card B7 in `docs/plan/next-half/README.md` is the scope; this plan narrows or extends it only where `DECISIONS.md` says so. UI words: "copy", "preview", "undo", "Trash", never "delete from disk" or "safe to delete" (`docs/plan/clear-path/CONTRACTS.md` C-01). Internal identifiers keep `delete`/`Delete` because the shipped decision enum and Keep/Delete controls use them.

**Two stages.** Stage 1 (protected folders, WP-01 to WP-07, G1, G2) ships first. Stage 2 (keeper preference, WP-08 to WP-11, G3) is gated: it does not start until the owner opens `D-PRF-GATE` (see `BLOCKED.md` B-1). The contracts for each stage are marked.

**Invariant id.** The new invariant is called **INV-PRF-A**. `script/check_agents_invariants_have_tests.sh` accepts only numeric ids and `// AGENTS-INVARIANT: NN` tags, so the built branch uses the working id **35** (33 is claimed by `feature/guardian-verify`, C-09 there; 34 is left free for `batch-clock`). The owner assigns the final number at merge; nobody renumbers during the build (C-10 "Working id").

## Facts this design rests on (read 2026-12-06)

- **One plan source.** `DeduplicationPlanner.plan(decisions:clusters:configuration:snapshot:fanoutProtectedPaths:)` (`DeduplicationPlanner.swift:33`) is called from 6 production sites: `DeduplicateSessionStore.swift:170` (`currentDeletionPlan`), `:205` (`reviewedDeletionPlan`), `:894` (lane summaries), `FreeDedupeBatchPlanner.swift:28` and `:78`, and `DeduplicateScanner.swift:550` (the scan-time `defaultPlan`). Two more production sites reach the planner's preview entry points: `DeduplicateSessionStore.swift:926` (`DeduplicationPlanner.suggestedDecisions`) and `:941` (`DeduplicationPlanner.automaticDecisions`). All eight already receive a `DeduplicateConfiguration`. 69 test call sites call `plan(` with an explicit configuration.
- **The executor trusts the plan.** `DeduplicateExecutor.commit(plan:destinationRoot:additionalSourceRoots:hardDelete:runID:)` (`DeduplicateExecutor.swift:54`) records and trashes exactly `plan.items`. `SwiftDeduplicateEngine.commit(plan:configuration:)` (`DeduplicateEngine.swift`, the method holding the lease, the authorizer call at about `:203` and the `executor.commit` call at about `:230`) is the only production caller. The store passes `lastScanConfiguration ?? configuration` (`DeduplicateSessionStore.swift:300`).
- **Steps of the planner.** (1) effective decision per member, (2) pair Keep-wins, (3) group rail with INV-32 `railProtectedPaths`, (4) direct deletes, (5) pair fan-out with `fanoutProtectedPaths`, edited-variant and `pairKeepOverrides` skips, (6) sidecar fan-out requiring every owner deleted, then the INV-31 footer count. A cluster's automatic selection is `isAutomaticCommitEligible(cluster)` (high confidence; never non-exact video) and keeps only `cluster.suggestedKeeperIDs.prefix(1)`.
- **Pairs and sidecars never span directories.** `DeduplicatePairDetector` matches a pair inside one parent directory (`:110`, `:120`); sidecars and edited variants are matched by directory plus stem (`:163–178`, `:196–227`). So a subfolder prefix protects a whole unit by construction. The "unit that contains a protected path" rule is a second layer, proved with hand-built candidates that do span directories.
- **Scanner paths are standardized, not symlink-resolved** (`DeduplicateScanner.swift:77, :387, :583`), and traversal never follows links (INV-15). Candidate paths are lexically the scan root plus descendants.
- **Keeper selection is in the clusterer.** `DuplicateClusterer.suggestKeeperIDs` / `isPreferredKeeper` (`DuplicateClusterer.swift:190–242`): quality, sharpness, size, pixel area, face, eyes, smile, `isRaw`, then "has a RAW/MOV partner" (INV-14), then path. Videos use `isPreferredVideoKeeper` (`:244`): `folderPriority` first, then area, data rate, metadata completeness, path. `folderPriority` is built only from `destinationPath` (0) and `additionalSources[].priority` (`DeduplicateScanner.swift:386–391`); no UI sets `additionalSources` today (only `DeduplicateEngine.swift:236` reads it). Exact clusters call `suggestKeeperIDs` at `DuplicateClusterer.swift:168`; perceptual video at `VideoPerceptualMatcher.swift:321`.
- **Configuration is built in three places** by `PreferencesStore.makeDeduplicateConfiguration(destinationPath:)` (`PreferencesStore.swift:234`): `AppState.swift:854` (scan), `:868` (commit), `DeduplicateView.swift:1062` (resume check), plus `UITestAppStateFactory.swift:301`.
- **Saved review** (INV-29): `DeduplicateReviewKeys.folderKey(for:)` is the SHA-256 of the standardized root path (`DeduplicateReviewSnapshot.swift:99`); `reviewFingerprint` (`:105`) lists every `DeduplicateConfiguration` field except `workerCount` by hand, so a new field changes it only if added there.
- **Footer precedent.** INV-31's "edited versions kept" count is `DeduplicationPlan.editedVariantsKeptCount`, rendered at `DeduplicateView.swift:524` and in `DeduplicateEditedVersionsFooterTests`.
- **Decision controls.** `ClusterDetailPane.decisionControls` (`:600`) and the row context menu (`:659–660`) call `DeduplicateSessionStore.setDecision`; bulk actions are `keepAllInCluster`, `deleteAllInCluster` (INV-31 pattern at `:559`), `acceptSuggestions*`.
- **App-side state precedent.** `DeduplicateReviewFileSnapshotStore` keeps review state in Application Support, with a private temporary directory under XCTest (`DeduplicateReviewSnapshotStore.swift:27–35`).

---

## STAGE 1 — Protected folders

## C-01 Protection model — `ui/Sources/ChronoframeCore/DeduplicationProtection.swift` (WP-01, new, Core)

```swift
public struct DeduplicationProtection: Sendable, Equatable {
    public static let none: DeduplicationProtection
    /// Absolute folder paths exactly as given. Matching is on the comparison key below.
    public let folders: [String]
    /// True when any entry is empty or not absolute: such a list cannot be interpreted, so it
    /// protects every path (fail closed). Production never builds one (C-05).
    public let protectsEverything: Bool
    public init(folders: [String])
    public var isEmpty: Bool { get }                       // no folders and not protectsEverything
    public func contains(_ path: String) -> Bool           // path is a protected folder or lies inside one
    public static func comparisonKey(_ path: String) -> String
}
```

`comparisonKey`: standardize with `URL(fileURLWithPath:).standardizedFileURL.path` (resolves `.` and `..` lexically, drops a trailing slash), then `precomposedStringWithCanonicalMapping` (NFC), then `lowercased()`. It never touches the filesystem and never resolves links. `contains(path)`: `protectsEverything`, or for some folder key `f`, `key == f || key.hasPrefix(f + "/")`. The `"/"` is the component boundary, so `/lib/Album` does not protect `/lib/Album2`. Case-folding is deliberate even on case-sensitive volumes: protecting `Album` also protects `album` (over-protection fails closed). Keys are computed once in `init`.

```swift
extension DeduplicateConfiguration {            // DeduplicateModels.swift
    public var protectedFolders: [String]        // new stored field, default []
    public var protection: DeduplicationProtection { get }   // DeduplicationProtection(folders: protectedFolders)
}
```

`DeduplicateConfiguration.init` gains `protectedFolders: [String] = []` as its **last** parameter, so no existing call site changes. `reviewFingerprint` is **not** changed: protection never alters what a scan finds, so changing it must not raise the restored-review "settings changed" banner (D-PRF-17). `protectedFolders` is not read by the scanner except through the planner call at `DeduplicateScanner.swift:550`.

## C-02 Planner rules — `DeduplicationPlanner.swift` (WP-02, **safety-critical**)

Let `protection = configuration.protection`. Every path test is `protection.contains(path)`. Steps keep their numbers; only the listed lines change.

**Step 0 (new): forced Keep set.** `forcedKeep` is every cluster member `m` for which any of these holds:
1. `protection.contains(m.path)`;
2. `m.pairedPath` is non-nil, the pair kind is enabled (`pairKindEnabled`), and `protection.contains(m.pairedPath)` (a unit that contains a protected path);
3. any `m.sidecarPaths` entry is protected, or any `snapshot.sidecarOwners[sidecar]` set that contains `m.path` belongs to a protected sidecar (defensive: sidecars sit beside their owner today).
`protectedKept` (a `Set<String>`) collects each `forcedKeep` member whose decision *without* protection would have been Delete (explicit Delete, or automatic Delete). It feeds `DeduplicationPlan.protectedKeptCount`.

**Step 1.** A `forcedKeep` member gets `decision = .keep`, a new `DecisionSource.protected`. Other members: the existing rule, except the **protected-keeper rule** below. `Effective.source` is only read for the existing branches, so `.protected` needs no other change.

**Protected-keeper rule (owner answer D-PRF-03).** For a cluster with `cluster.kind == .exactDuplicate`, `isAutomaticCommitEligible(cluster)` true, and at least one member with `protection.contains(path)` ("a protected keeper"): an unprotected member with **no explicit decision**, that is not `isProtectedEditedVariant`, is automatically **Delete** (the protected members are the keepers; `suggestedKeeperIDs` is ignored for this cluster), with one carve-out: if the member has a `pairedPath` whose pair kind is enabled and **no** protected member of the cluster has an enabled-kind `pairedPath`, the member stays Keep (default). Reason: the copy that owns a RAW or Live Photo partner is kept so a pair is never split to favor a lone protected copy (INV-14). A near-duplicate or non-eligible cluster is never changed by this rule (INV-06): its protected members are forced Keep and every other member keeps today's default.

**Step 2** unchanged: Keep wins propagates a forced Keep to a cluster-member partner.

**Step 3** unchanged: the group rail runs on `effective`, so a group with a protected member is never all-Delete.

**Step 4.** Adds `guard !protection.contains(member.path) else { continue }` ahead of building the item (belt and braces; `forcedKeep` members are already Keep).

**Step 5.** Adds, before any other skip: `if protection.contains(partner) { protectedKept.insert(partner); continue }`. A partner outside every cluster has no `effective` entry, so this check is what protects it.

**Step 6.** Adds `guard !protection.contains(sidecar) else { continue }`. Because every owner must be in `planItems` and a forced-Keep owner never is, a sidecar shared with a protected owner survives without a second rule.

**Final sweep.** After step 6, `planItems = removingProtectedUnits(planItems, protection)` (internal static, tested through `@testable`): remove every item whose path is protected; then remove every item sharing a removed item's `mutationUnitID`, and every sidecar item whose `sidecarOwnerPaths` contains a removed path; repeat until nothing changes. By construction this removes nothing; it is the tripwire that makes "never a mutation target" hold even if a later edit adds a route. It does not touch `protectedKept`.

**Result.** `DeduplicationPlan(items:editedVariantsKeptCount:protectedKeptCount: protectedKept.count)`.

**`suggestedDecisions(for:configuration:hardDelete:)`** and **`automaticDecisions`** apply the same forced Keep and protected-keeper rule through one private helper (`protectedKeeperDeletes(in:configuration:) -> Set<String>`), so the preview a person accepts equals what `plan` computes. `suggestedDecisions` never returns Delete for a path in `forcedKeep`. With `protectedFolders == []` every function returns exactly what it returned before (C-02 test `testEmptyProtectionLeavesEveryPlanUnchanged`, plus every existing planner test unchanged).

**Not changed:** the executor, the scanner's clustering, the confidence scorer, `FreeDedupeBatchPlanner` (it calls `plan`, which now protects; a pin test proves it, C-04).

## C-03 `DeduplicationPlan` — `DeduplicateModels.swift` (WP-01)

`public let protectedKeptCount: Int`, default 0, added after `editedVariantsKeptCount` in `init(items:editedVariantsKeptCount:protectedKeptCount:)`. It is the number of distinct paths the plan kept only because of protection (including a unit member kept because its partner is protected). It is a display count; it is never an input to the executor.

## C-04 Free batch — pin only (WP-02)

`FreeDedupeBatchPlanner` is not edited. `testFreeBatchNeverContainsAProtectedPath` builds a reviewed set with a protected member whose group has more deletions than the limit and asserts `batch.plan.items` and `batch.plan` contain no protected path.

## C-05 Folder rules store — AppCore (WP-03, new files)

`ui/Sources/ChronoframeAppCore/Services/DeduplicateFolderRules.swift` and `DeduplicateFolderRulesStore.swift`.

```swift
public struct DeduplicateFolderRules: Codable, Equatable, Sendable {
    public static let version = 1
    public var version: Int
    public var folderPath: String                 // standardized dedupe root when saved
    public var protectedRelativePaths: [String]   // "Albums/Best Of": no leading "/", no "." or ".." component, sorted
    public var preferredRelativePaths: [String]   // stage 2; decodeIfPresent, default []
    public var savedAt: Date
    public var isEmpty: Bool { get }              // both lists empty
}
public enum DeduplicateFolderRulesLoad: Equatable, Sendable { case none, loaded(DeduplicateFolderRules), unreadable }
public protocol DeduplicateFolderRulesStoring: Sendable {
    func load(folderPath: String) -> DeduplicateFolderRulesLoad
    func save(_ rules: DeduplicateFolderRules) throws       // an empty value removes the file
    func remove(folderPath: String)
}
public struct DeduplicateFolderRulesFileStore: DeduplicateFolderRulesStoring { public init(directory: URL = defaultDirectory()); public static func defaultDirectory() -> URL }
```

- File: `Application Support/Chronoframe/dedupe_folder_rules/<DeduplicateReviewKeys.folderKey(for: root)>.json`, sorted-key JSON, ISO-8601 dates, `Data.write(options: .atomic)`. Never inside the dedupe folder. `defaultDirectory()` returns a private temporary directory per call under XCTest, like `DeduplicateReviewFileSnapshotStore` (D-DDP-109).
- `load` returns `.none` only when no file exists; a file that exists and cannot be read, decoded, or has `version > 1` is `.unreadable` (never `.none`). That is the opposite of the review store on purpose (D-PRF-13).
- Stored paths are **relative to the root** so a renamed or remounted root still resolves.

```swift
public struct ResolvedDeduplicateFolderRules: Equatable, Sendable {
    public var protectedFolders: [String]       // absolute, standardized, existing
    public var preferredFolders: [String]       // stage 2
    public var problems: [DeduplicateFolderRulesProblem]
}
public enum DeduplicateFolderRulesProblem: Equatable, Sendable {
    case unreadable                              // the file exists but cannot be used
    case protectedFolderMissing(relativePath: String)
    case protectedFolderUnavailable(relativePath: String)   // presence .inaccessible
}
public enum DeduplicateFolderRulesResolver {
    public static func resolve(_ load: DeduplicateFolderRulesLoad, root: String, presence: FilesystemPresenceChecking = POSIXFilesystemPresenceChecker()) -> ResolvedDeduplicateFolderRules
}
```

`resolve`: `.none` → empty, no problems. `.unreadable` → empty lists and `[.unreadable]`. `.loaded` → each protected relative path is joined to the standardized root; presence `.exists` → included; `.missing` → `.protectedFolderMissing` (still **included** in `protectedFolders` so protection holds while the person decides); `.inaccessible` → `.protectedFolderUnavailable` (also included). `FilesystemPresenceChecking` is the shipped lstat primitive (`MutationRecoveryCoordinator.swift:4–26`); inaccessible is never read as missing (INV-30). Preferred folders are resolved the same way in stage 2 and never produce a blocking problem (a missing preferred folder is simply skipped).

Editing operations (pure functions on the value plus the root; validation reads the filesystem through the same presence checker and `lstat`):

```swift
public enum DeduplicateFolderRulesError: Error, Equatable, Sendable { case notAFolder, isALink, outsideRoot, isTheRoot, alreadyProtected }
public extension DeduplicateFolderRules {
    mutating func addProtectedFolder(_ candidate: URL, root: String, now: Date) throws
    mutating func removeProtectedFolder(relativePath: String, now: Date)
}
```

`addProtectedFolder` rules, in order: `candidate` must be a directory (`notAFolder`); it must not be a symbolic link by `lstat` (`isALink`, INV-15: Chronoframe never follows links to decide what to protect); standardized and compared by `comparisonKey` it must lie strictly inside `root` (`outsideRoot`) and not equal it (`isTheRoot`); if an existing entry already covers it, `alreadyProtected`; if it covers existing entries, those entries are replaced by it. The relative path keeps the candidate's own spelling and normalization form.

`PreferencesStore.makeDeduplicateConfiguration(destinationPath:folderRules:)` (`PreferencesStore.swift:234`) takes `folderRules: ResolvedDeduplicateFolderRules` with **no default value** (precedent: `check_authorizer_has_no_default.sh`), so each of the four call sites fails to compile until it passes rules. It sets `protectedFolders` (and in stage 2 `preferredFolders`).

## C-06 Session store — `DeduplicateSessionStore.swift` (WP-04, **safety-critical**)

New published state and methods (all `@MainActor`, like the store):

```swift
public struct DeduplicateProtectionBlock: Equatable, Sendable { public let problems: [DeduplicateFolderRulesProblem] }
@Published public private(set) var protectionBlock: DeduplicateProtectionBlock?   // non-nil ⇒ no removal plan, no commit
public func applyFolderRules(_ resolved: ResolvedDeduplicateFolderRules)          // called by AppState on every change and at scan start
public func isProtected(path: String) -> Bool
```

1. `applyFolderRules` sets `lastScanConfiguration?.protectedFolders = resolved.protectedFolders` (when a scan exists), sets `protectionBlock` to the problems (nil when none), then **reconciles**: every path in `decisions.byPath` that is protected and marked Delete becomes Keep (undo-registered like other bulk changes, one action named "Protect Folder"); `approvedClusterIDs` is left as is; a save is scheduled. Free-batch offer cache and lane summaries are invalidated.
2. While `protectionBlock != nil`: `currentDeletionPlan()`, `reviewedDeletionPlan()`, `freeBatchOffer`, `prepareReviewedCommitPlan`, `prepareFreeBatchCommitPlan` return an empty plan / nil, and `commitReviewed` returns without starting a commit (it sets `status` unchanged). Fail closed: an unreadable list, a missing folder or an unchecked folder removes the ability to trash anything, never the protection.
3. `public func isSuggestedKeeper(_ member: PhotoCandidate, in cluster: DuplicateCluster) -> Bool`: for an exact, automatically eligible cluster that has a protected member, true for the protected members; otherwise `cluster.suggestedKeeperIDs.prefix(1).contains(member.id)`. The review UI's star (`ClusterDetailPane.isSuggestedKeeper`, `:843`) calls it. `setDecision(.delete, forPath:)` for a protected path is a no-op (no undo entry, no save). `deleteAllInCluster` marks protected members Keep (same pattern as the INV-31 line at `:559`). `suggestedDecision(for:in:)` and `acceptSuggestions*` go through `DeduplicationPlanner.suggestedDecisions`, which C-02 already protects.
4. A protected-folder restore interplay (INV-29): a saved Delete on a path that is now protected is restored as a decision and immediately reconciled to Keep by item 1; restore never builds a plan.
5. `startScan(configuration:securityScope:)` is unchanged; the configuration it receives carries `protectedFolders`. `commitReviewed(configuration:securityScope:)` keeps `lastScanConfiguration ?? configuration`, which `applyFolderRules` keeps current.
6. A rules change while `status == .committing` is applied after the commit finishes and never alters the running commit; the engine guard (C-07) uses the configuration the commit started with.

## C-07 Engine guard — `DeduplicateEngine.swift` (WP-05, **safety-critical**)

In `SwiftDeduplicateEngine.commit(plan:configuration:)`, **before** the authorizer call, any reservation and the executor call: if any `plan.items[].path` satisfies `configuration.protection.contains`, finish the stream throwing `DeduplicateProtectionRefusal` (new, public, `Error`, `Equatable`; carries the offending count, never paths). No lock is taken for it, nothing is reserved, nothing is written. `UserFacingErrorMessage` formats it: "A file in a protected folder was in the removal list, so nothing was moved to the Trash. Your files are untouched." (`CoreL10n`). `DeduplicateExecutor.swift` is **not edited**.

## C-08 App wiring — `AppState.swift` (WP-06a)

`AppState` owns `deduplicateFolderRulesStore: DeduplicateFolderRulesStoring` (injectable, default file store) and a published `deduplicateFolderRules: ResolvedDeduplicateFolderRules`. `refreshDeduplicateFolderRules()` loads and resolves for `deduplicateDestinationPath`, publishes, and calls `deduplicateSessionStore.applyFolderRules`. It runs on appear, when the dedupe folder changes, after every add or remove, at the start of `startDeduplicateScan()` and of `commitDeduplicateDecisions()` (both then use the freshly resolved rules to build the configuration), and when the app becomes active. `startDeduplicateScan()` and `commitDeduplicateDecisions()` pass `folderRules:` to the builder (C-05); `commitDeduplicateDecisions()` also returns early when `protectionBlock != nil`. Adding or removing a folder: `addProtectedFolder(_ url: URL)`, `removeProtectedFolder(relativePath:)`, `resetProtectedFolders()` (removes the file; only offered for `.unreadable`, behind a confirmation). Removing is available only when the session is idle (D-PRF-26).

## C-09 UI — `ChronoframeApp/Views/Deduplicate/` (WP-06a, WP-06b)

- **Card** `ProtectedFoldersCard` on the idle Deduplicate screen, below the folder selection (the layout holding `dedupeChangeFolderButton`, `DeduplicateView.swift:353`). Title, one-line subtitle, a row per folder (relative path, a status line only when there is a problem), "Add Folder…" (an `NSOpenPanel` rooted at the dedupe folder, directories only, no multiple selection; refusals use the `DeduplicateFolderRulesError` copy), a "Remove" button per row, and for `.unreadable` a "Start a New List" button instead of rows. It never shows instructions describing the control. Disabled while scanning or committing.
- **Rows.** A protected member shows a lock badge ("Protected"), its Delete choice is disabled, and its effective decision reads Keep. `ClusterDetailPane.decisionControls` (`:600`), the row context menu (`:659`), the member strip badge and `DeduplicateAccessibilityText` are the touchpoints. `isSuggestedKeeper` (`:843`) asks the store, which returns the protected members as the effective keepers of an exact group that has one (C-02 rule), otherwise `suggestedKeeperIDs.prefix(1)`.
- **Shortcut** "Protect This Folder" on a member's context menu and detail actions: protects that file's parent folder if it lies inside the dedupe root and is not the root (otherwise the item is hidden). It applies immediately through `AppState.addProtectedFolder`; the plan, footer and suggestions update without a rescan.
- **Footer** line under the counts when `plan.protectedKeptCount > 0`, next to the INV-31 edited-versions line (`DeduplicateView.swift:524`).
- **Blocked commit.** While `protectionBlock != nil` the commit buttons are disabled and one plain line explains why, with the card's fix.
- **Identifiers** (`AccessibilityIdentifiers.swift`, with the `all` list at `:235`): `dedupeProtectedFoldersCard`, `dedupeAddProtectedFolderButton`, `dedupeProtectedFolderRow`, `dedupeRemoveProtectedFolderButton`, `dedupeStartNewProtectedListButton`, `dedupeProtectThisFolderButton`, `dedupeProtectedBadge`, `dedupeProtectedKeptNote`, `dedupeProtectionBlockNote`. Every control has a human label; the badge is decorative to the grid and read through the row label.

English copy (all strings; German is added by WP-07 in `strings/`; counts use `PluralPhrases`, never English suffix assembly; interpolated sentences use `%@` templates through `AppLocalization.format`):

| Key | English |
|---|---|
| `Protected Folders` | Protected Folders |
| `Nothing in these folders is moved to the Trash.` | Nothing in these folders is moved to the Trash. |
| `Add Folder…` | reuse the shipped key if the catalog has it; otherwise add |
| `Remove` | reuse the shipped key if present |
| `Protected` | Protected |
| `Protect This Folder` | Protect This Folder |
| `Protected folder, will be kept` | Protected folder, will be kept (VoiceOver) |
| `Can't find this folder` | Can't find this folder |
| `Can't check this folder` | Can't check this folder |
| `Removal is paused until the folders above are back or removed. Nothing was changed.` | missing or unavailable |
| `We couldn't read your list of protected folders, so nothing will be moved to the Trash. Nothing was changed.` | unreadable |
| `Start a New List` | Start a New List |
| `Start a new list of protected folders?` / `Folders on the old list stop being protected.` | confirmation title / message |
| `Choose a folder inside the one you're cleaning up.` | outsideRoot |
| `That's the folder you're cleaning up. Choose a folder inside it.` | isTheRoot |
| `That folder is already protected.` | alreadyProtected |
| `That's a link, not a folder. Choose the folder itself.` | isALink |
| `That isn't a folder.` | notAFolder |
| `1 file was kept because of your protected folders.` / `%lld files were kept because of your protected folders.` | footer, complete singular and plural |
| Engine refusal (Core, `CoreL10n`) | A file in a protected folder was in the removal list, so nothing was moved to the Trash. Your files are untouched. |

Copy never says "safe to delete" and never promises protection outside Deduplicate (D-PRF-18).

## C-10 Invariant INV-PRF-A (added to `AGENTS.md` at G1 as the working id)

> **INV-PRF-A:** Protected folders are never a Deduplicate mutation target. A path inside a protected folder of the dedupe root (matched on standardized, NFC, case-insensitive, component-bounded paths) is never in a `DeduplicationPlan`, whatever its decision, group, confidence or route: not as a cluster member, pair partner, edited variant, sidecar or fan-out target, and a pair or sidecar unit that contains one is left whole. `DeduplicationPlanner.plan` enforces this from `DeduplicateConfiguration.protectedFolders`, ends with a sweep that removes any item and its unit that still names a protected path, and `SwiftDeduplicateEngine.commit` independently refuses a plan that names one before any reservation, lock or write. Protection fails closed: a list that cannot be read, or a protected folder that cannot be found or checked, stops every removal until the person fixes or removes it. A protected copy is the keeper of an identical exact-duplicate group; protection never auto-selects anything in a near-duplicate group.

Stage 2 appends one sentence at G3 (not before): "Keeper preference only orders the suggested keeper among byte-identical copies, after the RAW and Live Photo partner rule, and never overrides protection, an explicit decision or review."

**Working id.** On `feature/protected-folders` the invariant is written `INV-35`, tagged `// AGENTS-INVARIANT: 35` in the test files named in `IMPLEMENTATION_PLAN.md` (WP-01, WP-02, WP-04, WP-05, WP-06b), named in source comments (`DeduplicationProtection.swift`, `DeduplicationPlanner.swift`, `DeduplicateEngine.swift`), in `docs/SAFETY_AND_RECOVERY.md` and in `CLAUDE.md`'s on-disk table row. **Nobody renumbers during the build.** At merge the owner picks N and runs one replacement over exactly `git grep -n "INV-35\|INVARIANT: 35"`, then `script/check_agents_invariants_have_tests.sh`. Existing tags stay: INV-06 (non-exact never automatic), INV-14 (pairs), INV-29 (saved review), INV-31 (edited variants) and INV-32 (group rail) tests are added beside the new ones where C-02 touches their behavior.

## C-11 Documentation — WP-07 (stage 1)

`docs/SAFETY_AND_RECOVERY.md` (new "Protected folders" subsection: what is guaranteed, the fail-closed cases, "Deduplicate only"), `docs/TECHNICAL.md` (the `dedupe_folder_rules/<key>.json` row beside `dedupe_reviews/`, `:85–89`), `docs/FAQ.md`, `docs/PRIVACY_POLICY.md` (one local-data sentence), `README.md` only if it lists Deduplicate features, `CLAUDE.md` (the "Other app-side state" sentence, `:145`, gains `dedupe_folder_rules/*.json` and INV-35). Orchestrator-only: `CLAUDE.md`, `AGENTS.md`.

---

## STAGE 2 — Keeper preference (gated: `D-PRF-GATE`)

## C-12 Preference model (WP-08)

`DeduplicateConfiguration.preferredFolders: [String] = []` (absolute, standardized, existing; a **second** appended parameter after `protectedFolders`) and `var preference: DeduplicationProtection`-shaped matcher `DeduplicationPreference` — a thin type in `DeduplicationProtection.swift` reusing `comparisonKey` and `contains`, **without** the `protectsEverything` behavior (an uninterpretable entry is ignored: a wrong preference only changes a suggestion). `reviewFingerprint` **includes** `preferredFolders` (joined by U+001E, sorted) because it changes what a scan suggests; the field is appended to the end of `fields` so the order of the shipped fields is unchanged. `DeduplicateFolderRules.preferredRelativePaths` and the resolver/editing operations of C-05 get preferred equivalents (`addPreferredFolder`, `removePreferredFolder`); a preferred folder may overlap a protected one. The preferred set is unordered (D-PRF-23).

## C-13 Comparator (WP-09, **safety-critical**: keeper selection feeds automatic deletion)

`DuplicateClusterer.exactDuplicateClusters(candidatesByIdentity:folderPriority:preference:)` gains `preference: DeduplicationPreference = .none` and passes it to `suggestKeeperIDs(for:folderPriority:preference:)` and `isPreferredKeeper(_:_:folderPriority:preference:)` / `isPreferredVideoKeeper(...)`, whose new parameter also defaults to `.none`. `DeduplicateScanner.swift:~398` passes `configuration.preference` **only** to `exactDuplicateClusters`. Near-duplicate clustering (`DuplicateClusterer.cluster`), burst clusters and the perceptual video matcher (`VideoPerceptualMatcher.swift:321`) are not passed a preference and are byte-for-byte unchanged.

Rules:
1. With an empty `preference`, both comparators run the shipped chain unchanged (golden test, C-13 acceptance).
2. With a non-empty `preference`, in an **exact** group only, the comparator order is: (a) the copy that has a RAW or Live Photo partner (`pairedPath != nil`) first — INV-14 stays the first word; (b) a copy inside a preferred folder before one outside; (c) the shipped chain (quality, sharpness, size, area, face, expression, `isRaw`, then path; for video: `folderPriority`, area, data rate, completeness, path). In a byte-identical group the quality signals carry no information, so putting (a) and (b) ahead of them is what makes "a tie" real (D-PRF-24); with equal signals the result equals the shipped order.
3. Only the first suggested keeper moves; `suggestedKeeperIDs` still has at most one id. `bytesIfPruned` is recomputed from it as today.
4. Protection and decisions win: the planner reads `suggestedKeeperIDs` only for members with no explicit decision and no protected keeper (C-02), so preference never overrides either.

## C-14 Keeper reason and UI (WP-10)

`KeeperFactor` (`ClusterAnnotation.swift:60`, `Sendable, Equatable`, not `Codable`, so nothing persists it) gains `.inPreferredFolder`, appended by `ClusterAnnotator.buildKeeperReason` when the suggested keeper is preferred and at least one other member is not. The reason line renders "In a folder you prefer." through the existing keeper-reason formatter. The card gains a second section "Preferred Folders" (same row component, same picker, no blocking problems, "Applies from the next scan." under the subtitle). Changing preferences while a review is open does not re-rank the open review; the section says so only through that line.

English copy: `Preferred Folders`; `When copies are identical, Chronoframe suggests keeping the one in these folders. Applies from the next scan.`; `In a folder you prefer`.

## C-15 Documentation — WP-11 (stage 2)

The same files as C-11: the "Keeper preference" subsection, FAQ entry, one INV-35 sentence at G3, `strings/app.json` additions.
