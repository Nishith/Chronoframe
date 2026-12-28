import Foundation
#if canImport(ChronoframeAppCore)
import ChronoframeAppCore
#endif

@MainActor
final class HistoryCoordinator {
    private let preferencesStore: PreferencesStore
    private let setupStore: SetupStore
    private let historyStore: HistoryStore
    private let runSessionStore: RunSessionStore
    private let deduplicateSessionStore: DeduplicateSessionStore
    private let finderService: any FinderServicing
    private let navigate: @MainActor (AppRoute) -> Void
    private let reportTransientError: @MainActor (String) -> Void
    private let makeSecurityScopeForDestination: @MainActor (String) -> SecurityScopedFolderAccess?
    /// Makes a historical folder the one source folder
    /// (`SetupCoordinator.replaceSources`, which owns the folder list).
    private let replaceSources: @MainActor (String) async -> Void

    init(
        preferencesStore: PreferencesStore,
        setupStore: SetupStore,
        historyStore: HistoryStore,
        runSessionStore: RunSessionStore,
        deduplicateSessionStore: DeduplicateSessionStore,
        finderService: any FinderServicing,
        navigate: @escaping @MainActor (AppRoute) -> Void,
        reportTransientError: @escaping @MainActor (String) -> Void = { _ in },
        makeSecurityScopeForDestination: @escaping @MainActor (String) -> SecurityScopedFolderAccess? = { _ in nil },
        replaceSources: @escaping @MainActor (String) async -> Void
    ) {
        self.preferencesStore = preferencesStore
        self.setupStore = setupStore
        self.historyStore = historyStore
        self.runSessionStore = runSessionStore
        self.deduplicateSessionStore = deduplicateSessionStore
        self.finderService = finderService
        self.navigate = navigate
        self.reportTransientError = reportTransientError
        self.makeSecurityScopeForDestination = makeSecurityScopeForDestination
        self.replaceSources = replaceSources
    }

    /// Triggers a revert of the receipt. Audit receipts go through the
    /// organize Run workspace so progress/summary show up there; dedupe
    /// receipts go through the Deduplicate workspace which already owns
    /// its own commit-progress surface.
    func revertHistoryEntry(_ entry: RunHistoryEntry) {
        guard !runSessionStore.isRunning, !deduplicateSessionStore.isWorking else {
            reportTransientError(String(localized: "Stop the current run before reverting history.", bundle: .module))
            return
        }

        switch entry.kind {
        case .auditReceipt:
            let destinationRoot = receiptDestinationRoot(for: entry)
            navigate(.organize(.run))
            runSessionStore.requestRevert(
                receiptURL: URL(fileURLWithPath: entry.path),
                destinationRoot: destinationRoot,
                securityScope: makeSecurityScopeForDestination(destinationRoot)
            )
        case .dedupeAuditReceipt:
            let destinationRoot = receiptDestinationRoot(for: entry)
            navigate(.deduplicate)
            deduplicateSessionStore.revert(
                receiptURL: URL(fileURLWithPath: entry.path),
                destinationRoot: destinationRoot,
                securityScope: makeSecurityScopeForDestination(destinationRoot)
            )
        case .reorganizeAuditReceipt:
            let destinationRoot = receiptDestinationRoot(for: entry)
            navigate(.organize(.run))
            runSessionStore.requestReorganizeRevert(
                receiptURL: URL(fileURLWithPath: entry.path),
                destinationRoot: destinationRoot,
                securityScope: makeSecurityScopeForDestination(destinationRoot)
            )
        default:
            return
        }
    }

    private func receiptDestinationRoot(for entry: RunHistoryEntry) -> String {
        let receiptURL = URL(fileURLWithPath: entry.path)
        let logDirectory = receiptURL.deletingLastPathComponent()
        if logDirectory.lastPathComponent == ".organize_logs" {
            return logDirectory.deletingLastPathComponent().path
        }
        return historyStore.destinationRoot
    }

    func revealHistoryEntry(_ entry: RunHistoryEntry) {
        finderService.revealInFinder(entry.path)
    }

    func openHistoryEntry(_ entry: RunHistoryEntry) {
        finderService.openPath(entry.path)
    }

    func useHistoricalSource(_ record: TransferredSourceRecord) async {
        // CF-31: Setup stays as the run started it until the run ends.
        guard !runSessionStore.isRunning, !runSessionStore.isCancelling else { return }
        await replaceSources(record.sourcePath)
        navigate(.organize(.setup))
    }

    func revealTransferredSource(_ record: TransferredSourceRecord) {
        finderService.revealInFinder(record.sourcePath)
    }

    func forgetTransferredSource(_ record: TransferredSourceRecord) {
        historyStore.removeTransferredSource(record)
    }
}
