# First-run experience — contracts

Status: approved, not started. Prepared 2026-11-28 from the six onboarding recommendations Nishith approved that day. Anchors below were read on `feature/edit-preservation-impl` at 40317b6 (PR #299); WP-00 refreshes them on `main` after #299 merges. If a line moved, search for the quoted declaration.

Plan prefix `FRX`. Read `docs/plan/next-half/AGENT_RULES.md` first, then `DECISIONS.md`.

Goal: a person with tens of thousands of photos, no technical vocabulary and a fear of losing one picture gets from first launch to a verified first result without a surprise. Three milestones, each its own stacked branch (D-FRX-01):

- **M1 Trust and paywall** (`feature/first-run-trust`): "every photo is accounted for", Undo on the completion screen, no-surprise free limit, a free whole month, unlock sheet that names the outcome.
- **M2 Duplicates** (`feature/first-run-duplicates`): identical copies first, Quick Review for nearly identical, the keep promise made visible, a free removal step in whole groups.
- **M3 Guided first job** (`feature/first-run-guided`): two plain questions before the first preview, Year/Month for new people, photos and the folder picture on the preview.

Copy rule for every string in this file: implement it exactly; use the existing plural pattern of the file you are in for the singular form (`1 photo or video`, `1 file`, `1 group`); numbers are formatted with `.formatted()`; byte counts with the formatter the file already uses. No string is looked up after interpolation (CLAUDE.md "Localization").

## Facts this design rests on (verified 2026-11-28)

1. `RunMetrics` (`ChronoframeCore/RunModels.swift:189–290`) carries `discoveredCount` (media only), `plannedCount` (= new + exact copies + sidecar companions), `alreadyInDestinationCount`, `duplicateCount`, `hashErrorCount`, `copiedCount`, `failedCount`, `skippedCount`, `plannedCompanionCount`, `copiedCompanionCount`, `dateHistogram`. Every discovered media file lands in exactly one of new / exact copy / already there / unreadable (`DryRunPlanner.swift:194–325`), but nothing states or tests that the four add up to `discoveredCount`.
2. Preview headline: `RunPreviewHeadline` (`Views/Run/RunPreviewHeadline.swift:9–121`), shown by `RunWorkspaceModel.heroState` `.dryRunFinished` (`RunWorkspaceModel.swift:307–316`) and `RunPreviewSummarySection` (`RunSectionViews.swift:260–315`). Completion: `.finished` (`RunWorkspaceModel.swift:334–356`), `RunOutcomeSummaryCard` (`CurrentRunView.swift:123–180`), which offers only "Open History".
3. The organize receipt is `audit_receipt_<yyyyMMdd_HHmmss>_<runID>.json` in `<dest>/.organize_logs` (`TransferExecutor.swift:1425–1450`). The run ID is not in `RunSummary` or `RunArtifactPaths` (`RunModels.swift:292–312`). The only lookup is the private scan inside `SwiftOrganizerEngine.copiedCompanionCount` (`SwiftOrganizerEngine.swift:1349–1372`).
4. Undo exists only in History: `AppState.revertHistoryEntry(_:)` (`AppState.swift:933`) → `HistoryCoordinator.revertHistoryEntry` (`HistoryCoordinator.swift:49–83`) → `RunSessionStore.requestRevert`; confirmation copy "Undo this copy?" (`RunHistoryView.swift:161–180`). No test calls `revertHistoryEntry`.
5. Free allowance: `TrialAllowanceCaps.standard` = 500 organize files, 100 dedupe files (`TrialAllowance.swift:41–45`). The organize meter counts `result.transferCount`, exact copies and companions included (`SwiftOrganizerEngine.swift:886–893`). Debug and non-App-Store builds use `UnrestrictedTrialAuthorizer` and show no allowance; UI-test scenarios in `usesMeteredTrialUI` inject a metered one.
6. The free organize batch is offered only after a refusal: `TrialAuthorizationError.offeringFreeTestBatch(_:plannedTransfers:)` (`TrialAuthorizer.swift:84–96`), built by `FreeTestBatchPlanner.batch(from:limit:)` (`FreeTestBatchPlanner.swift:124–148`): earliest `dateBucket` first, exact copies and companions included. `DryRunPlanningResult.reduced(to:)` (`:153–203`) applies a `FreeTestBatchSelection`. Planned transfers are not kept by any store after a preview. The file's header states a deliberate rule this plan keeps: a reduced plan is proposed, displayed in full and confirmed, and what runs is exactly what was confirmed (paths and identities), never a re-derived set.
7. `PlannedTransfer.dateBucket` is `"yyyy-MM-dd"` or `"Unknown_Date"` (`MediaDateResolver.swift:124–163`). The histogram is monthly, key `"yyyy-MM"` or `"Unknown"`; it counts owners only, meaning new files and exact copies but not sidecar companions (`DryRunPlanner.swift:474–475`), and carries up to 4 `samplePaths` (`CopyPlanBuilder.swift:270–296`). Exact copies are written under `<dest>/Duplicate/…`, not in the month folders. Selecting a bar in `RunTimelineView` (`:41`, `:114–117`) already shows those samples; nothing is selected by default.
8. Unlock sheet: `UnlockSheetModel.make` (`UnlockPresentation.swift:82–229`), title "Unlock Chronoframe" for every refusal; "one-time … No subscription." appears only in the no-refusal message (`:200`). Presented by `RootSplitView.swift:103–120` from `runSessionStore.lastRefusal ?? deduplicateSessionStore.lastRefusal`. Price text is StoreKit's `displayPrice` only.
9. Dedupe: `ClusterKind.exactDuplicate` clusters are one `FileIdentity` group by construction (`DuplicateClusterer.swift:162–182`); identities live in `DeduplicateSummary.scanSnapshot.identitiesByPath`. `DeduplicationPlanner.isAutomaticCommitEligible` (`DeduplicationPlanner.swift:293–306`) is true for any high-confidence cluster that is not a non-exact video cluster, so "safe" includes near-duplicate and burst photo clusters.
10. **The planner already skips a group whose members are all Delete**: step 3 of `DeduplicationPlanner.plan` (`:107–114`), with `DeduplicateTests/testPlannerRefusesAllDelete` and `DeduplicationPlannerPropertyTests/testPropertyNoClusterIsCompletelyEmptiedByThePlan`. The skip is silent: no view says so. Pair fan-out (step 5, `:136–185`) runs after that rail, so the rule is about direct deletes; whether fan-out can still empty a skipped group is unverified (DECISIONS, known gaps).
11. Dedupe UI: lanes `DeduplicateReviewLanes` (`Views/Deduplicate/DeduplicateReviewLanes.swift`), built at `DeduplicateView.swift:357–368`; Quick Review is `RapidTriageView`, presented at `DeduplicateView.swift:745–752` over every non-eligible cluster, header text "Rapid Triage" (`RapidTriageView.swift:64`). The footer accept button and the lanes button both call `acceptAllSuggestions()`; the Options menu calls `acceptAllHighConfidence()` (`DeduplicateView.swift:716`).
12. The dedupe trial gate is in the engine (`DeduplicateEngine.swift:204–215`), counts `plan.items.count` (pair partners and sidecars included). `commitReviewed` (`DeduplicateSessionStore.swift:190–236`) commits `preparedCommitPlan` when one is set and saves the review first. A refusal leaves the review paused and intact. A **successful** commit deletes the saved review (`:757–766`, `reviewSnapshotStore.remove`). The first confirmation dialog takes its count from `reviewedDeletionPlan()` (`DeduplicateView.swift:511–545`), not from `preparedCommitPlan`.
13. Folder layout is one global preference: `PreferencesStore.folderStructure` (`PreferencesStore.swift:98`, default applied at `:196–197`, persisted only on change). `FolderStructure.default` is `.yyyyMMDD` (`EngineDomainModels.swift:325`), used by the CLI and App Intents. A transfer always re-plans with the current preference (`SwiftOrganizerEngine.swift:721–741`).
14. Folder picker: `FolderAccessServicing.chooseFolder(startingAt:prompt:)` opens at the **parent** of the given path (`FolderAccessService.swift:148–180`) and resolves home with `FileManager.default.homeDirectoryForCurrentUser`, which is the container in a sandboxed build. `AppState.folderAccessService` is private (`AppState.swift:52`). The protocol already has one requirement with a protocol-extension default (`:112–116`). `SetupCoordinator.selectSourceFolder` (`:210`) and `selectDestinationFolder` (`:483`) validate and persist bookmarks. First route is `.organize(.setup)` (`AppState.swift:220`). `@AppStorage("didOnboard")` (`SetupView.swift:13`) reads `UserDefaults.standard`.
15. Free space: `PhotosExportExecutor.liveFreeSpace(at:)` (`PhotosExportExecutor.swift:216`) is the one public helper. No preview byte total exists.
16. `ui/Xcode/UITests/ChronoframeUITests.swift` contains none of these literals: "Unlock Chronoframe", "Accept All Safe", "Rapid Triage", "safe match", "Copy complete", "2019/07/14".

---

# Milestone 1 — Trust and paywall

## C-00 Render evidence harness — `ui/Tests/ChronoframeAppTests/ScreenRenderEvidenceTests.swift` (WP-01, new)

`@MainActor final class ScreenRenderEvidenceTests: XCTestCase`. Each test builds an `AppState` with `UITestAppStateFactory.make(scenario:)`, hosts one view in an offscreen window and writes a PNG. Every test starts with `try XCTSkipUnless(FileManager.default.fileExists(atPath: evidenceDirectory + "/.enabled"))`, where `evidenceDirectory` is `<repo root>/.tmp/frx-evidence` derived from `#filePath`. CI never has the marker, so CI skips.

```swift
private func render<V: View>(_ view: V, name: String, size: NSSize = NSSize(width: 1360, height: 920)) async throws {
    let hosting = NSHostingView(rootView: view
        .frame(width: size.width, height: size.height)
        .background(Color(nsColor: .windowBackgroundColor)))
    let window = NSWindow(contentRect: NSRect(origin: .zero, size: size), styleMask: [.borderless], backing: .buffered, defer: false)
    window.contentView = hosting
    hosting.layoutSubtreeIfNeeded()
    try await Task.sleep(nanoseconds: 1_500_000_000)
    let bitmap = try XCTUnwrap(hosting.bitmapImageRepForCachingDisplay(in: hosting.bounds))
    hosting.cacheDisplay(in: hosting.bounds, to: bitmap)
    let data = try XCTUnwrap(bitmap.representation(using: .png, properties: [:]))
    try data.write(to: URL(fileURLWithPath: evidenceDirectory).appendingPathComponent(name + ".png"))
}
```
M1 tests: `testRenderPreviewOverAllowance` (scenario C-08), `testRenderCopyComplete` (`runCopyComplete`), `testRenderUnlockSheetOrganize`, `testRenderUnlockSheetDedupe` (the sheet built directly with stub clients, as `UnlockSheetLayoutTests` does). Later milestones add tests to this class. The tests assert only that a file was written. Renders are evidence for the orchestrator to look at, never a pass/fail check, and are not committed.

## C-01 Accounting numbers — `ui/Sources/ChronoframeCore/RunAccounting.swift` (WP-02, new, pure)

```swift
public struct RunAccounting: Equatable, Sendable {
    public let found: Int          // metrics.discoveredCount
    public let new: Int            // max(0, plannedCount − duplicateCount − plannedCompanionCount)
    public let extraCopies: Int    // duplicateCount
    public let alreadyThere: Int   // alreadyInDestinationCount
    public let unreadable: Int     // hashErrorCount
    public let copiedMedia: Int    // max(0, copiedCount − copiedCompanionCount); 0 for a preview
    public let notCopied: Int      // finished only: max(0, (new + extraCopies) − copiedMedia); 0 for a preview
    /// found − (new + extraCopies + alreadyThere + unreadable). Zero means every file found is listed.
    public let remainder: Int
    public var isBalanced: Bool { remainder == 0 }

    public static func preview(_ metrics: RunMetrics) -> RunAccounting
    public static func finished(_ metrics: RunMetrics) -> RunAccounting
}
```
No rounding, no clamping of `remainder` (a negative remainder is a real disagreement and must show as unbalanced).

## C-02 Accounting sentence — `ui/Sources/ChronoframeApp/Views/Run/RunAccountingText.swift` (WP-05, new)

```swift
enum RunAccountingText {
    static func previewLine(_ a: RunAccounting) -> String?           // nil when a.found == 0
    static func finishedLine(_ a: RunAccounting, isFreeBatch: Bool) -> String?   // nil when a.found == 0
}
extension RunWorkspaceModel {
    /// previewLine for `.dryRunFinished` with a non-stale preview; finishedLine for `.finished`; nil for every other status
    /// (nothing to copy, reverted, reorganized, failed, running).
    var accountingLine: String? { get }
}
```
Preview, shown as the first line of `RunPreviewSummarySection` above the existing exception rows:
- balanced: `Every one of the {found} photos and videos Chronoframe found is listed below.`
- not balanced: `Chronoframe found {found} photos and videos, and {abs(remainder)} are not in this plan yet. Rebuild the preview before copying.`

Finished, shown as the first line of `RunOutcomeSummaryCard`. Parts are joined with ", " and a part is omitted when its number is 0:
- balanced and `notCopied == 0`: `All {found} photos and videos Chronoframe found are accounted for: {copiedMedia} copied, {alreadyThere} already in your library, {unreadable} could not be read.`
- free batch (`isFreeBatch`, `remainder > 0`, `notCopied == 0`): `Chronoframe found {found} photos and videos. This free copy handled {found − remainder}; {remainder} are waiting for the next copy.`
- `notCopied > 0`: `{notCopied} planned photos and videos were not copied. Your originals were not changed. See Problems.`
- any other unbalanced case: `Chronoframe found {found} photos and videos, and {abs(remainder)} are not accounted for in this copy. Open History for the full record.`

Never the words "safe to delete" or any statement about what may be removed from the source. `isFreeBatch` is `summary.copiedBatchSourcePaths != nil`.

## C-03 Receipt path in the run summary (WP-02, WP-03)

`RunArtifactPaths` (`RunModels.swift:292`) gains `public var receiptPath: String?`, last init parameter, default `nil` (synthesized `Codable` keeps older data decodable).

`SwiftOrganizerEngine`: move the directory scan at `:1356–1364` into
```swift
nonisolated static func receiptURL(runID: UUID, logsDirectoryPath: String?) -> URL?
```
(same rule: name has the audit-receipt prefix, ends `.json`, contains `runID.uuidString`; last when sorted). `copiedCompanionCount` calls it. The transfer `.complete` summary (`:999–1024`) passes `executionResult.artifacts` with `receiptPath` set from it. `TransferExecutor` is not edited.

## C-04 Undo on the completion screen (WP-05)

`AppState`:
```swift
var lastCopyUndoEntry: RunHistoryEntry? { get }   // status .finished, mode .transfer, receiptPath non-nil,
                                                  // and historyStore.entries has an .auditReceipt entry with that path
func undoLastCopy()                               // guard let entry = lastCopyUndoEntry; revertHistoryEntry(entry)
```
If History has not picked the receipt up when the run finishes, refresh History once on completion using the call the run-completion handler already uses. No new deletion path: Undo is `revertHistoryEntry` unchanged (INV-08).

`RunOutcomeSummaryCard`: beside "Open History", a button `Undo This Copy…` (identifier `runOutcomeUndoCopy`), shown only when `lastCopyUndoEntry != nil`. It opens a confirmation dialog with the same title, message and button strings History uses (`RunHistoryView.swift:161–180`; reuse the identical literals so the catalog keys are shared). When there is no entry the existing sentence pointing to History stays as it is.

Below the buttons, for `.finished` only: text `Have more photos somewhere else? Add that folder next. Photos already in your library are skipped.` and button `Add Another Folder` (identifier `runOutcomeAddFolder`) → `appState.navigate(to: .organize(.setup))`.

## C-05 Free whole month — Core (WP-02)

The rule in `FreeTestBatchPlanner.swift:3–18` stands: a free batch is proposed, displayed in full and confirmed, and what runs is the confirmed paths and identities. A month is therefore only ever a **proposal**; the copy itself uses the existing identity selection, unchanged.

`ui/Sources/ChronoframeCore/FreeMonthBatchPlanner.swift` (new, pure):
```swift
public struct FreeMonthOption: Equatable, Sendable, Identifiable {
    public var id: String { key }
    public let key: String       // "yyyy-MM"
    public let fileCount: Int    // that month's new photos and videos plus their sidecars
    public let fits: Bool        // fileCount <= remaining
}

public enum FreeMonthBatchPlanner {
    /// "2026-10-14" → "2026-10". nil for the unknown-date bucket or anything that is not yyyy-MM-dd.
    public static func monthKey(forDateBucket bucket: String) -> String?
    /// Month key → new files that land in that month: owners with isDuplicate == false plus their companions.
    /// Exact copies and undated files are never counted.
    public static func newFilesByMonth(for result: DryRunPlanningResult) -> [String: Int]
    /// Newest month first. Empty when remaining <= 0.
    public static func options(newFilesByMonth: [String: Int], remaining: Int) -> [FreeMonthOption]
    /// The newest option that fits; when none fits, the newest option (a partial month).
    public static func suggestedOption(_ options: [FreeMonthOption]) -> FreeMonthOption?
    /// The transfers a free copy of `monthKey` would run, never more than `limit`.
    public static func select(from result: DryRunPlanningResult, monthKey: String, limit: Int) -> [PlannedTransfer]
}
```
`select` rules: owners are transfers with no entry in `result.companionOwners`, `isDuplicate == false`, and a matching month key, in `FreeTestBatchPlanner.inBatchOrder`. An owner always travels with every companion transfer that names it in `companionOwners`. If the whole month is within `limit`, take all of it. Otherwise take whole days (`dateBucket`) in ascending order while the running total stays within `limit`; if the first day alone exceeds `limit`, take owners of that day in order while they fit. `limit <= 0` → empty.

`FreeTestBatchPlanner.swift` (edit; both additions go in the struct bodies, not in extensions):
```swift
public struct FreeMonthRequest: Equatable, Sendable {
    public let key: String
    public let limit: Int        // the remaining allowance the screen showed
    public init(key: String, limit: Int)
}
// in FreeTestBatchSelection:
public let monthRequest: FreeMonthRequest?            // nil from the existing initializer
public init(requestingMonth request: FreeMonthRequest)  // confirmedIdentities is empty
// in FreeTestBatch (existing init gains two defaulted parameters):
public let monthKey: String?        // default nil
public let wasRequested: Bool       // default false; true when the person asked for this month
```
A requesting selection confirms nothing, so `apply(to:)` returns `[]` for it and `reduced(to:)` would keep nothing: if the engine branch in C-06 were ever missed, the result is "nothing copied". `apply`, `reduced(to:)`, `count`, `isEmpty` and `missingSourcePaths` are not edited.

`RunMetrics` gains `public var newFilesByMonth: [String: Int]` (default `[:]`, decoded with `decodeIfPresent` wherever the type decodes by hand).

## C-06 Free whole month — engine and sheet (WP-03)

`TrialAuthorizer.swift` gains two builders beside `offeringFreeTestBatch` (which stays, uncalled by the engine):
```swift
/// Refusal path. Same conditions as offeringFreeTestBatch; the batch is the suggested month.
static func offeringFreeMonthBatch(_ error: TrialAuthorizationError, result: DryRunPlanningResult) -> TrialAuthorizationError
/// Request path. The person asked to see a free copy of one month. Nothing has been authorized or copied.
static func proposingFreeMonth(_ request: FreeMonthRequest, result: DryRunPlanningResult) -> TrialAuthorizationError
```
Both build `FreeTestBatch(included: FreeMonthBatchPlanner.select(from: result, monthKey:, limit:), deferredCount: result.transferCount − included.count, monthKey:, wasRequested:)`.
- `offeringFreeMonthBatch`: month = `suggestedOption` over `newFilesByMonth(for: result)` with `remaining = refusal.remaining`; `wasRequested: false`. No offer when there is no option, the batch is empty or it covers the whole plan.
- `proposingFreeMonth`: month = `request.key`, `limit = request.limit`, `wasRequested: true`; when that month now selects nothing, fall back to the suggested month; when that is empty too, no batch. The error's refusal is `.allowanceSpent(TrialRefusal(meter: .organize, requested: result.transferCount, remaining: request.limit))`.

`SwiftOrganizerEngine.startTransfer`:
- preview metrics (`:535–544`) set `newFilesByMonth: FreeMonthBatchPlanner.newFilesByMonth(for: result)`;
- directly after planning and the zero-transfer branches, before `plan.reduced(to:)` (`:757`) and before `authorizeTransfer`: `if let request = batch?.monthRequest { throw TrialAuthorizationError.proposingFreeMonth(request, result: result) }`. Nothing is reserved, queued or written on this path beyond what a preview already writes;
- the refusal at `:894–903` calls `offeringFreeMonthBatch` instead of `offeringFreeTestBatch`.
The confirmed copy is the existing path untouched: the sheet lists the batch, `AppState.runOfferedFreeTestBatch()` passes `batch.selection` (paths and identities), and the real authorization runs on that count.

`ui/Sources/ChronoframeAppCore/Services/TrialRemaining.swift` (new):
```swift
public enum TrialRemaining {
    /// nil when not the App Store channel, unlocked, loading, unknown or unavailable.
    public static func value(status: TrialStatus, meter: TrialMeter, isAppStoreChannel: Bool) -> Int?
}
```

`UnlockPresentation.swift`:
- titles for `.allowanceSpent`: organize `Organize all {requested} files`, dedupe `Remove all {requested} duplicates`. Other titles unchanged.
- `UnlockSheetModel` gains `let purchaseTermsLine: String?` (defaulted in its init): `One-time purchase with Family Sharing. No subscription.` for `.allowanceSpent` and `.requiresUnlock`; nil for `.purchaseUnconfirmed` and for no refusal (that message already says it).
- batch detail when `offeredBatch.monthKey` is non-nil: `Copies {Month Year} now, {files}, and leaves {deferred} for later.` (`{Month Year}` from the key with the `MMMMyyyy` template in the current locale). The earliest-first sentences stay for a batch without a month.
- when `offeredBatch?.wasRequested == true` (the person asked for the free copy): title `Copy {Month Year} free`; message `These {included} new photos and videos will be copied into your library. Nothing else is copied, and your originals are not changed.`; the batch action comes **first** in `actions`, then buy, restore, dismiss.

`UnlockSheet.swift`: render `purchaseTermsLine` directly under the message, secondary ink, no badge.

Price text is still only `displayPrice` from StoreKit. No number or currency is written in code or copy.

## C-07 Preview tells the truth about the free limit (WP-04)

`RunWorkspaceContext` gains `var organizeAllowanceRemaining: Int?` (nil = not metered or unknown), filled in `CurrentRunView` from `TrialRemaining.value(status: appState.trialStatusStore.status, meter: .organize, isAppStoreChannel: appState.isAppStoreChannel)`; the `RunWorkspaceModel` store initializer takes it as a defaulted parameter.

```swift
enum RunFreeCopyState: Equatable {
    case notMetered
    case fits(remaining: Int)
    case overAllowance(remaining: Int, planned: Int, options: [FreeMonthOption], suggested: FreeMonthOption?)
    case spent(planned: Int)
}
extension RunWorkspaceModel { var freeCopyState: RunFreeCopyState { get } }
```
Evaluated only for `.dryRunFinished` with `plannedCount > 0` and a non-stale preview; `.notMetered` otherwise. `planned` is `metrics.plannedCount`; options come from `metrics.newFilesByMonth`.

Hero for `.dryRunFinished` (the hero's primary-action enum gains the cases it needs; its switch in `RunSectionViews.swift` is in the same work package):
- `.notMetered`, `.fits`: unchanged.
- `.overAllowance`: an extra line under the headline, `You can copy {remaining} files free. This plan has {planned}.` followed, when there is a suggested option, by `The newest month that fits is {Month Year}: {fileCount} files.` (partial month: `{Month Year} is larger than that, so the free copy takes its first days.`). Primary button `Copy {Month Year} Free…`, identifier `runFreeMonthCopy`. A menu button `Choose Another Month`, identifier `runFreeMonthMenu`, lists every option as `{Month Year} · {fileCount} files`; an option that does not fit is disabled unless it is the suggested one. Second button `Unlock to Copy Everything`, identifier `runUnlockEverything`. "Start Copying" is not shown in this state. With no options (nothing dated and new): only the first line and `Unlock to Copy Everything`.
- `.spent`: line `Your free copies are used up. This plan has {planned} files.` and the single button `Unlock to Copy Everything`.

`AppState`:
```swift
@Published private(set) var requestedUnlockRefusal: TrialAuthorizationRefusal?
/// Asks the engine to propose a free copy of that month. Copies nothing; the sheet that follows lists the files (C-06).
func startFreeMonthCopy(_ option: FreeMonthOption) async   // runCoordinator.startTransfer(batch:
                                                           //   FreeTestBatchSelection(requestingMonth: FreeMonthRequest(key: option.key, limit: remaining)))
func requestUnlockForPlan(requested: Int? = nil)   // requestedUnlockRefusal = .allowanceSpent(TrialRefusal(meter: .organize,
                                                   //   requested: requested ?? metrics.plannedCount, remaining: remaining))
```
`unlockRefusal` (`AppState.swift:512`) and the private copy in `RootSplitView.swift:22–24` become `runSessionStore.lastRefusal ?? deduplicateSessionStore.lastRefusal ?? requestedUnlockRefusal` (`RootSplitView` reads the published AppState value). `dismissUnlockSheet()` also clears `requestedUnlockRefusal`. `retryAfterUnlock()`: when only `requestedUnlockRefusal` is set, clear it and start nothing (the person presses Start Copying, now shown).

After a free copy finishes, `RunOutcomeSummaryCard` shows the C-02 free-batch line and, when `organizeAllowanceRemaining != nil`, the button `Unlock to Copy the Rest` (identifier `runOutcomeUnlockRest`) → `requestUnlockForPlan(requested: accounting.remainder)`.

## C-08 Fixtures for M1 renders (WP-04, WP-05)

WP-04: `UITestScenario` gains `runPreviewOverAllowance` (metered; added to `usesMeteredTrialUI` and `preferredMainWindowSize`). `UITestAppStateFactory` builds it like `runPreviewReview` with preview metrics `discoveredCount 18_475, plannedCount 18_412, alreadyInDestinationCount 63, duplicateCount 1_204`, a histogram of at least 14 months ending `2026-10`, and `newFilesByMonth` with `"2026-10": 212, "2026-09": 148, "2026-08": 734`, the organize ledger at 0 used.

WP-05: the two existing fixtures do not add up, so they would render the unbalanced wording. Change only `discoveredCount`: `runCopyComplete` 4300 → 4263 (4163 new + 37 exact copies + 63 already there) and `runPreviewReview` 84 → 72 (35 + 7 + 29 + 1 unreadable). `runCopyComplete` also gets `artifacts.receiptPath` set to a fixture path and one `.auditReceipt` entry with that path seeded in its History store, so the Undo button renders. Any test or UI test that asserts the old two numbers is updated under D-FRX-20 (UI tests by the orchestrator at G1).

---

# Milestone 2 — Duplicates

Wording rule for M2 (D-FRX-12): the Safe / Check / Risky labels, "Delete", "Keep" and "Trash" stay exactly as they are. Only the strings named below change.

## C-10 Review lane — `ui/Sources/ChronoframeCore/DeduplicateReviewLane.swift` (WP-11, new, pure)

```swift
public enum DeduplicateReviewLane: String, Sendable, CaseIterable {
    case identical          // every member is the same file, byte for byte
    case nearlyIdentical    // auto-eligible, but the files differ
    case lookAtEach         // not auto-eligible

    public static func lane(for cluster: DuplicateCluster, snapshot: DeduplicateScanSnapshot) -> DeduplicateReviewLane
}
```
Rule, in order: not `DeduplicationPlanner.isAutomaticCommitEligible(cluster)` → `.lookAtEach`. `kind == .exactDuplicate`, at least two members, every member has an entry in `snapshot.identitiesByPath` and all those identities are equal → `.identical`. `kind == .exactDuplicate` but the identity check fails → `.lookAtEach` (fail closed). Otherwise → `.nearlyIdentical`. `DeduplicationPlanner.swift` is not edited.

## C-11 Free removal batch — `ui/Sources/ChronoframeCore/FreeDedupeBatchPlanner.swift` (WP-11, new, pure, safety-critical)

```swift
public struct FreeDedupeBatch: Sendable {
    public let plan: DeduplicationPlan
    public let includedClusterIDs: [UUID]
    public let deferredFileCount: Int      // fullPlan.count − plan.count
}

public enum FreeDedupeBatchPlanner {
    public static func batch(
        decisions: DedupeDecisions,
        reviewedClusters: [DuplicateCluster],
        configuration: DeduplicateConfiguration,
        snapshot: DeduplicateScanSnapshot,
        limit: Int
    ) -> FreeDedupeBatch?
}
```
Algorithm, and nothing else:
1. `full = DeduplicationPlanner.plan(decisions:clusters: reviewedClusters, configuration:snapshot:)`. Return nil when `limit <= 0` or `full.count <= limit`.
2. Order `reviewedClusters` by lane (`identical`, then `nearlyIdentical`, then `lookAtEach`), stable within a lane.
3. Walk that order. For each cluster, copy `decisions` and replace only its `byPath` (so `pairKeepOverrides` is preserved) with a map in which every member path of every reviewed cluster that is **not** selected-so-far-plus-this-one is forced to `.keep`; call `DeduplicationPlanner.plan` over **all** `reviewedClusters` with it.
4. Accept the candidate plan only if **both** hold: its `count <= limit`, and every one of its items is in `full` with the same `path` and the same `expectedIdentity`. If either fails, stop the walk; the last accepted plan is the answer.
5. Return nil when no candidate was accepted or the accepted plan is empty.

The batch plan is always a `DeduplicationPlanner.plan` result; items are never filtered or assembled by hand. Forcing Keep is **not** monotone: pair Keep-wins (step 2 of the planner) can carry a forced Keep into another group and un-skip a group the all-Delete rail had skipped, which would add a deletion the full plan does not have. Step 4's subset check is what guarantees the batch never deletes anything the person's full reviewed plan would not; the walk fails closed.

## C-12 Store additions — `ui/Sources/ChronoframeAppCore/Stores/DeduplicateSessionStore.swift` (WP-12)

```swift
public struct DeduplicateLaneSummary: Equatable, Sendable { public let groups: Int; public let files: Int; public let bytes: Int64 }

@Published public private(set) var laneSummaries: [DeduplicateReviewLane: DeduplicateLaneSummary]
@Published public var wantsFreeBatchConfirmation: Bool

public func lane(for cluster: DuplicateCluster) -> DeduplicateReviewLane
public func acceptSuggestions(in lane: DeduplicateReviewLane)
public var fullyMarkedClusterIDs: Set<DuplicateCluster.ID> { get }
public func freeBatchOffer(remaining: Int) -> FreeDedupeBatch?
@discardableResult public func prepareFreeBatchCommitPlan(remaining: Int) -> DeduplicationPlan?
public var preparedCommitCount: Int? { get }          // preparedCommitPlan?.count
```
- `laneSummaries`: per lane, the **unreviewed** clusters in it; `files` and `bytes` are the count and total bytes of `DeduplicationPlanner.plan(decisions: suggestedDecisions(for: those clusters), clusters: those clusters, …)`. Recomputed when a scan completes, when a saved review is restored and whenever `approvedClusterIDs` changes.
- `acceptSuggestions(in:)`: `.lookAtEach` does nothing. For the other two it does exactly what `acceptAllSuggestions()` does (`:478–506`), restricted to unreviewed clusters whose lane matches; undo names `Accept Identical Copies` and `Accept Nearly Identical`. `acceptAllSuggestions()` and `acceptAllHighConfidence()` stay as they are with their tests; no view calls them after this plan.
- `fullyMarkedClusterIDs`: reviewed clusters in which every member's decision in `decisions.byPath` is `.delete`.
- `freeBatchOffer(remaining:)`: `FreeDedupeBatchPlanner.batch` over `decisions`, `reviewedClusters`, `lastScanConfiguration` and the scan snapshot; nil without a scan configuration. The result is cached and recomputed only when `decisions`, `approvedClusterIDs` or `remaining` change, because the footer asks on every render.
- `prepareFreeBatchCommitPlan(remaining:)`: sets `preparedCommitPlan` to the offer's plan, remembers that the prepared plan is a free batch, and returns it; nil (and no change) when there is no offer. `prepareReviewedCommitPlan()` and `discardPreparedCommitPlan()` clear that memory. `commitReviewed` is unchanged and commits the frozen plan.
- One existing branch changes (D-FRX-25): in the `.complete` handler (`:757–766`), when the committed plan was a free batch, the three lines that drop the saved review (`reviewSnapshotStore.remove`, `restoredReview = nil`, `savedReviewForCurrentFolder = nil`) are skipped. The saved review was written before the commit; the next scan restores it under the unchanged INV-29 rules, so choices for the files just moved to the Trash drop out and the rest come back. Every other line of that handler is untouched.

## C-13 Review UI (WP-13)

`DeduplicateReviewLanes` keeps its existing initializer and `safeGroupCount`, `checkGroupCount`, `reviewedGroupCount` with their current meaning (the tests in `DeduplicateReviewLanesTests.swift` stay untouched). It gains `identicalGroupCount`, `nearlyIdenticalGroupCount` and a second initializer `init(clusters:reviewedIDs:lane:)` taking `lane: (DuplicateCluster) -> DeduplicateReviewLane`, for which `safeGroupCount == identicalGroupCount + nearlyIdenticalGroupCount`. The view uses the second initializer with `sessionStore.lane(for:)`.

Lanes bar, three rows in this order (a row with 0 groups is omitted):
- identical: `{n} safe groups are identical copies. Accept them together: {files} files, {bytes}.` Button `Accept Identical Copies` → `acceptSuggestions(in: .identical)`. Keeps the existing identifier `dedupeLanesAcceptSafe`.
- nearly identical: `{n} safe groups are nearly identical. Look through them quickly.` Button `Quick Review` (new identifier `dedupeLanesQuickReviewNearlyIdentical`) → Quick Review over that lane.
- look at each: the existing check sentence unchanged, existing `Quick Review` button and identifier → Quick Review over that lane.
- one line under the rows, secondary ink: `Chronoframe always suggests keeping one photo in every group.`
Compact text: `{n} identical · {m} nearly identical · {k} to check` (parts with 0 omitted).

Quick Review (`RapidTriageView`): new inputs `lane: DeduplicateReviewLane` and `clustersToReview` = the **unreviewed** clusters in that lane. Header text becomes `Quick Review`. For `.nearlyIdentical` only: once `currentIndex >= 1` and groups remain, a button `Accept the Rest ({remaining})` (identifier `quickReviewAcceptRest`) → `acceptSuggestions(in: .nearlyIdentical)` and show the existing completion screen. The Options-menu "Quick Review" opens the `.lookAtEach` lane.

Commit footer:
- the accept button title becomes `Accept Identical Copies` (compact: `Accept Identical`), calls `acceptSuggestions(in: .identical)`, help text `Keeps one file in every group of identical copies and marks the rest for the Trash`. `DeduplicateStatusViewTests.swift:238–239` and `:256` assert the old titles and that the title contains the Safe label; under D-FRX-20 the first two take the new titles and the third asserts that the identical-lane sentence contains the Safe label, case-insensitively;
- the Options-menu item becomes `Accept Identical Copies ({identical groups})`, same action;
- when `fullyMarkedClusterIDs` is not empty, a line in the footer status and as a suffix of both confirmation-dialog messages: `{n} groups have every photo marked Delete. Chronoframe skips a group when nothing in it is kept. Mark one Keep in each to include them.`
- both confirmation dialogs take their file count from `sessionStore.preparedCommitCount ?? reviewedDeletionPlan().count`, so a free batch is confirmed with the batch's number;
- `Tips.swift:17–18`: title `Accept identical copies in one step`, message `Identical copies are the same file saved more than once. Accepting them keeps one and marks the rest for the Trash. Chronoframe never selects uncertain matches for you.`

Free removal, when `TrialRemaining.value(… meter: .dedupe …)` is non-nil and the reviewed plan's count exceeds it:
- a line above the footer buttons: `You can remove {remaining} duplicates free. Your reviewed groups hold {count}.` (`remaining == 0`: `Your free removals are used up.`);
- when `freeBatchOffer(remaining:)` is non-nil the destructive button becomes `Move {k} Files to Trash Free` (identifier `dedupeFreeBatchCommit`): it calls `prepareFreeBatchCommitPlan(remaining:)` and opens the existing first confirmation dialog; and a second button `Unlock to Remove All {count}` (identifier `dedupeUnlockAll`) → `appState.requestUnlockForDuplicates(requested:remaining:)`, which sets `requestedUnlockRefusal` with meter `.dedupe`;
- without an offer the footer is unchanged apart from the line.
After a free batch commit the summary adds: `{deferred} more are waiting. Your choices are saved; scan again to continue.`

Unlock sheet on a dedupe refusal (all of this is WP-13, so the enum case and both of its exhaustive switches change together): `UnlockSheetAction` gains `runFreeDedupeBatch(fileCount: Int, deferredCount: Int)`; `UnlockSheetModel.make` gains `offeredDedupeBatch: (fileCount: Int, deferredCount: Int)? = nil`, placed where the organize batch action is placed; label `Move {k} Files to Trash Free`, detail `Moves {k} files from whole groups to the Trash now and leaves {deferred} for later.` The switches at `UnlockSheet.swift:~133–165` and `UnlockSheetBatchOfferTests.swift:81–88` get the new arm. `AppState.offeredFreeDedupeBatch` is `freeBatchOffer(remaining:)` when the dedupe refusal is `.allowanceSpent` with `remaining > 0`; `AppState.runOfferedFreeDedupeBatch()` dismisses the refusal and sets `wantsFreeBatchConfirmation = true`; `DeduplicateView` reacts by preparing the batch plan and opening the same confirmation dialog. Nothing is moved to the Trash without that dialog.

## C-14 Fixture for M2 renders (WP-13)

`UITestScenario.deduplicateReviewLanes` (metered, 1180×820): 6 `.exactDuplicate` clusters of 3 members (annotation `.high`, members sharing one `FileIdentity` in the mock snapshot), the first 2 of them approved by the factory with `acceptSuggestionsForCluster`; 3 `.nearDuplicate` clusters with `.high`; 5 `.nearDuplicate` with `.medium`; the dedupe ledger at 98 used, so the reviewed plan (4 files) exceeds the 2 remaining and the free-removal footer renders. `MockDeduplicateEngine` gets an optional per-path identity override for this scenario only; the existing scenarios keep their current identities.

---

# Milestone 3 — Guided first job

## C-20 Folder size estimate — `ui/Sources/ChronoframeCore/FolderSizeEstimator.swift` (WP-21, new, read-only)

```swift
public struct FolderSizeEstimate: Equatable, Sendable {
    public let fileCount: Int
    public let totalBytes: Int64
    public let isComplete: Bool     // false when cancelled or any entry could not be read
}
public enum FolderSizeEstimator {
    public static func estimate(root: URL, isCancelled: @Sendable () -> Bool = { false }) -> FolderSizeEstimate?
}
```
Regular files only, by `FileManager` enumerator with `.skipsHiddenFiles` and `.skipsPackageDescendants`; symbolic links are skipped, never followed (INV-15); nothing is opened, created or modified. Checks `isCancelled` every 500 entries. nil when the root cannot be enumerated at all. It counts every regular file, so copy says "files", never "photos".

## C-21 Year/Month for new people — `ui/Sources/ChronoframeAppCore/Stores/PreferencesStore.swift:196–197` (WP-21)

When no `folderStructure` value is stored: `.yyyyMMDD` if the defaults show prior use (a non-empty `lastManualDestinationPath`, `lastManualSourcePath` or `manualSourceItemPaths`, or any key with the `bookmark.` or `history.destination.` prefix), otherwise `.yyyyMM`. The resolved value is written once so it never flips later. A stored value is never changed. `FolderStructure.default`, the CLI and App Intents are not edited. `UITestAppStateFactory` sets `.yyyyMMDD` explicitly for every existing scenario so their screens do not change.

## C-22 Opening the picker at a place — `FolderAccessService.swift` (WP-21)

`FolderAccessServicing` gains
```swift
@MainActor func chooseFolder(openingAt directory: URL, prompt: String) -> URL?
```
with a protocol-extension default that forwards to `chooseFolder(startingAt: directory.path, prompt:)` (the pattern at `:112–116`), so test conformers need no edit. `FolderAccessService` implements it for real: `panel.directoryURL` is `directory` when it exists on a local volume, otherwise the fallback `initialPanelDirectoryURL` uses for an empty path. `MockFolderAccessService` records the directory and returns its canned folder.

Also new there: `public static func realHomeDirectoryURL() -> URL`, the home directory from the password database (`getpwuid(getuid())`), falling back to `FileManager.default.homeDirectoryForCurrentUser`. In a sandboxed build the latter is the app's container; the guided places must open in the person's real Pictures, Desktop and Downloads. The person still confirms the folder in the panel; no entitlement changes.

## C-23 Guided setup (WP-22)

`ui/Sources/ChronoframeApp/Views/Setup/GuidedSetupModel.swift` (new):
```swift
enum GuidedSetupStep: Equatable { case source, destination }
enum GuidedSourcePlace: String, CaseIterable { case pictures, desktop, downloads, externalDrive, other }
enum GuidedSourceKind: Equatable { case folder, applePhotos }

struct GuidedSetupGateInputs: Equatable {
    var isEligible: Bool            // AppState.guidedSetupEligible
    var didOnboard: Bool
    var sourcePath: String
    var sourceItemCount: Int
    var destinationPath: String
    var hasHistory: Bool
    var hasProfiles: Bool
}
enum GuidedSetupGate { static func shouldShow(_ inputs: GuidedSetupGateInputs) -> Bool }   // eligible, not onboarded, everything else empty/false

struct GuidedSetupModel: Equatable {
    var step: GuidedSetupStep
    var sourceKind: GuidedSourceKind
    var sourcePath: String
    var destinationPath: String
    var isMeasuring: Bool
    var estimate: FolderSizeEstimate?
    var destinationFreeBytes: Int64?

    var title: String
    var body: String
    var measureLine: String?
    var spaceLine: String?
    var spaceIsWarning: Bool
    var primaryTitle: String
    var canContinue: Bool
    static func startingDirectory(for place: GuidedSourcePlace, home: URL) -> URL?   // Pictures, Desktop, Downloads under home; /Volumes; nil for .other
}
```
`AppState` gains `let guidedSetupEligible: Bool` (init parameter, default `true`; `UITestAppStateFactory` passes `false` for every scenario except the new `guidedFirstRun`) and, because its folder service is private:
```swift
/// Opens the picker at `directory` (nil: the default start) and, when a folder is chosen, makes it the one source folder. True when chosen.
@discardableResult func chooseSourceFolder(openingAt directory: URL?) async -> Bool
```
which calls a new `SetupCoordinator.chooseSourceFolder(openingAt: URL?) async -> Bool` (`chooseFolder(openingAt:prompt: "Choose This Folder")`, or `chooseFolder(startingAt: nil, prompt:)` for nil, then the existing `selectSourceFolder`). Like the other AppState wrappers it first calls `runCoordinator.invalidateWatchedImportContext()`.

`GuidedSetupView.swift` (new) is shown by `SetupView` in place of its current content while `GuidedSetupGate.shouldShow` is true; `.navigationTitle("Choose Folders")` stays. One question per step, single column, native controls, no illustration.

Step `source`:
- title `Where are most of your photos?`
- body `Pick one place to start. You can add more later. Chronoframe only reads this place: nothing in it is moved, renamed or deleted.`
- buttons `Pictures Folder`, `Desktop`, `Downloads`, `An External Drive`, `Somewhere Else…` (identifiers `guided.source.<rawValue>`): each calls `appState.chooseSourceFolder(openingAt: GuidedSetupModel.startingDirectory(for: place, home: FolderAccessService.realHomeDirectoryURL()))`; a chosen folder moves to step `destination`. The home directory is the person's real home (C-22), never the sandbox container.
- link `My photos are in the Apple Photos app` (identifier `guided.source.applePhotos`) → `sourceKind = .applePhotos`, step `destination`.

Step `destination`:
- title `Where should the organized copy go?`
- body, folder: `Chronoframe builds a new, organized copy there. Your originals stay exactly where they are.` Apple Photos: `Chronoframe copies your photos out of Apple Photos into this folder. Your Photos library is never changed.`
- measure line (folder only): `Measuring your folder…`; complete `Your folder holds about {size} in {count} files.`; incomplete `Your folder holds at least {size}.`; nil `Chronoframe could not measure this folder. Space is checked again before copying.` The estimate runs off the main actor and is cancelled when the step is left.
- button `Choose a Folder…` (identifier `guided.destination.choose`) → `appState.chooseDestinationFolder()` unchanged, including its conflict handling.
- space line once a destination is set, free bytes from `PhotosExportExecutor.liveFreeSpace(at:)`: unknown `Free space on this drive is unknown.`; free below the estimate (warning tone, never blocking) `{free} free here, and your folder holds about {size}. It may not all fit. Pick a bigger drive, or continue: the copy pauses safely if space runs out.`; otherwise `{free} free here. That is enough for about {size} (estimate, checked again when the copy starts).`; Apple Photos or no estimate: `{free} free here.`
- primary, folder: `Look at My Photos` (identifier `guided.start`) → `didOnboard = true`, `await appState.startPreview()`. Under it: `Nothing is copied in this step. A very large collection can take 5 to 15 minutes to read.` Apple Photos: `Choose Photos to Copy` → `didOnboard = true`, `appState.navigate(to: .photos)`.
- `Back` returns to step `source`.

Every step has the link `Use the full setup screen` (identifier `guided.useFullSetup`) → `didOnboard = true`.

`UITestScenario.guidedFirstRun` (1180×820, route `.organize(.setup)`, empty stores, `guidedSetupEligible: true`). Because `@AppStorage("didOnboard")` reads `UserDefaults.standard`, `GuidedSetupView` and `SetupView` take the flag through a binding the render test can supply; production passes the `@AppStorage` binding.

## C-24 Reading reassurance (WP-23)

`RunWorkspaceModel.heroState` for a running preview: the message gains the sentence `Chronoframe is only reading. Nothing is copied yet, and you can keep using your Mac.` Nothing else in that state changes.

## C-25 Photos and the folder picture on the preview (WP-21 Core part, WP-23)

Core, `CopyPlanBuilder.dateHistogram(from:namingRules:)` (`:270–296`): `samplePathLimit` becomes 12, and a bucket's samples are taken from transfers with `isDuplicate == false` first, then from exact copies only if fewer than 12 were found. Counts are unchanged.

`RunTimelineView`: when the preview is ready and nothing is selected, select the newest dated bucket (never `Unknown`) once, so its photos are visible on arrival. The selected-bucket panel shows `{Month Year}: {count} photos and videos`, the sample thumbnails (up to 12, existing loader) and the caption `A sample from this month.`

`ui/Sources/ChronoframeApp/Views/Run/LayoutPictureModel.swift` (new, pure):
```swift
struct LayoutPictureCard: Equatable, Identifiable {
    var id: FolderStructure { structure }
    let structure: FolderStructure
    let title: String            // FolderLayoutPresentation.title(structure)
    let lines: [String]          // real folders, newest first, at most 6 lines, e.g. "2026/", "  10/  · 212", "  09/  · 148"
    let footer: String           // .yyyy "{years} folders"; .yyyyMM "{months} folders"; .yyyyMMDD "One folder for each day"
    let isSelected: Bool
}
enum LayoutPictureModel {
    static let offered: [FolderStructure] = [.yyyyMM, .yyyyMMDD, .yyyy]
    static func cards(newFilesByMonth: [String: Int], selected: FolderStructure) -> [LayoutPictureCard]
}
```
Folder names follow `FolderLayoutPresentation.exampleRelativePath` (numeric month folders). Counts come from `metrics.newFilesByMonth` (new files that land in that month folder, sidecars included), not from the histogram, whose counts include exact copies that go to the Duplicate folder. Undated files are left out. For `.yyyyMMDD` the lines show months with a third-level line `    one folder per day`. When `newFilesByMonth` is empty the section is not shown.

`RunLayoutPictureSection.swift` (new), shown on the ready preview under the timeline: title `How your library will be arranged`, the three cards as selectable buttons (identifiers `layoutPicture.<rawValue>`), caption `You can change this later with Reorganize, which needs the unlock.` and, when `metrics.duplicateCount > 0`, a second caption `{duplicateCount} exact copies go to a separate Duplicate folder.` Selecting a different card sets `preferencesStore.folderStructure` and calls `await appState.startPreview()`; disabled while a run is in progress. When the current layout is `.yyyyMonEvent` or `.flat`, the section shows one line instead of cards: `Layout: {title}. Change it in Settings.`

`RunWorkspaceShell` overview tab (`RunSectionViews.swift:410–423`): for `.dryRunFinished` only, `RunSnapshotPanel` and `RunArtifactsPanel` sit inside a `DisclosureGroup("Details")` that starts collapsed (identifier `runDetailsDisclosure`). Every other status is unchanged.

## C-26 Documentation (WP-06, WP-14, WP-24)

`docs/QUICK_START.md`, `docs/FAQ.md`, `README.md` and `docs/SAFETY_AND_RECOVERY.md` describe only what a milestone built: the accounted-for line and Undo button; the free month and what the free allowance covers; identical-first review and the keep rule; the two-question start and the Year/Month default for new people. No claim about speed beyond the existing "5 to 15 minutes" wording. No "safe to delete" wording.
