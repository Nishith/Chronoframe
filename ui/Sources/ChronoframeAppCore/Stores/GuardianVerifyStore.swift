#if canImport(ChronoframeCore)
import ChronoframeCore
#endif
import Combine
import Foundation

/// Seam the App target implements to post "Verify found changes". Called only for a
/// scheduled check that found changed or missing files.
public protocol GuardianVerifyNotifying: Sendable {
    func notifyVerifyFindings(folderName: String, changed: Int, missing: Int)
}

/// View-model for the Verify workspace: one folder at a time, its last check, the
/// explicit "start tracking" and "mark as expected" actions, the CSV export and the
/// in-app schedule. All checking and recording is delegated to a
/// `GuardianVerifyEngine` off the main actor.
///
/// Verify never writes the folder it checks (INV-33). The store's only write of its
/// own is the CSV, and it refuses any location inside the checked folder. The
/// scheduled check only ever calls `verify`; it never starts tracking and never
/// marks anything as expected.
@MainActor
public final class GuardianVerifyStore: ObservableObject {
    public enum Phase: Equatable { case noFolder, idle, checking, tracking }

    @Published public private(set) var phase: Phase = .noFolder
    @Published public private(set) var libraryURL: URL?
    @Published public private(set) var libraryIdentity: GuardianLibraryIdentity?
    @Published public private(set) var outcome: GuardianVerifyOutcome?
    @Published public private(set) var trackingResult: GuardianVerifyTrackingResult?
    /// The last check as the records have it, shown until this session checks the folder.
    @Published public private(set) var lastCheck: GuardianVerifyStoredCheck?
    @Published public private(set) var scheduleState: GuardianScheduleState = GuardianScheduleState()
    /// A plain, reassuring status/error line. Never raw error text.
    @Published public private(set) var statusMessage: String?
    @Published public var selectedPaths: Set<String> = []
    /// Whether the "Start Tracking" or "Mark as Expected" confirmation is on screen.
    /// Kept here, not in the view, so a scheduled check can see it and wait.
    @Published public var confirmingTracking = false
    @Published public var confirmingMarkExpected = false

    /// The user is in the middle of an action (a confirmation is open or a selection is
    /// waiting for "Mark as Expected"). A scheduled check does not start over it: it
    /// would replace the check the user is acting on and clear their selection.
    public var hasPendingUserAction: Bool {
        confirmingTracking || confirmingMarkExpected || !selectedPaths.isEmpty
    }

    /// Drop an unconfirmed selection and close any confirmation, for example when the
    /// user leaves the workspace, so a stale one can't hold a scheduled check off.
    public func dismissPendingInteraction() {
        confirmingTracking = false
        confirmingMarkExpected = false
        selectedPaths = []
    }

    private let engine: any GuardianVerifyEngine
    private let scheduler: GuardianScheduler
    private let schedulePersistence: any GuardianSchedulePersisting
    private let notifier: (any GuardianVerifyNotifying)?
    private let writeExport: @Sendable (Data, URL) throws -> Void
    private var activeToken: GuardianCancellationToken?
    /// Bumped whenever the configured folder changes or is cleared. An engine call
    /// captures it at the start; a result that comes back under a different value
    /// belongs to a folder the user has left and is discarded (D-GVF-117).
    private var folderGeneration = 0
    private var lastCheckGeneration: UInt64 = 0

    public init(
        engine: any GuardianVerifyEngine,
        scheduler: GuardianScheduler = GuardianScheduler(),
        schedulePersistence: any GuardianSchedulePersisting = GuardianVerifyFileSchedulePersistence(),
        notifier: (any GuardianVerifyNotifying)? = nil,
        writeExport: @escaping @Sendable (Data, URL) throws -> Void = { try $0.write(to: $1, options: .atomic) }
    ) {
        self.engine = engine
        self.scheduler = scheduler
        self.schedulePersistence = schedulePersistence
        self.notifier = notifier
        self.writeExport = writeExport
    }

    // MARK: - Configuration

    /// Point the store at a folder. When the folder actually changes, the previous
    /// folder's check, tracking result, selection and message are discarded and any
    /// engine call still in flight for it is cancelled and its result ignored.
    public func configure(libraryIdentity: GuardianLibraryIdentity, libraryURL: URL) {
        let changed = self.libraryIdentity != libraryIdentity
            || self.libraryURL?.standardizedFileURL.path != libraryURL.standardizedFileURL.path
        if changed {
            discardFolderState()
            phase = .idle
        }
        self.libraryIdentity = libraryIdentity
        self.libraryURL = libraryURL
        scheduleState = schedulePersistence.load(for: libraryIdentity)
    }

    /// Forget the folder (the user has none selected).
    public func clearFolder() {
        discardFolderState()
        libraryIdentity = nil
        libraryURL = nil
        scheduleState = GuardianScheduleState()
        phase = .noFolder
    }

    private func discardFolderState() {
        activeToken?.cancel()
        activeToken = nil
        folderGeneration += 1
        lastCheckGeneration &+= 1
        outcome = nil
        trackingResult = nil
        lastCheck = nil
        dismissPendingInteraction()
        statusMessage = nil
    }

    /// Read what the records say about the last check. Checks nothing, writes nothing
    /// and leaves the schedule and the baseline alone (INV-33). Records that can't be
    /// read show nothing; Check Now reports the problem.
    public func loadLastCheck() async {
        guard let libraryIdentity, let libraryURL else { return }
        let generation = folderGeneration
        let checkToken = lastCheckGeneration
        let stored = try? await engine.storedCheck(
            libraryURL: libraryURL,
            libraryIdentity: libraryIdentity,
            lastSucceededAt: scheduleState.lastSucceededAt
        )
        guard generation == folderGeneration, checkToken == lastCheckGeneration else { return }
        lastCheck = stored ?? nil
    }

    // MARK: - Check

    /// Check the configured folder against its record. Reads the folder; writes only
    /// Application Support state (inside the engine).
    ///
    /// With `scheduleInterval` (the app passes the chosen cadence), a complete check
    /// of a tracked folder counts as this period's check: the schedule is re-anchored
    /// from now, so a scheduled check doesn't hash the whole folder again right after
    /// the user's own check. A folder with no baseline, an incomplete check and a
    /// check that didn't finish leave the schedule as it was.
    public func verify(scheduleInterval: TimeInterval? = nil, now: Date? = nil) async {
        guard phase == .idle, let libraryIdentity, let libraryURL else { return }
        let generation = folderGeneration
        guard let result = await runVerify(libraryIdentity: libraryIdentity, libraryURL: libraryURL),
              let scheduleInterval,
              generation == folderGeneration,
              result.summary.isComplete,
              result.baseline.hasBaseline
        else { return }
        scheduleState = scheduler.advance(
            state: scheduleState,
            interval: scheduleInterval,
            attemptedAt: now ?? Date(),
            succeeded: true
        )
        schedulePersistence.save(scheduleState, for: libraryIdentity)
    }

    /// Cancel an in-flight check.
    public func cancel() {
        activeToken?.cancel()
    }

    /// Runs one check and returns its outcome, or `nil` when it failed, was cancelled
    /// or its folder was switched away while it ran (in which case nothing was stored).
    private func runVerify(libraryIdentity: GuardianLibraryIdentity, libraryURL: URL) async -> GuardianVerifyOutcome? {
        let generation = folderGeneration
        phase = .checking
        statusMessage = nil
        let token = GuardianCancellationToken()
        activeToken = token

        do {
            let result = try await engine.verify(
                libraryURL: libraryURL,
                libraryIdentity: libraryIdentity,
                isCancelled: { token.isCancelled() }
            )
            guard generation == folderGeneration else { return nil }
            activeToken = nil
            recordedCurrentCheck = false
            outcome = result
            lastCheck = nil
            lastCheckGeneration &+= 1
            selectedPaths = []
            phase = .idle
            if !result.summary.isComplete {
                statusMessage = CoreL10n.text("Some folders couldn't be read, so this check is incomplete. No file was marked missing and nothing was changed.")
            }
            return result
        } catch {
            guard generation == folderGeneration else { return nil }
            activeToken = nil
            phase = .idle
            if !(error is CancellationError) {
                statusMessage = Self.verifyFailureMessage(for: error)
            }
            return nil
        }
    }

    // MARK: - Start tracking (explicit only)

    // If a follow-up check is stopped, the last check is still useful for
    // reviewing findings, but its tracking action has already been applied.
    private var recordedCurrentCheck = false

    /// True after a complete check that left files with no baseline to record.
    public var canStartTracking: Bool {
        guard !recordedCurrentCheck, let baseline = outcome?.baseline else { return false }
        return baseline.isComplete && !baseline.startTrackingPaths.isEmpty
    }

    /// Record the files that have no baseline as they are today. The engine repeats
    /// every eligibility check at write time; the store only forwards a reviewed,
    /// eligible check and reports the result.
    ///
    /// With `scheduleInterval` (the app passes the chosen cadence, as it does for a
    /// manual check), tracking also starts the folder's first schedule period, so a
    /// scheduled check doesn't repeat the work straight after it was recorded.
    public func startTracking(scheduleInterval: TimeInterval? = nil) async {
        if refuseBecauseBusy() { return }
        guard phase == .idle, let outcome, let libraryIdentity, let libraryURL else { return }
        // Defence in depth: an ineligible check never reaches the engine; the user is
        // told which situation it is, with the engine's own wording.
        guard canStartTracking else {
            statusMessage = (outcome.baseline.isComplete
                ? GuardianVerifyEngineError.nothingToTrack
                : GuardianVerifyEngineError.incompleteScan).errorDescription
            return
        }
        let generation = folderGeneration
        phase = .tracking
        statusMessage = nil

        do {
            let result = try await engine.startTracking(
                libraryURL: libraryURL,
                outcome: outcome,
                libraryIdentity: libraryIdentity
            )
            guard generation == folderGeneration else { return }
            recordedCurrentCheck = true
            trackingResult = result
            // A tracking count includes files still held for review. Refresh
            // those findings against the new baseline, just as Mark Expected
            // does. Clean first-time tracking needs no second archive scan.
            let needsReview = result.heldForReview > 0 || result.receiptMismatches > 0
                || outcome.rows.contains { $0.kind != .notTracked }
            if !needsReview { self.outcome = nil }
            lastCheck = nil
            lastCheckGeneration &+= 1
            selectedPaths = []
            phase = .idle
            // Remember that this folder has a baseline, so a relaunch can run the
            // catch-up check without a manual check first (D-GVF-121).
            scheduleState.lastSucceededAt = result.trackedAt
            if let scheduleInterval {
                scheduleState = scheduler.advance(
                    state: scheduleState,
                    interval: scheduleInterval,
                    attemptedAt: result.trackedAt,
                    succeeded: true
                )
            }
            schedulePersistence.save(scheduleState, for: libraryIdentity)
            if needsReview {
                // Keep the last check available if the refresh fails or is stopped.
                _ = await runVerify(libraryIdentity: libraryIdentity, libraryURL: libraryURL)
            }
        } catch {
            guard generation == folderGeneration else { return }
            phase = .idle
            if error is CancellationError { return }
            if let engineError = error as? GuardianVerifyEngineError, engineError != .failed {
                statusMessage = engineError.errorDescription
            } else {
                statusMessage = CoreL10n.text("Chronoframe couldn't record this folder. Your files were not changed.")
            }
        }
    }

    /// An explicit action that arrives while a check or another recording is running
    /// is refused, and the user is told, not left with a button that did nothing.
    private func refuseBecauseBusy() -> Bool {
        guard phase == .checking || phase == .tracking else { return false }
        statusMessage = CoreL10n.text("A check is still running, so Chronoframe didn't record this. Try again when it finishes. Nothing was changed.")
        return true
    }

    // MARK: - Mark as expected (explicit only)

    /// True when the selection is non-empty and every selected path is a changed or
    /// missing row of the current check.
    public var canMarkExpected: Bool {
        guard let outcome, !selectedPaths.isEmpty else { return false }
        let markable = Set(outcome.rows.filter { $0.kind == .changed || $0.kind == .missing }.map(\.relativePath))
        return selectedPaths.isSubset(of: markable)
    }

    /// Record the selected changed files as expected and stop expecting the selected
    /// missing ones, then check again.
    public func markSelectedExpected() async {
        if refuseBecauseBusy() { return }
        guard phase == .idle, canMarkExpected, let outcome, let libraryIdentity, let libraryURL else { return }
        let generation = folderGeneration
        let paths = selectedPaths
        phase = .tracking
        statusMessage = nil

        do {
            try await engine.markExpected(relativePaths: paths, outcome: outcome, libraryIdentity: libraryIdentity)
        } catch {
            guard generation == folderGeneration else { return }
            phase = .idle
            if !(error is CancellationError) {
                statusMessage = CoreL10n.text("Chronoframe couldn't update its record for these files. Your files were not changed.")
            }
            return
        }
        guard generation == folderGeneration else { return }
        selectedPaths = []
        _ = await runVerify(libraryIdentity: libraryIdentity, libraryURL: libraryURL)
    }

    // MARK: - Export

    /// Save the current list as CSV. Refuses (returns `false`, writes nothing) when
    /// the destination is the checked folder or anywhere inside it (INV-33).
    ///
    /// The destination and its parent are canonicalised through the nearest existing
    /// ancestor, so a symlinked folder, a symlinked file, a path with `..` or a
    /// folder that does not exist yet cannot reach into the checked folder. Names
    /// are compared without case, so a case-insensitive volume cannot slip past; the
    /// only cost of that is an occasional needless refusal on a case-sensitive one.
    @discardableResult
    public func exportCSV(to destination: URL) -> Bool {
        guard let libraryURL, let outcome else { return false }

        // Fail closed: a path that cannot be resolved is refused like one inside the folder.
        let parentPath = (destination.path as NSString).deletingLastPathComponent
        guard let library = Self.canonicalPath(libraryURL),
              let target = Self.canonicalPath(destination),
              let parent = Self.canonicalPath(URL(fileURLWithPath: parentPath)),
              !Self.isEqualOrInside(target, root: library),
              !Self.isEqualOrInside(parent, root: library)
        else {
            statusMessage = CoreL10n.text("Choose a location outside the archive folder. Chronoframe doesn't write into the folder it checks.")
            return false
        }

        do {
            try writeExport(Data(GuardianVerifyCSV.render(rows: outcome.rows).utf8), destination)
        } catch {
            statusMessage = CoreL10n.text("Chronoframe couldn't save the list. Your files were not changed.")
            return false
        }
        statusMessage = nil
        return true
    }

    // MARK: - Scheduling (in-app + catch-up)

    /// Called on launch, on becoming active and on each in-app tick. When a check is
    /// due (including one missed while the app was quit) it runs a single check,
    /// re-anchors the schedule and notifies only if something changed or went
    /// missing. Returns `true` when a check ran.
    ///
    /// A baseline must be known: the last check found one (`baseline.hasBaseline`),
    /// this session just started tracking the folder (`trackingResult`), or the
    /// persisted schedule records a success (`lastSucceededAt`, set by tracking and by
    /// each complete check), which is how a relaunch knows (D-GVF-121). A folder
    /// nobody has started tracking is never checked on a timer, so an untracked
    /// folder is not hashed every week for nothing. Never starts tracking and never
    /// marks anything as expected.
    @discardableResult
    public func runDueCheckIfNeeded(
        interval: TimeInterval,
        enabled: Bool,
        now: Date = Date()
    ) async -> Bool {
        guard phase == .idle, !hasPendingUserAction, let libraryIdentity, let libraryURL else { return false }
        guard outcome?.baseline.hasBaseline == true || trackingResult != nil || scheduleState.lastSucceededAt != nil else { return false }
        let decision = scheduler.scrubDecision(
            state: scheduleState,
            interval: interval,
            autoScrubEnabled: enabled,
            now: now
        )
        guard decision == .run else { return false }

        let generation = folderGeneration
        let result = await runVerify(libraryIdentity: libraryIdentity, libraryURL: libraryURL)
        guard generation == folderGeneration else { return false }

        if let result {
            scheduleState = scheduler.advance(
                state: scheduleState,
                interval: interval,
                attemptedAt: now,
                succeeded: result.summary.isComplete
            )
        } else {
            // The check didn't finish (folder offline, Stop pressed, engine failure).
            // Try again after a short wait instead of skipping a whole period.
            scheduleState.lastAttemptedAt = now
            scheduleState.nextRunAt = now.addingTimeInterval(min(Self.retryAfterUnfinishedCheck, max(interval, 0)))
        }
        schedulePersistence.save(scheduleState, for: libraryIdentity)

        if let result {
            let fresh = Self.newFindingCounts(in: result)
            if fresh.changed + fresh.missing > 0 {
                notifier?.notifyVerifyFindings(
                    folderName: libraryURL.lastPathComponent,
                    changed: fresh.changed,
                    missing: fresh.missing
                )
            }
        }
        return true
    }

    /// How long a scheduled check that didn't finish waits before it is tried again.
    public static let retryAfterUnfinishedCheck: TimeInterval = 24 * 60 * 60

    /// Changed and missing rows first found by this check. A finding the user has
    /// already seen keeps its earlier "found" date, so it is not announced again.
    static func newFindingCounts(in outcome: GuardianVerifyOutcome) -> (changed: Int, missing: Int) {
        var changed = 0
        var missing = 0
        for row in outcome.rows where row.foundAt == outcome.summary.checkedAt {
            switch row.kind {
            case .changed: changed += 1
            case .missing: missing += 1
            case .couldNotCheck, .notTracked: break
            }
        }
        return (changed, missing)
    }

    // MARK: - Helpers

    private static func verifyFailureMessage(for error: Error) -> String {
        if let engineError = error as? GuardianVerifyEngineError, let description = engineError.errorDescription {
            return description
        }
        return GuardianVerifyEngineError.failed.errorDescription
            ?? CoreL10n.text("Chronoframe couldn't finish checking this folder. Your files were not changed.")
    }

    /// The path the system would really write to, or `nil` when it cannot be worked
    /// out (the caller then refuses).
    ///
    /// The nearest existing ancestor (found with `lstat`, so a dangling symlink counts
    /// as existing) is resolved with `realpath`, which follows symlinks and `..`
    /// physically (`link/..` is the parent of what `link` points at, not the folder
    /// holding `link`). It then goes through `GuardianMultiRootLock.canonicalPath`,
    /// and the not-yet-created tail is appended and collapsed.
    private static func canonicalPath(_ url: URL) -> String? {
        let components = url.path.split(separator: "/", omittingEmptySubsequences: true).map(String.init)
        var count = components.count
        while count > 0, !Self.entryExists("/" + components[0..<count].joined(separator: "/")) {
            count -= 1
        }
        let ancestor = "/" + components[0..<count].joined(separator: "/")
        var buffer = [CChar](repeating: 0, count: Int(PATH_MAX) + 1)
        guard realpath(ancestor, &buffer) != nil else { return nil }
        let realPath = buffer.withUnsafeBufferPointer { String(cString: $0.baseAddress!) }
        var resolved = URL(fileURLWithPath: GuardianMultiRootLock.canonicalPath(URL(fileURLWithPath: realPath)))
        for component in components[count...] {
            resolved.appendPathComponent(component)
        }
        return resolved.standardizedFileURL.path
    }

    private static func entryExists(_ path: String) -> Bool {
        var info = stat()
        return lstat(path, &info) == 0
    }

    /// Whether `path` is `root` or lies inside it, compared by path components and
    /// without case (`/a/b` does not match `/a/bc`; `/A/B` matches `/a/b`).
    private static func isEqualOrInside(_ path: String, root: String) -> Bool {
        let pathParts = URL(fileURLWithPath: path).pathComponents.map { $0.lowercased() }
        let rootParts = URL(fileURLWithPath: root).pathComponents.map { $0.lowercased() }
        return Array(pathParts.prefix(rootParts.count)) == rootParts
    }
}
