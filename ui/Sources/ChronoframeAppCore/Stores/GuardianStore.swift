#if canImport(ChronoframeCore)
import ChronoframeCore
#endif
import Combine
import Foundation

/// A cancellation flag safe to hand to an off-main-actor scan closure.
public final class GuardianCancellationToken: @unchecked Sendable {
    private let lock = NSLock()
    private var cancelled = false

    public init() {}

    public func cancel() {
        lock.lock()
        cancelled = true
        lock.unlock()
    }

    public func isCancelled() -> Bool {
        lock.lock()
        defer { lock.unlock() }
        return cancelled
    }
}

/// View-model for the Guardian workspace: integrity report, trust decisions,
/// mirror status, and restore review. All destination-mutating work is delegated
/// to a `GuardianEngine` off the main actor; the store only holds `@MainActor`
/// UI state and pins actions through the Phase 4 contexts.
///
/// The store never advances trust on its own: `scan` reports, and only an explicit
/// `acceptSelectedTrust` / `acknowledgeSelectedDeletions` changes the manifest.
/// Restore is always review-gated — `runRestore` heals only the paths the user
/// selected, carried in the pinned `GuardianRestoreContext`.
@MainActor
public final class GuardianStore: ObservableObject {
    /// A compact, UI-facing summary of the last scan.
    public struct ScanSummary: Equatable, Sendable {
        public let verified: Int
        public let corrupt: Int
        public let modified: Int
        public let missing: Int
        public let newFiles: Int
        public let partialScan: Bool
        public let generatedAt: Date

        public init(
            verified: Int,
            corrupt: Int,
            modified: Int,
            missing: Int,
            newFiles: Int,
            partialScan: Bool,
            generatedAt: Date
        ) {
            self.verified = verified
            self.corrupt = corrupt
            self.modified = modified
            self.missing = missing
            self.newFiles = newFiles
            self.partialScan = partialScan
            self.generatedAt = generatedAt
        }

        public var hasFindingsNeedingReview: Bool {
            corrupt > 0 || modified > 0 || missing > 0
        }
    }

    @Published public private(set) var libraryIdentity: GuardianLibraryIdentity?
    @Published public private(set) var libraryURL: URL?
    @Published public private(set) var report: GuardianIntegrityReport?
    @Published public private(set) var lastScanSummary: ScanSummary?
    @Published public private(set) var scheduleState: GuardianScheduleState = GuardianScheduleState()

    @Published public private(set) var isScanning = false
    @Published public private(set) var isMirroring = false
    @Published public private(set) var isRestoring = false
    /// A plain, reassuring status/error line. Never raw error text.
    @Published public private(set) var statusMessage: String?

    @Published public var selectedTrustPaths: Set<String> = []
    @Published public var selectedRestorePaths: Set<String> = []
    @Published public private(set) var restorePlan: GuardianRestorePlan?
    @Published public private(set) var lastMirrorResult: GuardianMirrorExecutionResult?
    @Published public private(set) var lastRestoreResult: GuardianRestoreExecutionResult?

    private let engine: any GuardianEngine
    private let scheduler: GuardianScheduler
    private let schedulePersistence: any GuardianSchedulePersisting
    private let notifier: (any GuardianNotifying)?
    private var activeToken: GuardianCancellationToken?
    /// True while a trust acceptance or deletion acknowledgement is being written. A
    /// scan started in that window could load the manifest before the write lands and
    /// upsert the stale classification over it, so scans are refused meanwhile (INV-23).
    private var isUpdatingTrust = false
    /// Monotonic generation bumped on every library switch/reset so an in-flight
    /// scan, mirror, restore, or trust decision from a previous library can never
    /// apply its late result to the newly active library (INV-23/24/25).
    private var generation: UInt64 = 0

    public init(
        engine: any GuardianEngine,
        scheduler: GuardianScheduler = GuardianScheduler(),
        schedulePersistence: any GuardianSchedulePersisting = GuardianFileSchedulePersistence(),
        notifier: (any GuardianNotifying)? = nil
    ) {
        self.engine = engine
        self.scheduler = scheduler
        self.schedulePersistence = schedulePersistence
        self.notifier = notifier
    }

    // MARK: - Configuration

    /// Point the store at a library. Loads its persisted schedule state. When the
    /// library actually changes, cancels any in-flight scan, bumps `generation`, and
    /// discards every piece of the previous library's review state (report, summary,
    /// and — critically — any restore plan and selections) so a plan reviewed against
    /// one library can never be carried over and applied to another.
    public func configure(libraryIdentity: GuardianLibraryIdentity, libraryURL: URL) {
        let identityChanged = self.libraryIdentity != libraryIdentity
        let rootChanged: Bool = {
            guard let existingURL = self.libraryURL else { return false }
            return !Self.sameRoot(existingURL, libraryURL)
        }()
        if identityChanged || rootChanged {
            cancelAndClearLibraryState()
        }
        self.libraryIdentity = libraryIdentity
        self.libraryURL = libraryURL
        self.scheduleState = schedulePersistence.load(for: libraryIdentity)
    }

    /// Synchronize the store with the active Organize destination path. When the
    /// destination changes away from the currently loaded library (or becomes empty),
    /// cancels any in-flight scan and discards stale report/plan state immediately so
    /// Library A's report can never be acted on against Library B (INV-23/24/25).
    public func syncLibraryRoot(_ url: URL?) {
        guard let url else {
            if libraryIdentity != nil || libraryURL != nil || report != nil || restorePlan != nil || isScanning {
                cancelAndClearLibraryState()
                libraryIdentity = nil
                libraryURL = nil
                scheduleState = GuardianScheduleState()
            }
            return
        }
        let configuredMismatch = libraryURL.map { !Self.sameRoot($0, url) } ?? false
        let reportMismatch = report.map {
            !Self.sameRoot(URL(fileURLWithPath: $0.libraryRoot, isDirectory: true), url)
        } ?? false
        let planMismatch = restorePlan.map {
            !Self.sameRoot(URL(fileURLWithPath: $0.libraryRoot, isDirectory: true), url)
        } ?? false
        if configuredMismatch || reportMismatch || planMismatch {
            cancelAndClearLibraryState()
            libraryIdentity = nil
            libraryURL = nil
            scheduleState = GuardianScheduleState()
        }
    }

    private func cancelAndClearLibraryState() {
        generation &+= 1
        activeToken?.cancel()
        activeToken = nil
        isScanning = false
        report = nil
        lastScanSummary = nil
        restorePlan = nil
        selectedTrustPaths = []
        selectedRestorePaths = []
        lastMirrorResult = nil
        lastRestoreResult = nil
        statusMessage = nil
    }

    /// Compares two roots by their spelled-out paths only. This runs on the main
    /// actor, so it must never touch the disk: resolving symlinks on an offline
    /// network share would freeze the UI. A symlink alias therefore counts as a
    /// different root, which only ever clears review state or refuses an action.
    nonisolated static func sameRoot(_ lhs: URL, _ rhs: URL) -> Bool {
        lexicalPath(lhs) == lexicalPath(rhs)
    }

    private nonisolated static func lexicalPath(_ url: URL) -> String {
        var path = url.standardized.path
        while path.count > 1, path.hasSuffix("/") { path.removeLast() }
        return path
    }

    // MARK: - Scan

    /// Run a manual integrity scan of the configured library.
    public func scan() async {
        guard let libraryIdentity, let libraryURL, !isScanning, !isUpdatingTrust else { return }
        await runScan(libraryIdentity: libraryIdentity, libraryURL: libraryURL)
    }

    /// Cancel an in-flight scan.
    public func cancelScan() {
        activeToken?.cancel()
    }

    private func runScan(libraryIdentity: GuardianLibraryIdentity, libraryURL: URL) async {
        let scanGeneration = generation
        isScanning = true
        statusMessage = nil
        let token = GuardianCancellationToken()
        activeToken = token
        defer {
            if generation == scanGeneration {
                isScanning = false
                activeToken = nil
            }
        }

        do {
            let outcome = try await engine.scan(
                libraryURL: libraryURL,
                libraryIdentity: libraryIdentity,
                isCancelled: { token.isCancelled() }
            )
            guard generation == scanGeneration, !token.isCancelled() else { return }
            report = outcome.report
            restorePlan = nil
            selectedTrustPaths = []
            selectedRestorePaths = []
            lastScanSummary = Self.summarize(outcome.report)

            if outcome.report.partialScan {
                statusMessage = CoreL10n.text("Chronoframe couldn't fully check this library. Some folders couldn't be read, so the results are incomplete.")
            }
            if outcome.report.hasCorruption, let notifier {
                notifier.notifyBitRotDetected(
                    libraryName: libraryURL.lastPathComponent,
                    corruptCount: outcome.report.count(of: .corrupt)
                )
            }
        } catch {
            guard generation == scanGeneration, !token.isCancelled() else { return }
            statusMessage = CoreL10n.text("Chronoframe couldn't complete the integrity scan. Your files were not changed.")
        }
    }

    // MARK: - Trust decisions (explicit only)

    public func toggleTrustSelection(_ relativePath: String) {
        if selectedTrustPaths.contains(relativePath) {
            selectedTrustPaths.remove(relativePath)
        } else {
            selectedTrustPaths.insert(relativePath)
        }
    }

    /// Promote the selected paths to `trusted`, recording their current bytes as the
    /// new known-good baseline. Refused while a scan or restore is in flight so a
    /// completing scan cannot race with or overwrite the accepted trust rows (INV-23).
    public func acceptSelectedTrust() async {
        guard !isScanning, !isRestoring, !isUpdatingTrust,
              let libraryIdentity, let report, !selectedTrustPaths.isEmpty else { return }
        let actionGeneration = generation
        let paths = selectedTrustPaths
        isUpdatingTrust = true
        do {
            try await engine.acceptTrust(relativePaths: paths, report: report, libraryIdentity: libraryIdentity)
            isUpdatingTrust = false
            guard generation == actionGeneration else { return }
            selectedTrustPaths = []
            await scan()
        } catch {
            isUpdatingTrust = false
            guard generation == actionGeneration else { return }
            statusMessage = CoreL10n.text("Chronoframe couldn't update the trusted baseline. Your files were not changed.")
        }
    }

    /// Mark the selected missing paths as intentionally deleted (`retired`).
    public func acknowledgeSelectedDeletions() async {
        guard !isScanning, !isRestoring, !isUpdatingTrust,
              let libraryIdentity, let report, !selectedTrustPaths.isEmpty else { return }
        let actionGeneration = generation
        let paths = selectedTrustPaths
        isUpdatingTrust = true
        do {
            try await engine.acknowledgeDeletions(relativePaths: paths, report: report, libraryIdentity: libraryIdentity)
            isUpdatingTrust = false
            guard generation == actionGeneration else { return }
            selectedTrustPaths = []
            await scan()
        } catch {
            isUpdatingTrust = false
            guard generation == actionGeneration else { return }
            statusMessage = CoreL10n.text("Chronoframe couldn't update the trusted baseline. Your files were not changed.")
        }
    }

    // MARK: - Mirror

    /// Run a verified mirror using the pinned context. Copies only from currently-
    /// verified primaries; never writes the library.
    public func runMirror(context: GuardianMirrorContext) async {
        guard let report, !isMirroring, !isScanning, !isRestoring else { return }
        guard Self.sameRoot(URL(fileURLWithPath: report.libraryRoot, isDirectory: true), context.libraryURL) else {
            cancelAndClearLibraryState()
            return
        }
        let actionGeneration = generation
        isMirroring = true
        statusMessage = nil
        defer { isMirroring = false }
        do {
            let plan = try await engine.planMirror(context: context, libraryReport: report)
            let result = try await engine.runMirror(context: context, plan: plan)
            guard generation == actionGeneration else { return }
            lastMirrorResult = result
        } catch {
            guard generation == actionGeneration else { return }
            statusMessage = Self.message(for: error)
        }
    }

    // MARK: - Restore (review-gated)

    /// Build a restore plan for review. Populates `restorePlan`; the user then picks
    /// which restorable paths to heal before `runRestore`.
    public func prepareRestore(libraryURL: URL, mirrorURL: URL) async {
        guard let report, !isScanning, !isRestoring else { return }
        guard Self.sameRoot(URL(fileURLWithPath: report.libraryRoot, isDirectory: true), libraryURL) else {
            cancelAndClearLibraryState()
            return
        }
        let actionGeneration = generation
        do {
            let plan = try await engine.planRestore(libraryURL: libraryURL, mirrorURL: mirrorURL, libraryReport: report)
            guard generation == actionGeneration else { return }
            restorePlan = plan
            selectedRestorePaths = Set(plan.restorable.map(\.relativePath))
        } catch {
            guard generation == actionGeneration else { return }
            statusMessage = Self.message(for: error)
        }
    }

    /// Drop the current restore plan and its selection — used when the plan is no
    /// longer valid for the active library/mirror.
    public func discardRestorePlan() {
        restorePlan = nil
        selectedRestorePaths = []
    }

    public func toggleRestoreSelection(_ relativePath: String) {
        if selectedRestorePaths.contains(relativePath) {
            selectedRestorePaths.remove(relativePath)
        } else if restorePlan?.restorable.contains(where: { $0.relativePath == relativePath }) == true {
            selectedRestorePaths.insert(relativePath)
        }
    }

    /// Heal the selected paths from the mirror using the pinned context.
    public func runRestore(context: GuardianRestoreContext) async {
        guard !isRestoring, !isScanning, !context.selectedPaths.isEmpty else { return }
        let actionGeneration = generation
        isRestoring = true
        statusMessage = nil
        defer { isRestoring = false }
        do {
            let result = try await engine.runRestore(context: context)
            guard generation == actionGeneration else { return }
            lastRestoreResult = result
            restorePlan = nil
            selectedRestorePaths = []
            await scan()
        } catch {
            guard generation == actionGeneration else {
                // The restore still ran against the library it was started on, and a
                // failure there (a file left in quarantine) must not go unreported.
                // Name that library, since another one is now showing.
                statusMessage = Self.restoreMessage(for: error, inLibraryNamed: context.libraryURL.lastPathComponent)
                return
            }
            statusMessage = Self.message(for: error)
        }
    }

    /// Build a pinned restore context from the current plan and selection.
    public func makeRestoreContext(
        libraryIdentity: GuardianLibraryIdentity,
        libraryURL: URL,
        libraryBookmark: FolderBookmark,
        mirrorURL: URL,
        mirrorBookmark: FolderBookmark
    ) -> GuardianRestoreContext? {
        guard let restorePlan, !selectedRestorePaths.isEmpty else { return nil }
        // Never apply a plan reviewed against one library/mirror to different roots.
        // The plan records the roots it was built for; if they no longer match the
        // roots we are about to act on, refuse rather than restore into the wrong
        // library.
        guard Self.sameRoot(URL(fileURLWithPath: restorePlan.libraryRoot, isDirectory: true), libraryURL),
              Self.sameRoot(URL(fileURLWithPath: restorePlan.mirrorRoot, isDirectory: true), mirrorURL) else {
            return nil
        }
        return GuardianRestoreContext(
            libraryIdentity: libraryIdentity,
            libraryURL: libraryURL,
            libraryBookmark: libraryBookmark,
            mirrorURL: mirrorURL,
            mirrorBookmark: mirrorBookmark,
            plan: restorePlan,
            selectedPaths: selectedRestorePaths
        )
    }

    // MARK: - Scheduling (in-app + catch-up)

    /// Called on launch, wake, and each in-app tick. If auto-scrub is due (including
    /// a single catch-up run missed while the app was quit), runs one scan and
    /// re-anchors the schedule. Never runs restore. Auto-mirror is decided by the
    /// caller via `scheduler.shouldAutoMirror` after a clean, complete scrub.
    @discardableResult
    public func runDueScrubIfNeeded(
        interval: TimeInterval,
        autoScrubEnabled: Bool,
        now: Date = Date()
    ) async -> Bool {
        guard let libraryIdentity, let libraryURL, !isScanning, !isUpdatingTrust else { return false }
        let decision = scheduler.scrubDecision(
            state: scheduleState,
            interval: interval,
            autoScrubEnabled: autoScrubEnabled,
            now: now
        )
        guard decision == .run else { return false }

        let scanGeneration = generation
        isScanning = true
        statusMessage = nil
        let token = GuardianCancellationToken()
        activeToken = token
        var succeeded = false
        do {
            let outcome = try await engine.scan(
                libraryURL: libraryURL,
                libraryIdentity: libraryIdentity,
                isCancelled: { token.isCancelled() }
            )
            guard generation == scanGeneration, !token.isCancelled() else {
                if generation == scanGeneration {
                    isScanning = false
                    activeToken = nil
                }
                return false
            }
            report = outcome.report
            lastScanSummary = Self.summarize(outcome.report)
            succeeded = !outcome.report.partialScan
            if outcome.report.hasCorruption, let notifier {
                notifier.notifyBitRotDetected(
                    libraryName: libraryURL.lastPathComponent,
                    corruptCount: outcome.report.count(of: .corrupt)
                )
            }
        } catch {
            guard generation == scanGeneration, !token.isCancelled() else {
                if generation == scanGeneration {
                    isScanning = false
                    activeToken = nil
                }
                return false
            }
            statusMessage = CoreL10n.text("Chronoframe couldn't complete the scheduled integrity scan. Your files were not changed.")
        }
        if generation == scanGeneration {
            isScanning = false
            activeToken = nil
        }
        guard generation == scanGeneration else { return false }

        scheduleState = scheduler.advance(
            state: scheduleState,
            interval: interval,
            attemptedAt: now,
            succeeded: succeeded
        )
        schedulePersistence.save(scheduleState, for: libraryIdentity)
        return true
    }

    // MARK: - Helpers

    private static func summarize(_ report: GuardianIntegrityReport) -> ScanSummary {
        ScanSummary(
            verified: report.count(of: .verified),
            corrupt: report.count(of: .corrupt),
            modified: report.count(of: .modified),
            missing: report.count(of: .missing),
            newFiles: report.count(of: .new),
            partialScan: report.partialScan,
            generatedAt: report.generatedAt
        )
    }

    private static func message(for error: Error) -> String {
        if let engineError = error as? GuardianEngineError, let description = engineError.errorDescription {
            return description
        }
        if case let GuardianRestoreExecutorError.rollbackFailed(relativePath, _) = error {
            let template = CoreL10n.text(String.LocalizationValue(
                "Chronoframe couldn't restore “%@” or put the original back in its place. The original is kept safe in this library's hidden Guardian quarantine folder, and Chronoframe will try to put it back the next time it restores this library."
            ))
            return String(format: template, relativePath)
        }
        return CoreL10n.text("Chronoframe couldn't complete the Guardian operation. Your files were not changed.")
    }

    /// A restore failure reported after the user moved to another library.
    private static func restoreMessage(for error: Error, inLibraryNamed libraryName: String) -> String {
        if case let GuardianRestoreExecutorError.rollbackFailed(relativePath, _) = error {
            let template = CoreL10n.text(String.LocalizationValue(
                "Chronoframe couldn't restore “%@” in “%@” or put the original back in its place. The original is kept safe in that library's hidden Guardian quarantine folder, and Chronoframe will try to put it back the next time it restores that library."
            ))
            return String(format: template, relativePath, libraryName)
        }
        let template = CoreL10n.text(String.LocalizationValue(
            "Chronoframe couldn't complete the restore in “%@”. Your files were not changed."
        ))
        return String(format: template, libraryName)
    }
}
