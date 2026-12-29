#if canImport(ChronoframeCore)
import ChronoframeCore
#endif
import Combine
import Foundation

/// What is still waiting in one review lane: unreviewed groups, and the files
/// and bytes the planner would remove if the suggestions were accepted.
public struct DeduplicateLaneSummary: Equatable, Sendable {
    public let groups: Int
    public let files: Int
    public let bytes: Int64
}

public struct DeduplicateProtectionBlock: Equatable, Sendable {
    public let problems: [DeduplicateFolderRulesProblem]
}

@MainActor
public final class DeduplicateSessionStore: ObservableObject {
    public enum Status: Sendable, Equatable {
        case idle
        case scanning
        case readyToReview
        case committing
        case completed
        /// In-flight restore of a previous dedupe receipt. Distinct from
        /// `.committing` so the UI can show "Restoring N files from
        /// Trash…" instead of mistaking an empty cluster list for an
        /// empty scan.
        case reverting
        /// Restore finished. Distinct from `.completed` so the UI can
        /// say "Restored N files" instead of "Removed N photos".
        case reverted
        case failed(String)
    }

    @Published public private(set) var status: Status = .idle {
        didSet {
            if oldValue == .committing && status != .committing { applyQueuedFolderRules() }
        }
    }
    /// Set when a commit was refused rather than broken (free-trial step 5).
    ///
    /// The dedupe workspace has its own store, so a refusal here has to be
    /// surfaced here — `AppState` reads both this and `RunSessionStore`'s to
    /// decide whether to present the unlock sheet. Without it a refused
    /// cleanup reads as "Deduplicate failed" and offers no way to unlock.
    @Published public private(set) var lastRefusal: TrialAuthorizationRefusal?
    @Published public private(set) var currentPhase: DeduplicatePhase?
    @Published public private(set) var phaseCompleted: Int = 0
    @Published public private(set) var phaseTotal: Int = 0
    @Published public private(set) var clusters: [DuplicateCluster] = [] {
        didSet { cachedReviewedPlan = nil }
    }
    @Published public private(set) var summary: DeduplicateSummary? {
        didSet { cachedReviewedPlan = nil }
    }
    @Published public private(set) var commitSummary: DeduplicateCommitSummary?
    /// The engine could not save the record of this cleanup. Its failure count then includes the
    /// record, so it is not a count of files that were not moved.
    @Published public private(set) var commitRecordIsIncomplete = false
    /// Called once a restore's stream has ended, so the folder lock is released
    /// and History can be read again. nil by default.
    public var onRevertFinished: (@MainActor () -> Void)?
    /// The same for a cleanup: its stream has ended, so History can show its receipt.
    public var onCommitFinished: (@MainActor () -> Void)?
    /// Called when a cleanup is added to the recent folders, while the folder's
    /// security scope is still open.
    public var onRunRecorded: (@MainActor (_ folderPath: String, _ records: [DeduplicateFolderHistoryRecord]) -> Void)?

    /// A recent folder was opened where it was moved or renamed to.
    public func moveRunHistoryFolder(from oldPath: String, to newPath: String) {
        runHistory = runHistoryStore.moveRecord(from: oldPath, to: newPath)
    }
    @Published public private(set) var lastErrorMessage: String?
    @Published public private(set) var issues: [DeduplicateIssue] = []
    @Published public private(set) var preparedCommitPlan: DeduplicationPlan?
    @Published public private(set) var runHistory: [DeduplicateFolderHistoryRecord]
    @Published public var decisions: DedupeDecisions = DedupeDecisions() {
        didSet { cachedReviewedPlan = nil }
    }
    @Published public var approvedClusterIDs: Set<DuplicateCluster.ID> = [] {
        didSet {
            cachedReviewedPlan = nil
            recomputeLaneSummaries()
        }
    }
    @Published public private(set) var laneSummaries: [DeduplicateReviewLane: DeduplicateLaneSummary] = [:]
    @Published public var wantsFreeBatchConfirmation: Bool = false
    /// Files a free removal left for later, set when that batch is prepared and kept
    /// until the next scan or an ordinary prepare. The summary reads it, so it survives
    /// the Deduplicate view being rebuilt while the commit runs.
    @Published public private(set) var freeBatchDeferredFileCount: Int?
    /// Set when a saved review was restored after a scan; cleared by `reset()` and `startScan`.
    @Published public private(set) var restoredReview: DeduplicateReviewRestoration?
    /// The saved review for the idle card; refreshed by `refreshSavedReview(folderPath:)`.
    @Published public private(set) var savedReviewForCurrentFolder: DeduplicateReviewSnapshot?
    /// Written by the view; captured into the saved review as the current position.
    @Published public var reviewFocusClusterID: UUID?
    public weak var undoManager: UndoManager?
    /// Non-nil means a protected-folder rule could not be honored: no removal plan, no commit (C-06).
    @Published public private(set) var protectionBlock: DeduplicateProtectionBlock? {
        didSet { cachedReviewedPlan = nil }
    }

    private func registerUndo(
        oldDecisions: DedupeDecisions,
        oldApproved: Set<DuplicateCluster.ID>,
        oldKeptWhole: Set<DuplicateCluster.ID>,
        actionName: String
    ) {
        guard let undoManager = undoManager else { return }
        let currentDecisions = decisions
        let currentApproved = approvedClusterIDs
        let currentKeptWhole = keptWholeClusterIDs
        undoManager.registerUndo(withTarget: self) { target in
            // UndoManager invokes handlers synchronously on the thread where
            // undo/redo was requested. This store and its manager are owned by
            // the main actor, so preserve synchronous undo semantics while
            // making that isolation guarantee explicit to Swift 6.
            MainActor.assumeIsolated {
                target.decisions = oldDecisions
                target.approvedClusterIDs = oldApproved
                target.keptWholeClusterIDs = oldKeptWhole
                // A snapshot from before a folder was protected may still say Delete.
                target.reconcileProtectedDecisions()
                target.registerUndo(
                    oldDecisions: currentDecisions,
                    oldApproved: currentApproved,
                    oldKeptWhole: currentKeptWhole,
                    actionName: actionName
                )
                target.scheduleSave()
            }
        }
        if !undoManager.isUndoing {
            undoManager.setActionName(actionName)
        }
    }

    @Published public private(set) var isCancelling = false

    /// Undo closures capture one scan's decisions and group IDs; they must not outlive it.
    private func discardUndoHistory() {
        undoManager?.removeAllActions(withTarget: self)
    }

    private let engine: any DeduplicateEngine
    private let runHistoryStore: any DeduplicateRunHistoryStoring
    private var streamTask: Task<Void, Never>?
    private var securityScope: SecurityScopedFolderAccess?
    /// Monotonic token: each new stream task captures the current epoch.
    /// `cancelStream` bumps it, so any event hopping back onto MainActor
    /// from a cancelled or replaced task is dropped silently.
    private var currentRunEpoch: UInt64 = 0
    /// Configuration of the most recent scan. Captured so plan previews
    /// (footer counts, recoverable bytes) and the actual commit always
    /// agree on which pair-as-unit toggles + similarity thresholds were
    /// in effect when the clusters were produced.
    private var lastScanConfiguration: DeduplicateConfiguration? {
        didSet { cachedReviewedPlan = nil }
    }
    /// The protected folders last applied by `applyFolderRules`. Kept apart from
    /// `lastScanConfiguration` so `isProtected` holds before any scan has started; the
    /// protection in force is the union of the two, never less than either (C-06).
    private var appliedProtectedFolders: [String] = [] {
        didSet { cachedReviewedPlan = nil }
    }
    /// Folder rules received while a commit runs; applied when it finishes (C-06 item 6).
    private var queuedFolderRules: (rules: ResolvedDeduplicateFolderRules, rootPath: String?)?
    /// True while the prepared commit plan is a free removal batch.
    private var preparedPlanIsFreeBatch = false
    /// A plan the person was shown for confirmation was discarded because the protected folders
    /// changed. A commit must not quietly build a different plan in its place: the person confirmed
    /// the old one. Cleared when a plan is prepared again, discarded on purpose, or the review ends.
    public private(set) var confirmedPlanWasInvalidated = false
    private var freeBatchOfferCache: (
        decisions: DedupeDecisions,
        approvedClusterIDs: Set<DuplicateCluster.ID>,
        remaining: Int,
        offer: FreeDedupeBatch?
    )?
    /// Counts planner runs behind `freeBatchOffer(remaining:)`; lets tests see the cache hold.
    private(set) var freeBatchOfferComputationCount = 0
    /// True while an `engine.revert(...)` stream is being consumed.
    /// `consumeCommit`'s `.complete` arm uses this to land in
    /// `.reverted` instead of `.completed`.
    private var isHandlingRevert = false
    /// Configuration used by the current forward commit. Captured so the
    /// persisted folder-history entry records the folder the user actually
    /// deduplicated, even if preferences change while commit is in-flight.
    private var activeCommitConfiguration: DeduplicateConfiguration?

    private let reviewSnapshotStore: any DeduplicateReviewSnapshotStoring
    private let now: @Sendable () -> Date
    private let saveDebounceNanoseconds: UInt64
    private var saveTask: Task<Void, Never>?
    /// True once the user has acted on (or restored) the current review. Untouched
    /// suggestions are never saved (D-DDP-107).
    private var reviewHasUserChanges = false
    /// The folder the view asked about; `savedReviewForCurrentFolder` follows saves to it.
    private var savedReviewFolderPath: String?

    public init(
        engine: any DeduplicateEngine,
        runHistoryStore: any DeduplicateRunHistoryStoring = UserDefaultsDeduplicateRunHistoryStore(),
        reviewSnapshotStore: any DeduplicateReviewSnapshotStoring = DeduplicateReviewFileSnapshotStore(),
        now: @escaping @Sendable () -> Date = Date.init,
        saveDebounceNanoseconds: UInt64 = 500_000_000
    ) {
        self.engine = engine
        self.runHistoryStore = runHistoryStore
        self.runHistory = runHistoryStore.load()
        self.reviewSnapshotStore = reviewSnapshotStore
        self.now = now
        self.saveDebounceNanoseconds = saveDebounceNanoseconds
    }

    /// The destination folder of the currently loaded scan/review, if any.
    public var activeScanDestinationPath: String? {
        lastScanConfiguration?.destinationPath
    }

    /// The protected folders last applied by `applyFolderRules`, for callers
    /// checking whether a newly resolved rule set actually differs.
    public var currentAppliedProtectedFolders: [String] {
        appliedProtectedFolders
    }

    public var isWorking: Bool {
        switch status {
        case .scanning, .committing, .reverting: return true
        default: return false
        }
    }

    // MARK: - Protected folders (C-06)

    /// The protected folders in force: the scan configuration's list plus the last applied
    /// one, never less than either.
    private var effectiveProtectedFolders: [String] {
        var folders = lastScanConfiguration?.protectedFolders ?? []
        for folder in appliedProtectedFolders where !folders.contains(folder) {
            folders.append(folder)
        }
        return folders
    }

    /// The scan configuration carrying the protection in force. Every plan entry point
    /// builds from this, so none can use a copy captured at scan time.
    private var protectedScanConfiguration: DeduplicateConfiguration? {
        guard var configuration = lastScanConfiguration else { return nil }
        configuration.protectedFolders = effectiveProtectedFolders
        return configuration
    }

    /// The matcher for `effectiveProtectedFolders`, built once per change of the list: the review
    /// asks per member (rows, stars, setters) and standardizing every entry each time was wasted work.
    private var protection: DeduplicationProtection {
        let folders = effectiveProtectedFolders
        if let cached = cachedProtection, cached.folders == folders { return cached }
        let built = DeduplicationProtection(folders: folders)
        cachedProtection = built
        protectionBuildCount += 1
        return built
    }
    private var cachedProtection: DeduplicationProtection?
    /// Counts matcher builds; lets tests see the cache hold and follow a rules change.
    private(set) var protectionBuildCount = 0

    /// True for a file inside a protected folder.
    public func isProtected(path: String) -> Bool {
        protection.contains(path)
    }

    /// The protected folder (absolute path) a file is in, for naming it to the person; nil when the
    /// file is in none, including a member kept only because its partner or sidecar is protected.
    public func protectedFolder(containing path: String) -> String? {
        protection.matchingFolder(for: path)
    }

    /// True for a file the plan will keep because of protection: one inside a protected folder, and
    /// a group member whose paired file (RAW and JPEG, Live Photo) or sidecar is protected, or that
    /// shares a protected sidecar's owner. The extra members come from the planner itself
    /// (`DeduplicationPlanner.protectedKeepPaths`), so the review and the plan cannot disagree. Such
    /// a member reads Keep and its Delete choice is disabled.
    public func isKeptByProtection(path: String) -> Bool {
        protection.contains(path) || protectedKeepPaths.contains(path)
    }

    /// The planner's forced-Keep set for the groups in hand. Rebuilt only when the groups, the scan's
    /// snapshot, the protected folders or the pair toggles change; the review asks per member.
    private var protectedKeepPaths: Set<String> {
        guard !protection.isEmpty, let configuration = protectedScanConfiguration else { return [] }
        let key = ProtectedKeepKey(
            clusterCount: clusters.count,
            lastClusterID: clusters.last?.id,
            snapshotID: summary?.scanSnapshot.generationID,
            folders: protection.folders,
            rawJpegAsUnit: configuration.treatRawJpegPairsAsUnit,
            livePhotoAsUnit: configuration.treatLivePhotoPairsAsUnit
        )
        if let cached = cachedProtectedKeep, cached.key == key { return cached.paths }
        let paths = DeduplicationPlanner.protectedKeepPaths(
            in: clusters,
            configuration: configuration,
            snapshot: summary?.scanSnapshot ?? DeduplicateScanSnapshot()
        )
        cachedProtectedKeep = (key, paths)
        return paths
    }

    private struct ProtectedKeepKey: Equatable {
        let clusterCount: Int
        let lastClusterID: DuplicateCluster.ID?
        let snapshotID: UUID?
        let folders: [String]
        let rawJpegAsUnit: Bool
        let livePhotoAsUnit: Bool
    }
    private var cachedProtectedKeep: (key: ProtectedKeepKey, paths: Set<String>)?

    /// The star in the review: the protected copies of an exact, automatically eligible
    /// group that has one, otherwise the clusterer's pick.
    public func isSuggestedKeeper(_ member: PhotoCandidate, in cluster: DuplicateCluster) -> Bool {
        if cluster.kind == .exactDuplicate,
           DeduplicationPlanner.isAutomaticCommitEligible(cluster),
           cluster.members.contains(where: { isProtected(path: $0.path) }) {
            return isProtected(path: member.path)
        }
        return cluster.suggestedKeeperIDs.prefix(1).contains(member.id)
    }

    /// Called on every rules change and at scan start. During a commit the change waits
    /// until the commit finishes and never alters the running commit.
    /// When `rootPath` is supplied and a scan/review is active for a different folder,
    /// the update is ignored so another folder's rules can never clear an active review's
    /// protection or fail-closed block (INV-35).
    public func applyFolderRules(
        _ resolved: ResolvedDeduplicateFolderRules,
        forRoot rootPath: String? = nil
    ) {
        guard status != .committing else {
            // Another folder's rules never replace the update waiting for this review.
            guard !isForAnotherFolder(rootPath) else { return }
            queuedFolderRules = (resolved, rootPath)
            return
        }
        installFolderRules(resolved, forRoot: rootPath)
    }

    private func isForAnotherFolder(_ rootPath: String?) -> Bool {
        guard let rootPath, let scanRoot = lastScanConfiguration?.destinationPath else { return false }
        return !Self.sameFolderPath(rootPath, scanRoot)
    }

    /// Resets any non-committing review/scan whose scanned root no longer matches
    /// `newDestinationPath` (INV-35). Never interrupts an in-flight commit or revert.
    public func resetIfDestinationChanged(to newDestinationPath: String) {
        guard status != .committing, status != .reverting else { return }
        guard let scanRoot = lastScanConfiguration?.destinationPath else { return }
        guard !Self.sameFolderPath(scanRoot, newDestinationPath) else { return }
        reset()
    }

    private func applyQueuedFolderRules() {
        guard let queued = queuedFolderRules else { return }
        queuedFolderRules = nil
        installFolderRules(queued.rules, forRoot: queued.rootPath)
    }

    private func installFolderRules(
        _ resolved: ResolvedDeduplicateFolderRules,
        forRoot rootPath: String?
    ) {
        guard !isForAnotherFolder(rootPath) else { return }
        queuedFolderRules = nil
        appliedProtectedFolders = resolved.protectedFolders
        lastScanConfiguration?.protectedFolders = resolved.protectedFolders
        protectionBlock = resolved.problems.isEmpty ? nil : DeduplicateProtectionBlock(problems: resolved.problems)
        // A plan frozen under the old protection is never committed.
        if preparedCommitPlan != nil {
            discardPreparedCommitPlan()
            confirmedPlanWasInvalidated = true
        }
        reconcileProtectedDecisions()
        freeBatchOfferCache = nil
        recomputeLaneSummaries()
    }

    public static func sameFolderPath(_ lhs: String, _ rhs: String) -> Bool {
        let trimmedLHS = lhs.trimmingCharacters(in: .whitespacesAndNewlines)
        let trimmedRHS = rhs.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmedLHS.isEmpty || trimmedRHS.isEmpty {
            return trimmedLHS == trimmedRHS
        }
        let normalizedLHS = URL(fileURLWithPath: trimmedLHS)
            .standardizedFileURL
            .path
            .precomposedStringWithCanonicalMapping
            .lowercased()
        let normalizedRHS = URL(fileURLWithPath: trimmedRHS)
            .standardizedFileURL
            .path
            .precomposedStringWithCanonicalMapping
            .lowercased()
        return normalizedLHS == normalizedRHS
    }

    /// Every Delete on a protected path becomes Keep; approvals are left as they are. Decisions
    /// follow the rule, so this registers no undo step: undoing it would put Delete back on files
    /// the folder rule still protects (D-PRF-139).
    private func reconcileProtectedDecisions() {
        let protectedDeletes = decisions.byPath.filter { $0.value == .delete && isKeptByProtection(path: $0.key) }
        guard !protectedDeletes.isEmpty else { return }
        var byPath = decisions.byPath
        for path in protectedDeletes.keys {
            byPath[path] = .keep
        }
        decisions = DedupeDecisions(byPath: byPath, pairKeepOverrides: decisions.pairKeepOverrides)
        scheduleSave()
    }

    /// The deletion plan the executor would build for the current
    /// decisions + clusters + active scan configuration. Drives the
    /// commit footer's pending-count + recoverable-bytes display, so the
    /// preview matches what actually happens (including pair-expanded
    /// partners that aren't cluster members).
    public func currentDeletionPlan() -> DeduplicationPlan {
        guard protectionBlock == nil, let configuration = protectedScanConfiguration else {
            return DeduplicationPlan(items: [])
        }
        let withSuggestions = applySuggestionsToDecisions()
        return DeduplicationPlanner.plan(
            decisions: withSuggestions,
            clusters: clusters,
            configuration: configuration,
            snapshot: summary?.scanSnapshot ?? DeduplicateScanSnapshot()
        )
    }

    public var totalRecoverableBytes: Int64 {
        currentDeletionPlan().totalBytes
    }

    public var pendingDeleteCount: Int {
        currentDeletionPlan().count
    }

    /// Clusters the user explicitly approved or changed. Scan completion
    /// pre-populates suggested decisions for preview/commit math, but those
    /// suggestions are not the same as a human-reviewed group.
    public var reviewedClusters: [DuplicateCluster] {
        clusters.filter { approvedClusterIDs.contains($0.id) }
    }

    /// Members of groups the person has not reviewed. A reviewed group's pair
    /// fan-out never reaches them: their own group decides when it is reviewed.
    private var unreviewedMemberPaths: Set<String> {
        let approved = approvedClusterIDs
        return Set(clusters.lazy.filter { !approved.contains($0.id) }.flatMap { $0.members.lazy.map(\.path) })
    }

    /// The reviewed plan for display, which the review asks for on every render. Every stored
    /// value the planner is given (`decisions`, `approvedClusterIDs`, `clusters`, `summary`, the
    /// scan configuration, the protected folders and the protection block) clears it in `didSet`.
    /// Not published: filling it during a render changes nothing a view observes.
    private var cachedReviewedPlan: DeduplicationPlan?
    /// Counts planner runs behind the reviewed plan; lets tests see the stored plan hold.
    private(set) var reviewedPlanBuildCount = 0

    /// Deletion plan scoped to reviewed clusters only.
    public func reviewedDeletionPlan() -> DeduplicationPlan {
        cachedReviewedPlan ?? buildReviewedDeletionPlan()
    }

    /// Always runs the planner. What a confirmation shows and a commit removes comes from here,
    /// never from the stored copy.
    private func buildReviewedDeletionPlan() -> DeduplicationPlan {
        guard protectionBlock == nil, let configuration = protectedScanConfiguration else {
            return DeduplicationPlan(items: [])
        }
        reviewedPlanBuildCount += 1
        let plan = DeduplicationPlanner.plan(
            decisions: decisions,
            clusters: reviewedClusters,
            configuration: configuration,
            snapshot: summary?.scanSnapshot ?? DeduplicateScanSnapshot(),
            fanoutProtectedPaths: unreviewedMemberPaths
        )
        cachedReviewedPlan = plan
        return plan
    }

    /// What the footer reports as kept because of protected folders (INV-35): the files the reviewed
    /// plan would remove with no folder protected, and keeps with these folders protected. The
    /// planner's own `protectedKeptCount` counts only Deletes it refused, and the suggestions seeded
    /// at scan completion already read Keep on protected files, so it reports none after Accept.
    ///
    /// Display only: what is committed stays `reviewedDeletionPlan()`. "No folder protected" keeps
    /// every choice the person made and re-reads each decision that is still the suggestion as the
    /// unprotected suggestion. The Keeps of a Keep All group are the person's choice, not protection.
    ///
    /// Pass `reviewedPlan` when the caller already built `reviewedDeletionPlan()`.
    public func reviewedProtectionKeptCount(reviewedPlan: DeduplicationPlan? = nil) -> Int {
        guard protectionBlock == nil, !protection.isEmpty, let configuration = protectedScanConfiguration else {
            return 0
        }
        let snapshot = summary?.scanSnapshot ?? DeduplicateScanSnapshot()
        let key = ProtectionKeptCountKey(
            decisions: decisions,
            approvedClusterIDs: approvedClusterIDs,
            keptWholeClusterIDs: keptWholeClusterIDs,
            snapshotID: snapshot.generationID,
            folders: protection.folders
        )
        if let cached = cachedProtectionKeptCount, cached.key == key { return cached.count }

        let basis = ProtectedKeepKey(
            clusterCount: clusters.count,
            lastClusterID: clusters.last?.id,
            snapshotID: snapshot.generationID,
            folders: protection.folders,
            rawJpegAsUnit: configuration.treatRawJpegPairsAsUnit,
            livePhotoAsUnit: configuration.treatLivePhotoPairsAsUnit
        )
        if protectionKeptCounter?.basis != basis {
            protectionKeptCounter = (basis, DeduplicateProtectionKeptCounter(
                clusters: clusters,
                configuration: configuration,
                snapshot: snapshot,
                protection: protection
            ))
        }
        let count = protectionKeptCounter?.counter.count(
            reviewedPlan: reviewedPlan ?? reviewedDeletionPlan(),
            decisions: decisions,
            approvedClusterIDs: approvedClusterIDs,
            keptWholeClusterIDs: keptWholeClusterIDs
        ) ?? 0
        cachedProtectionKeptCount = (key, count)
        return count
    }

    private var protectionKeptCounter: (basis: ProtectedKeepKey, counter: DeduplicateProtectionKeptCounter)?
    /// Groups the kept count has planned; lets tests see a decision does not replan the review.
    var protectionKeptPlannedClusterCount: Int {
        protectionKeptCounter?.counter.plannedClusterCount ?? 0
    }

    private struct ProtectionKeptCountKey: Equatable {
        let decisions: DedupeDecisions
        let approvedClusterIDs: Set<DuplicateCluster.ID>
        let keptWholeClusterIDs: Set<DuplicateCluster.ID>
        let snapshotID: UUID
        let folders: [String]
    }
    private var cachedProtectionKeptCount: (key: ProtectionKeptCountKey, count: Int)?
    /// Groups the person used Keep All on in this scan.
    private var keptWholeClusterIDs: Set<DuplicateCluster.ID> = []

    /// Freezes the exact plan shown by the destructive confirmation dialog.
    /// The same value is later passed to the engine without recomputation.
    ///
    /// While a commit is running this freezes nothing and returns the current plan:
    /// the commit reads the free-batch flag when it completes, so a prepare then
    /// would change what that commit does to the saved review.
    @discardableResult
    public func prepareReviewedCommitPlan() -> DeduplicationPlan {
        guard status != .committing else { return reviewedDeletionPlan() }
        return freezeReviewedCommitPlan()
    }

    private func freezeReviewedCommitPlan() -> DeduplicationPlan {
        let plan = buildReviewedDeletionPlan()
        confirmedPlanWasInvalidated = false
        preparedCommitPlan = plan
        preparedPlanIsFreeBatch = false
        freeBatchDeferredFileCount = nil
        return plan
    }

    public func discardPreparedCommitPlan() {
        confirmedPlanWasInvalidated = false
        preparedCommitPlan = nil
        preparedPlanIsFreeBatch = false
        freeBatchDeferredFileCount = nil
    }

    /// File count of the frozen plan the confirmation dialog shows.
    public var preparedCommitCount: Int? {
        preparedCommitPlan?.count
    }

    /// The free removal batch for the reviewed groups, or nil when the whole
    /// reviewed plan fits in `remaining`. Cached: the footer asks on every render.
    public func freeBatchOffer(remaining: Int) -> FreeDedupeBatch? {
        guard protectionBlock == nil, let configuration = protectedScanConfiguration else { return nil }
        if let cache = freeBatchOfferCache,
           cache.remaining == remaining,
           cache.decisions == decisions,
           cache.approvedClusterIDs == approvedClusterIDs {
            return cache.offer
        }
        freeBatchOfferComputationCount += 1
        let offer = FreeDedupeBatchPlanner.batch(
            decisions: decisions,
            reviewedClusters: reviewedClusters,
            configuration: configuration,
            snapshot: summary?.scanSnapshot ?? DeduplicateScanSnapshot(),
            fanoutProtectedPaths: unreviewedMemberPaths,
            limit: remaining
        )
        freeBatchOfferCache = (decisions, approvedClusterIDs, remaining, offer)
        return offer
    }

    /// Freezes the free removal batch as the prepared commit plan. Nil, and no
    /// change, when there is no offer or a commit is running.
    @discardableResult
    public func prepareFreeBatchCommitPlan(remaining: Int) -> DeduplicationPlan? {
        guard status != .committing,
              let offer = freeBatchOffer(remaining: remaining) else { return nil }
        confirmedPlanWasInvalidated = false
        preparedCommitPlan = offer.plan
        preparedPlanIsFreeBatch = true
        freeBatchDeferredFileCount = offer.deferredFileCount
        return offer.plan
    }

    /// Commits delete decisions for reviewed clusters only; unreviewed clusters
    /// remain in the session untouched.
    ///
    /// Returns false, having removed nothing and kept the review, when no commit started: the
    /// protected folders are blocked, they changed after the person was shown a plan to confirm
    /// (the person confirms again), or the engine refused a plan that named a protected file
    /// (the review is then paused, `lastErrorMessage` says why).
    @discardableResult
    public func commitReviewed(
        configuration: DeduplicateConfiguration,
        securityScope: SecurityScopedFolderAccess? = nil
    ) -> Bool {
        guard !isCancelling, status != .committing, status != .reverting else {
            securityScope?.close()
            return false
        }
        guard protectionBlock == nil, !confirmedPlanWasInvalidated else {
            securityScope?.close()
            return false
        }
        // Save while the review is still open: once the status changes, a
        // pending save is refused, and a failed commit would lose it.
        flushPendingReviewSave()
        cancelStream()
        self.securityScope = securityScope
        commitSummary = nil
        commitRecordIsIncomplete = false
        lastRefusal = nil
        isHandlingRevert = false
        // Reset progress counters so the committing status view starts at a
        // clean zero rather than briefly showing leftover scan-phase totals
        // before the executor's `.started` event lands.
        phaseCompleted = 0
        phaseTotal = 0
        status = .committing
        let commitConfiguration = protectedScanConfiguration ?? configuration
        activeCommitConfiguration = commitConfiguration
        let plan = preparedCommitPlan ?? freezeReviewedCommitPlan()
        preparedCommitPlan = nil
        do {
            let stream = try engine.commit(
                plan: plan,
                configuration: commitConfiguration
            )
            let epoch = currentRunEpoch
            streamTask = Task { [weak self] in
                do {
                    for try await event in stream {
                        await MainActor.run { [weak self] in
                            guard let self, self.currentRunEpoch == epoch else { return }
                            self.consumeCommit(event)
                        }
                    }
                    await MainActor.run { [weak self] in
                        guard let self, self.currentRunEpoch == epoch else { return }
                        self.finishCancelledCommitStreamIfNeeded()
                        self.onCommitFinished?()
                    }
                } catch {
                    await MainActor.run { [weak self] in
                        guard let self, self.currentRunEpoch == epoch else { return }
                        self.applyStreamError(error)
                        self.onCommitFinished?()
                    }
                }
            }
        } catch {
            applyStreamError(error)
            if error is DeduplicateProtectionRefusal { return false }
        }
        return true
    }

    private func finishCancelledCommitStreamIfNeeded() {
        guard status == .committing || status == .reverting else { return }
        isCancelling = false
        isHandlingRevert = false
        activeCommitConfiguration = nil
        status = .idle
        closeSecurityScope()
        applyQueuedFolderRules()
    }

    /// Phase 1 finding: `.failed` was assigned for ANY thrown error,
    /// including `CancellationError`. The latter has a useless
    /// `localizedDescription` ("The operation couldn't be completed.
    /// (Swift.CancellationError error 1.)") that consumers were
    /// rendering as a user-visible failure. Treat cancellation as a
    /// clean state transition instead.
    private func applyStreamError(_ error: Error) {
        isCancelling = false
        isHandlingRevert = false
        activeCommitConfiguration = nil
        if error is CancellationError || Task.isCancelled {
            status = .idle
            lastErrorMessage = nil
            closeSecurityScope()
            applyQueuedFolderRules()
            return
        }
        if let refusal = (error as? TrialAuthorizationError)?.refusal {
            applyRefusal(refusal, message: error.localizedDescription)
            applyQueuedFolderRules()
            return
        }
        // INV-35: the engine refused a plan that named a protected file, before any lock,
        // reservation or write. Nothing was removed, so this is not a failure: back to the paused
        // review with the groups, decisions and approvals as they were.
        if error is DeduplicateProtectionRefusal {
            status = .idle
            lastErrorMessage = error.localizedDescription
            closeSecurityScope()
            applyQueuedFolderRules()
            return
        }
        status = .failed(error.localizedDescription)
        lastErrorMessage = error.localizedDescription
        closeSecurityScope()
        applyQueuedFolderRules()
    }

    /// A refused commit did not commit.
    ///
    /// T9 guarantees nothing reached the Trash and no receipt or spool was
    /// written, so this is not a failure and must not read as one.
    ///
    /// Status returns to `.idle` with the reviewed clusters left in place,
    /// which is exactly what `hasPausedReview` recognises as a paused review.
    /// So after unlocking, the customer presses Clean Up again and re-commits
    /// the plan they already approved — their review is not thrown away, and
    /// nothing is committed on their behalf.
    private func applyRefusal(_ refusal: TrialAuthorizationRefusal, message: String) {
        status = .idle
        lastRefusal = refusal
        lastErrorMessage = message
        closeSecurityScope()
    }

    /// Clear the refusal without committing anything. The reviewed plan stays
    /// paused and intact.
    public func dismissRefusal() {
        lastRefusal = nil
    }

    public var hasPausedReview: Bool {
        status == .idle && !clusters.isEmpty && lastScanConfiguration != nil
    }

    public var pausedReviewConfiguration: DeduplicateConfiguration? {
        hasPausedReview ? lastScanConfiguration : nil
    }

    public func pausedReviewMatches(configuration: DeduplicateConfiguration) -> Bool {
        pausedReviewConfiguration == configuration
    }

    /// `folderRules`, when given, are the scanned folder's resolved rules. They are installed for
    /// this scan whatever folder the session held before, so the scan never starts with another
    /// folder's protection or block (INV-35).
    public func startScan(
        configuration: DeduplicateConfiguration,
        folderRules: ResolvedDeduplicateFolderRules? = nil,
        securityScope: SecurityScopedFolderAccess? = nil
    ) {
        guard !isCancelling, status != .committing, status != .reverting else {
            securityScope?.close()
            return
        }
        flushPendingReviewSave()
        cancelStream()
        discardUndoHistory()
        self.securityScope = securityScope
        clusters = []
        summary = nil
        preparedCommitPlan = nil
        confirmedPlanWasInvalidated = false
        freeBatchDeferredFileCount = nil
        commitSummary = nil
        issues = []
        lastErrorMessage = nil
        status = .scanning
        currentPhase = nil
        phaseCompleted = 0
        phaseTotal = 0
        keptWholeClusterIDs = []
        protectionKeptCounter = nil
        cachedProtectionKeptCount = nil
        lastScanConfiguration = configuration
        decisions = DedupeDecisions(byPath: [:])
        keptWholeClusterIDs = []
        protectionKeptCounter = nil
        cachedProtectionKeptCount = nil
        approvedClusterIDs = []
        restoredReview = nil
        reviewFocusClusterID = nil
        reviewHasUserChanges = false
        if let folderRules {
            installFolderRules(folderRules, forRoot: configuration.destinationPath)
        }

        do {
            let stream = try engine.scan(configuration)
            let epoch = currentRunEpoch
            streamTask = Task { [weak self] in
                do {
                    for try await event in stream {
                        await MainActor.run { [weak self] in
                            guard let self, self.currentRunEpoch == epoch else { return }
                            self.consume(event)
                        }
                    }
                } catch {
                    await MainActor.run { [weak self] in
                        guard let self, self.currentRunEpoch == epoch else { return }
                        self.status = .failed(error.localizedDescription)
                        self.lastErrorMessage = error.localizedDescription
                        self.activeCommitConfiguration = nil
                        self.closeSecurityScope()
                    }
                }
            }
        } catch {
            status = .failed(error.localizedDescription)
            lastErrorMessage = error.localizedDescription
            activeCommitConfiguration = nil
            closeSecurityScope()
        }
    }

    public func cancel() {
        saveNow()
        if status == .committing || status == .reverting {
            guard !isCancelling else { return }
            isCancelling = true
            engine.cancelCurrentScan()
            // INV-19 & sandbox contract: do not cancel streamTask, bump epoch,
            // flip status to .idle, or close securityScope while the executor is
            // still finishing its in-flight Trash/restore unit and writing the
            // ABORTED receipt. The stream's completion clears `isCancelling` and
            // closes `securityScope`.
            return
        }
        engine.cancelCurrentScan()
        cancelStream()
        if isWorking {
            status = .idle
        }
        activeCommitConfiguration = nil
        closeSecurityScope()
    }

    /// Restore items listed in a previous dedupe audit receipt from Trash
    /// back to their original paths. Streams progress through the same
    /// commit-event channel as the forward path so the UI surface is shared.
    public func revert(
        receiptURL: URL,
        destinationRoot: String,
        securityScope: SecurityScopedFolderAccess? = nil
    ) {
        guard !isCancelling, status != .committing, status != .reverting else {
            securityScope?.close()
            return
        }
        cancelStream()
        self.securityScope = securityScope
        commitSummary = nil
        isHandlingRevert = true
        status = .reverting
        do {
            let stream = try engine.revert(receiptURL: receiptURL, destinationRoot: destinationRoot)
            let epoch = currentRunEpoch
            streamTask = Task { [weak self] in
                do {
                    for try await event in stream {
                        await MainActor.run { [weak self] in
                            guard let self, self.currentRunEpoch == epoch else { return }
                            self.consumeCommit(event)
                        }
                    }
                    await MainActor.run { [weak self] in
                        guard let self, self.currentRunEpoch == epoch else { return }
                        self.finishCancelledCommitStreamIfNeeded()
                        self.onRevertFinished?()
                    }
                } catch {
                    await MainActor.run { [weak self] in
                        guard let self, self.currentRunEpoch == epoch else { return }
                        self.applyStreamError(error)
                        self.onRevertFinished?()
                    }
                }
            }
        } catch {
            applyStreamError(error)
            onRevertFinished?()
        }
    }

    public func setDecision(
        _ decision: DedupeDecision,
        forPath path: String,
        inCluster clusterID: DuplicateCluster.ID? = nil
    ) {
        if decision == .delete && isKeptByProtection(path: path) { return }
        let oldDecisions = decisions
        let oldApproved = approvedClusterIDs
        let oldKeptWhole = keptWholeClusterIDs
        var byPath = decisions.byPath
        byPath[path] = decision
        decisions = DedupeDecisions(byPath: byPath, pairKeepOverrides: decisions.pairKeepOverrides)
        if let clusterID {
            if clusters.contains(where: { $0.id == clusterID }) {
                approvedClusterIDs.insert(clusterID)
                keptWholeClusterIDs.remove(clusterID)
            }
        } else if let cluster = clusters.first(where: { cluster in
            cluster.members.contains { $0.path == path }
        }) {
            approvedClusterIDs.insert(cluster.id)
            keptWholeClusterIDs.remove(cluster.id)
        }
        registerUndo(
            oldDecisions: oldDecisions,
            oldApproved: oldApproved,
            oldKeptWhole: oldKeptWhole,
            actionName: String(localized: "Triage Decision", bundle: Bundle.module)
        )
        scheduleSave()
    }

    public func approveCluster(_ clusterID: DuplicateCluster.ID) {
        let oldDecisions = decisions
        let oldApproved = approvedClusterIDs
        let oldKeptWhole = keptWholeClusterIDs
        approvedClusterIDs.insert(clusterID)
        registerUndo(
            oldDecisions: oldDecisions,
            oldApproved: oldApproved,
            oldKeptWhole: oldKeptWhole,
            actionName: String(localized: "Approve Group", bundle: Bundle.module)
        )
        scheduleSave()
    }

    public func acceptSuggestionsForCluster(_ cluster: DuplicateCluster) {
        let oldDecisions = decisions
        let oldApproved = approvedClusterIDs
        let oldKeptWhole = keptWholeClusterIDs
        var byPath = decisions.byPath
        for (path, decision) in acceptDecisions(for: [cluster]) {
            byPath[path] = decision
        }
        // #301: keep the person's pair keep-overrides; only the per-path choices change.
        decisions = DedupeDecisions(byPath: byPath, pairKeepOverrides: decisions.pairKeepOverrides)
        approvedClusterIDs.insert(cluster.id)
        keptWholeClusterIDs.remove(cluster.id)
        registerUndo(
            oldDecisions: oldDecisions,
            oldApproved: oldApproved,
            oldKeptWhole: oldKeptWhole,
            actionName: String(localized: "Accept Suggestion", bundle: Bundle.module)
        )
        scheduleSave()
    }

    public func keepAllInCluster(_ cluster: DuplicateCluster) {
        let oldDecisions = decisions
        let oldApproved = approvedClusterIDs
        let oldKeptWhole = keptWholeClusterIDs
        var byPath = decisions.byPath
        for member in cluster.members {
            byPath[member.path] = .keep
        }
        decisions = DedupeDecisions(byPath: byPath, pairKeepOverrides: decisions.pairKeepOverrides)
        approvedClusterIDs.insert(cluster.id)
        keptWholeClusterIDs.insert(cluster.id)
        registerUndo(
            oldDecisions: oldDecisions,
            oldApproved: oldApproved,
            oldKeptWhole: oldKeptWhole,
            actionName: String(localized: "Keep All in Group", bundle: Bundle.module)
        )
        scheduleSave()
    }

    public func deleteAllInCluster(_ cluster: DuplicateCluster) {
        let oldDecisions = decisions
        let oldApproved = approvedClusterIDs
        let oldKeptWhole = keptWholeClusterIDs
        var byPath = decisions.byPath
        for member in cluster.members {
            // INV-31: a bulk Delete never marks a protected edited variant.
            // INV-35: nor a file in a protected folder.
            byPath[member.path] = member.isProtectedEditedVariant || isKeptByProtection(path: member.path) ? .keep : .delete
        }
        // Pair keep-overrides are deliberately not carried here pending a product decision.
        decisions = DedupeDecisions(byPath: byPath)
        approvedClusterIDs.insert(cluster.id)
        keptWholeClusterIDs.remove(cluster.id)
        registerUndo(
            oldDecisions: oldDecisions,
            oldApproved: oldApproved,
            oldKeptWhole: oldKeptWhole,
            actionName: String(localized: "Delete All in Group", bundle: Bundle.module)
        )
        scheduleSave()
    }

    public func lane(for cluster: DuplicateCluster) -> DeduplicateReviewLane {
        DeduplicateReviewLane.lane(for: cluster, snapshot: summary?.scanSnapshot ?? DeduplicateScanSnapshot())
    }

    /// Accepts the suggestions for the unreviewed, automatically eligible groups
    /// of one lane. Look at each does nothing.
    public func acceptSuggestions(in lane: DeduplicateReviewLane) {
        let actionName: String
        switch lane {
        case .lookAtEach:
            return
        case .identical:
            actionName = String(localized: "Accept Identical Copies", bundle: Bundle.module)
        case .nearlyIdentical:
            actionName = String(localized: "Accept Nearly Identical", bundle: Bundle.module)
        }
        let laneClusters = clusters.filter {
            DeduplicationPlanner.isAutomaticCommitEligible($0)
                && !approvedClusterIDs.contains($0.id)
                && self.lane(for: $0) == lane
        }
        guard !laneClusters.isEmpty else { return }
        let oldDecisions = decisions
        let oldApproved = approvedClusterIDs
        let oldKeptWhole = keptWholeClusterIDs
        var byPath = decisions.byPath
        for (path, decision) in acceptDecisions(for: laneClusters) {
            byPath[path] = decision
        }
        // #301: keep the person's pair keep-overrides; only the per-path choices change.
        decisions = DedupeDecisions(byPath: byPath, pairKeepOverrides: decisions.pairKeepOverrides)
        let acceptedIDs = laneClusters.map(\.id)
        approvedClusterIDs.formUnion(acceptedIDs)
        keptWholeClusterIDs.subtract(acceptedIDs)
        registerUndo(
            oldDecisions: oldDecisions,
            oldApproved: oldApproved,
            oldKeptWhole: oldKeptWhole,
            actionName: actionName
        )
        scheduleSave()
    }

    /// Accepts the suggestions for the listed groups that are still unreviewed and
    /// automatically eligible. Any other group, including one the person skipped, is left alone.
    public func acceptSuggestions(forClusters candidates: [DuplicateCluster]) {
        let listed = candidates.filter {
            DeduplicationPlanner.isAutomaticCommitEligible($0) && !approvedClusterIDs.contains($0.id)
        }
        guard !listed.isEmpty else { return }
        let oldDecisions = decisions
        let oldApproved = approvedClusterIDs
        let oldKeptWhole = keptWholeClusterIDs
        var byPath = decisions.byPath
        for (path, decision) in acceptDecisions(for: listed) {
            byPath[path] = decision
        }
        decisions = DedupeDecisions(byPath: byPath, pairKeepOverrides: decisions.pairKeepOverrides)
        let acceptedIDs = listed.map(\.id)
        approvedClusterIDs.formUnion(acceptedIDs)
        keptWholeClusterIDs.subtract(acceptedIDs)
        registerUndo(
            oldDecisions: oldDecisions,
            oldApproved: oldApproved,
            oldKeptWhole: oldKeptWhole,
            actionName: String(localized: "Accept Nearly Identical", bundle: Bundle.module)
        )
        scheduleSave()
    }

    /// Reviewed groups in which every member is marked Delete.
    public var fullyMarkedClusterIDs: Set<DuplicateCluster.ID> {
        Set(reviewedClusters.filter { cluster in
            !cluster.members.isEmpty && cluster.members.allSatisfy { decisions.byPath[$0.path] == .delete }
        }.map(\.id))
    }

    public func pauseReview() {
        guard status == .readyToReview, !clusters.isEmpty else { return }
        saveNow()
        cancelStream()
        status = .idle
        currentPhase = nil
        phaseCompleted = 0
        phaseTotal = 0
        keptWholeClusterIDs = []
        protectionKeptCounter = nil
        cachedProtectionKeptCount = nil
        activeCommitConfiguration = nil
    }

    public func resumePausedReview(securityScope: SecurityScopedFolderAccess? = nil) {
        guard hasPausedReview else {
            securityScope?.close()
            return
        }
        if let securityScope {
            closeSecurityScope()
            self.securityScope = securityScope
        }
        status = .readyToReview
        currentPhase = nil
        phaseCompleted = 0
        phaseTotal = 0
        keptWholeClusterIDs = []
        protectionKeptCounter = nil
        cachedProtectionKeptCount = nil
        commitSummary = nil
        lastErrorMessage = nil
    }

    public func reset() {
        // INV-19 & sandbox contract: a commit or revert (cancelled or not) owns the stream, the
        // epoch and the security scope until its stream finishes; tearing them down here would
        // drop the completion that clears `isCancelling` and close the scope under the executor.
        guard status != .committing, status != .reverting else { return }
        saveNow()
        reviewHasUserChanges = false
        engine.cancelCurrentScan()
        cancelStream()
        discardUndoHistory()
        clusters = []
        summary = nil
        preparedCommitPlan = nil
        confirmedPlanWasInvalidated = false
        freeBatchDeferredFileCount = nil
        commitSummary = nil
        issues = []
        lastErrorMessage = nil
        status = .idle
        currentPhase = nil
        phaseCompleted = 0
        phaseTotal = 0
        keptWholeClusterIDs = []
        protectionKeptCounter = nil
        cachedProtectionKeptCount = nil
        lastScanConfiguration = nil
        queuedFolderRules = nil
        isHandlingRevert = false
        activeCommitConfiguration = nil
        decisions = DedupeDecisions(byPath: [:])
        approvedClusterIDs = []
        restoredReview = nil
        reviewFocusClusterID = nil
        closeSecurityScope()
    }

    /// Writes any pending review change now. Called on app termination.
    public func flushPendingReviewSave() {
        saveTask?.cancel()
        saveTask = nil
        saveNow()
    }

    public func refreshSavedReview(folderPath: String) {
        savedReviewFolderPath = folderPath
        savedReviewForCurrentFolder = reviewSnapshotStore.load(folderPath: folderPath)
    }

    public func discardSavedReview(folderPath: String) {
        reviewSnapshotStore.remove(folderPath: folderPath)
        savedReviewForCurrentFolder = nil
    }

    public var hasRestoredChanges: Bool {
        (restoredReview?.changedGroupCount ?? 0) > 0 || (restoredReview?.droppedDecisionCount ?? 0) > 0
    }

    // MARK: - Private

    private func cancelStream() {
        streamTask?.cancel()
        streamTask = nil
        currentRunEpoch &+= 1
        closeSecurityScope()
    }

    private func closeSecurityScope() {
        securityScope?.close()
        securityScope = nil
    }

    /// A review is open or paused; the only states a save may be written from.
    private var isReviewable: Bool {
        status == .readyToReview || (status == .idle && hasPausedReview)
    }

    private func scheduleSave() {
        // Undo and redo closures can fire after the review is gone (D-DDP-127).
        guard isReviewable else { return }
        reviewHasUserChanges = true
        saveTask?.cancel()
        let delay = saveDebounceNanoseconds
        saveTask = Task { [weak self] in
            do {
                try await Task.sleep(nanoseconds: delay)
            } catch {
                return
            }
            self?.saveNow()
        }
    }

    /// Best-effort and silent (D-DDP-07): a failed save is not surfaced.
    private func saveNow() {
        guard reviewHasUserChanges,
              isReviewable,
              let summary,
              let configuration = lastScanConfiguration
        else { return }
        let snapshot = DeduplicateReviewRestorer.capture(
            folderPath: configuration.destinationPath,
            savedAt: now(),
            configuration: configuration,
            decisions: decisions,
            approvedClusterIDs: approvedClusterIDs,
            clusters: clusters,
            scanSnapshot: summary.scanSnapshot,
            focusClusterID: reviewFocusClusterID
        )
        try? reviewSnapshotStore.save(snapshot)
        // Publish the result so the idle card needs no view-side refresh (D-DDP-126).
        if let tracked = savedReviewFolderPath,
           URL(fileURLWithPath: tracked).standardizedFileURL.path == snapshot.folderPath {
            savedReviewForCurrentFolder = reviewSnapshotStore.load(folderPath: tracked)
        }
    }

    private func consume(_ event: DeduplicateEvent) {
        switch event {
        case .startup:
            break
        case let .phaseStarted(phase, total):
            currentPhase = phase
            phaseCompleted = 0
            phaseTotal = total ?? 0
        case let .phaseProgress(phase, completed, total):
            currentPhase = phase
            phaseCompleted = completed
            phaseTotal = total
        case .phaseCompleted:
            break
        case let .clusterDiscovered(cluster):
            clusters.append(cluster)
        case let .issue(issue):
            issues.append(issue)
        case let .complete(summary):
            self.summary = summary
            status = .readyToReview
            currentPhase = nil
            // Keep the scan's security scope open while clusters remain open
            // for review so thumbnails, comparison overlays, and full-res
            // previews can read files from a dedicated Deduplicate folder
            // in the sandbox (CF-26). Close immediately when there is nothing
            // to review.
            if clusters.isEmpty {
                closeSecurityScope()
            }
            // Pre-populate decisions with suggestions so the UI starts in
            // a plan-preview state; review-only groups start on Keep (INV-06).
            // The user still needs to approve a group before it counts as reviewed.
            let suggested = startingDecisions(for: clusters)
            decisions = DedupeDecisions(byPath: suggested.byPath)
            approvedClusterIDs = []
            reviewHasUserChanges = false
            if let configuration = lastScanConfiguration,
               let saved = reviewSnapshotStore.load(folderPath: configuration.destinationPath) {
                let restoration = DeduplicateReviewRestorer.restore(
                    snapshot: saved,
                    clusters: clusters,
                    scanSnapshot: summary.scanSnapshot,
                    suggested: suggested,
                    currentFingerprint: configuration.reviewFingerprint
                )
                decisions = restoration.decisions
                approvedClusterIDs = restoration.approvedClusterIDs
                reviewFocusClusterID = restoration.focusClusterID
                restoredReview = restoration
                // Only a restore that brought something back counts as work to save; an
                // empty one must not let a reset or pause overwrite the saved review.
                reviewHasUserChanges = restoration.restoredDecisionCount > 0 || !restoration.approvedClusterIDs.isEmpty
            }
            // A saved or seeded Delete on a file kept because of protection is reconciled; no plan is
            // built. The planner's set needs the scan's snapshot, which only arrives with `.complete`.
            reconcileProtectedDecisions()
        }
    }

    private func consumeCommit(_ event: DeduplicateCommitEvent) {
        switch event {
        case let .started(total):
            phaseCompleted = 0
            phaseTotal = total
        case .itemTrashed:
            phaseCompleted += 1
        case let .itemTrashedReceiptStale(_, _, _, message):
            // Phase 1 finding #7: the file IS in Trash but the
            // per-item receipt write failed. Surface a warning rather
            // than an error — the user's intent succeeded; only the
            // audit trail is stale. Still advances the progress counter
            // so the UI doesn't appear stuck.
            issues.append(DeduplicateIssue(
                severity: .warning,
                message: CoreL10n.text("File was moved to Trash, but the audit receipt could not be updated: \(message)")
            ))
            phaseCompleted += 1
        case let .itemStale(path, reason):
            // Finding #1: the file changed between scan and commit and was
            // deliberately preserved. This is not a failure — surface it as a
            // warning so the user knows one selection was skipped, and advance
            // progress so the UI doesn't appear stuck.
            issues.append(DeduplicateIssue(severity: .warning, path: path, message: reason))
            phaseCompleted += 1
        case let .itemFailed(_, message):
            issues.append(DeduplicateIssue(severity: .error, message: message))
            phaseCompleted += 1
        case let .criticalReceiptFailure(message):
            // End-of-run finalize failure. Surfaces once per run with
            // no per-item path attached.
            issues.append(DeduplicateIssue(severity: .error, message: message))
            commitRecordIsIncomplete = true
        case let .complete(summary):
            discardUndoHistory()
            commitSummary = summary
            if !isHandlingRevert, let destinationPath = activeCommitConfiguration?.destinationPath {
                runHistory = runHistoryStore.recordRun(
                    destinationPath: destinationPath,
                    summary: summary,
                    completedAt: Date()
                )
                onRunRecorded?(destinationPath, runHistory)
                // A commit that moved nothing has not used up the review, so it stays for the next scan.
                if !preparedPlanIsFreeBatch && summary.deletedCount > 0 {
                    reviewSnapshotStore.remove(folderPath: destinationPath)
                    restoredReview = nil
                    savedReviewForCurrentFolder = nil
                }
            }
            status = isHandlingRevert ? .reverted : .completed
            isCancelling = false
            isHandlingRevert = false
            activeCommitConfiguration = nil
            reviewHasUserChanges = false
            closeSecurityScope()
            applyQueuedFolderRules()
        }
    }

    private func recomputeLaneSummaries() {
        guard let configuration = protectedScanConfiguration else {
            laneSummaries = [:]
            return
        }
        let snapshot = summary?.scanSnapshot ?? DeduplicateScanSnapshot()
        var unreviewedByLane: [DeduplicateReviewLane: [DuplicateCluster]] = [:]
        for cluster in clusters where !approvedClusterIDs.contains(cluster.id) {
            unreviewedByLane[DeduplicateReviewLane.lane(for: cluster, snapshot: snapshot), default: []].append(cluster)
        }
        var result: [DeduplicateReviewLane: DeduplicateLaneSummary] = [:]
        for lane in DeduplicateReviewLane.allCases {
            let laneClusters = unreviewedByLane[lane] ?? []
            // Accepting this lane leaves the other lanes unreviewed, so fan-out
            // from here cannot reach their files.
            let otherLanePaths = Set(unreviewedByLane.filter { $0.key != lane }.values.flatMap { $0.flatMap { $0.members.map(\.path) } })
            let plan = DeduplicationPlanner.plan(
                decisions: DedupeDecisions(byPath: acceptDecisions(for: laneClusters)),
                clusters: laneClusters,
                configuration: configuration,
                snapshot: snapshot,
                fanoutProtectedPaths: otherLanePaths
            )
            result[lane] = DeduplicateLaneSummary(groups: laneClusters.count, files: plan.count, bytes: plan.totalBytes)
        }
        laneSummaries = result
    }

    private func applySuggestionsToDecisions() -> DedupeDecisions {
        var byPath = decisions.byPath
        for (path, decision) in automaticDecisions(for: clusters).byPath where byPath[path] == nil {
            byPath[path] = decision
        }
        return DedupeDecisions(byPath: byPath)
    }

    private func suggestedDecisions(for clusters: [DuplicateCluster]) -> DedupeDecisions {
        guard let configuration = protectedScanConfiguration else {
            var byPath: [String: DedupeDecision] = [:]
            for cluster in clusters {
                let keepers = Set(cluster.suggestedKeeperIDs.prefix(1))
                for member in cluster.members {
                    // INV-31: a suggestion never marks an edited variant Delete.
                    // INV-35: nor a file in a protected folder.
                    // Keep-wins across overlapping groups, as in the planner (CF-18).
                    let decision: DedupeDecision = keepers.contains(member.id) || member.isProtectedEditedVariant || isKeptByProtection(path: member.path) ? .keep : .delete
                    if byPath[member.path] != .keep {
                        byPath[member.path] = decision
                    }
                }
            }
            return DedupeDecisions(byPath: byPath)
        }
        return DeduplicationPlanner.suggestedDecisions(
            for: clusters,
            configuration: configuration
        )
    }

    private func startingDecisions(for clusters: [DuplicateCluster]) -> DedupeDecisions {
        guard let configuration = protectedScanConfiguration else {
            var byPath = suggestedDecisions(for: clusters).byPath
            for path in DeduplicationPlanner.reviewOnlyPaths(in: clusters) {
                byPath[path] = .keep
            }
            return DedupeDecisions(byPath: byPath)
        }
        return DeduplicationPlanner.startingDecisions(for: clusters, configuration: configuration)
    }

    /// The decision "Accept" will store for `member`; Quick Review shows this.
    public func suggestedDecision(for member: PhotoCandidate, in cluster: DuplicateCluster) -> DedupeDecision {
        acceptDecisions(for: [cluster])[member.path] ?? .keep
    }

    /// What Accept stores for the members of `accepted`. Keep-wins across groups (CF-18):
    /// a file another group keeps is never turned into Delete, so the outcome does not
    /// depend on which group is accepted first. "Another group" is an unreviewed group
    /// that shares the file and suggests keeping it, or a reviewed group whose stored
    /// decision for it is Keep. This only ever turns a Delete into a Keep.
    private func acceptDecisions(for accepted: [DuplicateCluster]) -> [String: DedupeDecision] {
        var result = suggestedDecisions(for: accepted).byPath
        let acceptedIDs = Set(accepted.map(\.id))
        var overlapping: [DuplicateCluster] = []
        var keptByReviewedGroup: Set<String> = []
        for cluster in clusters where !acceptedIDs.contains(cluster.id) {
            let shared = cluster.members.map(\.path).filter { result[$0] == .delete }
            guard !shared.isEmpty else { continue }
            if approvedClusterIDs.contains(cluster.id) {
                keptByReviewedGroup.formUnion(shared.filter { decisions.byPath[$0] == .keep })
            } else {
                overlapping.append(cluster)
            }
        }
        guard !overlapping.isEmpty || !keptByReviewedGroup.isEmpty else { return result }
        let withOverlap = overlapping.isEmpty ? [:] : suggestedDecisions(for: accepted + overlapping).byPath
        for (path, decision) in result where decision == .delete {
            if keptByReviewedGroup.contains(path) || withOverlap[path] == .keep {
                result[path] = .keep
            }
        }
        return result
    }

    private func automaticDecisions(for clusters: [DuplicateCluster]) -> DedupeDecisions {
        guard let configuration = protectedScanConfiguration else {
            return DedupeDecisions(byPath: [:])
        }
        return DeduplicationPlanner.automaticDecisions(
            for: clusters,
            configuration: configuration
        )
    }
}

extension DedupeDecisions {
    /// The set of paths the user has chosen to keep within `cluster`,
    /// falling back to the cluster's suggested keepers for any member with
    /// no explicit decision.
    public func keepersForCluster(_ cluster: DuplicateCluster) -> [String] {
        cluster.members.compactMap { member in
            effectiveDecision(for: member, in: cluster) == .keep ? member.path : nil
        }
    }

    /// What the plan does with `member`: its explicit decision, else the
    /// planner's default. Review panes use this for any member with no
    /// explicit decision so the screen never contradicts the plan.
    public func effectiveDecision(for member: PhotoCandidate, in cluster: DuplicateCluster) -> DedupeDecision {
        let suggestedKeepers = Set(cluster.suggestedKeeperIDs.prefix(1))
        let autoSelectable = DeduplicationPlanner.isAutomaticCommitEligible(cluster)
        // INV-31: without an explicit decision a protected variant is Keep.
        return byPath[member.path]
            ?? (autoSelectable && !member.isProtectedEditedVariant
                ? (suggestedKeepers.contains(member.id) ? .keep : .delete)
                : .keep)
    }
}

public struct DeduplicateFolderHistoryRecord: Identifiable, Codable, Equatable, Sendable {
    public var id: String { folderPath }
    public var folderPath: String
    public var lastRunAt: Date
    public var runCount: Int
    public var lastDeletedCount: Int
    public var lastFailedCount: Int
    public var lastBytesReclaimed: Int64
    public var totalDeletedCount: Int
    public var totalFailedCount: Int
    public var totalBytesReclaimed: Int64
    public var lastReceiptPath: String?
    public var lastHardDelete: Bool
    public var recoveryState: MutationRecoveryState?

    public init(
        folderPath: String,
        lastRunAt: Date,
        runCount: Int,
        lastDeletedCount: Int,
        lastFailedCount: Int,
        lastBytesReclaimed: Int64,
        totalDeletedCount: Int,
        totalFailedCount: Int,
        totalBytesReclaimed: Int64,
        lastReceiptPath: String?,
        lastHardDelete: Bool,
        recoveryState: MutationRecoveryState? = nil
    ) {
        self.folderPath = folderPath
        self.lastRunAt = lastRunAt
        self.runCount = runCount
        self.lastDeletedCount = lastDeletedCount
        self.lastFailedCount = lastFailedCount
        self.lastBytesReclaimed = lastBytesReclaimed
        self.totalDeletedCount = totalDeletedCount
        self.totalFailedCount = totalFailedCount
        self.totalBytesReclaimed = totalBytesReclaimed
        self.lastReceiptPath = lastReceiptPath
        self.lastHardDelete = lastHardDelete
        self.recoveryState = recoveryState
    }
}

public protocol DeduplicateRunHistoryStoring: AnyObject {
    func load() -> [DeduplicateFolderHistoryRecord]
    func recordRun(
        destinationPath: String,
        summary: DeduplicateCommitSummary,
        completedAt: Date
    ) -> [DeduplicateFolderHistoryRecord]
    /// The folder at `oldPath` is now at `newPath`: its row follows, and joins
    /// a row already there.
    func moveRecord(from oldPath: String, to newPath: String) -> [DeduplicateFolderHistoryRecord]
}

public final class UserDefaultsDeduplicateRunHistoryStore: DeduplicateRunHistoryStoring {
    public static let defaultLimit = 12

    private static let key = "deduplicateFolderHistory"

    private let defaults: UserDefaults
    private let limit: Int

    public init(
        defaults: UserDefaults = .standard,
        limit: Int = UserDefaultsDeduplicateRunHistoryStore.defaultLimit
    ) {
        self.defaults = defaults
        self.limit = max(1, limit)
    }

    public func load() -> [DeduplicateFolderHistoryRecord] {
        guard let data = defaults.data(forKey: Self.key) else { return [] }
        return (try? JSONDecoder().decode([DeduplicateFolderHistoryRecord].self, from: data)) ?? []
    }

    public func recordRun(
        destinationPath: String,
        summary: DeduplicateCommitSummary,
        completedAt: Date = Date()
    ) -> [DeduplicateFolderHistoryRecord] {
        let trimmed = destinationPath.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return load() }

        var records = load()
        let previous = records.first { $0.folderPath == trimmed }
        records.removeAll { $0.folderPath == trimmed }

        let updated = DeduplicateFolderHistoryRecord(
            folderPath: trimmed,
            lastRunAt: completedAt,
            runCount: (previous?.runCount ?? 0) + 1,
            lastDeletedCount: summary.deletedCount,
            lastFailedCount: summary.failedCount,
            lastBytesReclaimed: summary.bytesReclaimed,
            totalDeletedCount: (previous?.totalDeletedCount ?? 0) + summary.deletedCount,
            totalFailedCount: (previous?.totalFailedCount ?? 0) + summary.failedCount,
            totalBytesReclaimed: (previous?.totalBytesReclaimed ?? 0) + summary.bytesReclaimed,
            lastReceiptPath: summary.receiptPath,
            lastHardDelete: summary.hardDelete,
            recoveryState: previous?.recoveryState
        )
        records.insert(updated, at: 0)
        records = Array(records.prefix(limit))
        persist(records)
        return records
    }

    public func moveRecord(from oldPath: String, to newPath: String) -> [DeduplicateFolderHistoryRecord] {
        var records = load()
        guard oldPath != newPath, var moved = records.first(where: { $0.folderPath == oldPath }) else {
            return records
        }
        moved.folderPath = newPath
        if let existing = records.first(where: { $0.folderPath == newPath }) {
            let other = moved
            if existing.lastRunAt > moved.lastRunAt { moved = existing }
            moved.runCount = existing.runCount + other.runCount
            moved.totalDeletedCount = existing.totalDeletedCount + other.totalDeletedCount
            moved.totalFailedCount = existing.totalFailedCount + other.totalFailedCount
            moved.totalBytesReclaimed = existing.totalBytesReclaimed + other.totalBytesReclaimed
        }
        records.removeAll { $0.folderPath == oldPath || $0.folderPath == newPath }
        records.append(moved)
        records.sort { $0.lastRunAt > $1.lastRunAt }
        persist(records)
        return records
    }

    private func persist(_ records: [DeduplicateFolderHistoryRecord]) {
        guard let data = try? JSONEncoder().encode(records) else { return }
        defaults.set(data, forKey: Self.key)
    }
}

public enum RecoveryBadgeFormatter {
    public static func title(for state: MutationRecoveryState?) -> String? {
        switch state {
        case .none: return nil
        case .needsVolume: return CoreL10n.text("Interrupted · Needs Drive")
        case .trashLocationUnverified: return CoreL10n.text("Trash Location Unverified")
        case .manualActionRequired: return CoreL10n.text("Manual Recovery Needed")
        }
    }
}

extension String {
    fileprivate init(localized key: String.LocalizationValue, bundle: Bundle) {
        self = String(localized: key, table: "LocalizableCore", bundle: bundle)
    }
}
