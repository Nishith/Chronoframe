#if DEBUG
import Foundation
#if canImport(ChronoframeAppCore)
import ChronoframeAppCore
#endif

@MainActor
final class MockOrganizerEngine: OrganizerEngine {
    private let lockRoot = URL(fileURLWithPath: NSTemporaryDirectory())
        .appendingPathComponent("UITestOrganizerEngine-\(UUID().uuidString)", isDirectory: true)
    enum StreamMode {
        case events([RunEvent])
        case fails(Error)
        case pending
    }

    var preflightResult: Result<RunPreflight, Error>
    var startMode: StreamMode
    var resumeMode: StreamMode
    var startConfigurations: [RunConfiguration] = []
    var resumeConfigurations: [RunConfiguration] = []
    var startBatches: [FreeTestBatchSelection] = []
    /// Configurations as passed INTO preflight — unlike
    /// `startConfigurations` (which reflect the canned preflight result),
    /// these record exactly what the caller requested. Watched-import
    /// tests assert against them.
    var preflightConfigurations: [RunConfiguration] = []
    var cancelCallCount = 0
    var pendingContinuation: AsyncThrowingStream<RunEvent, Error>.Continuation?

    init(
        preflightResult: Result<RunPreflight, Error>,
        startMode: StreamMode = .events([]),
        resumeMode: StreamMode = .events([])
    ) {
        self.preflightResult = preflightResult
        self.startMode = startMode
        self.resumeMode = resumeMode
    }

    func preflight(_ configuration: RunConfiguration) async throws -> RunPreflight {
        preflightConfigurations.append(configuration)
        return try preflightResult.get()
    }

    func prepare(_ configuration: RunConfiguration) async throws -> PreparedRun {
        let preflight = try await preflight(configuration)
        let lease = try DestinationOperationLock.acquire(
            destinationRoot: lockRoot,
            surface: "UI test",
            operation: configuration.mode.rawValue
        )
        return PreparedRun(preflight: preflight, lease: lease)
    }

    func start(_ configuration: RunConfiguration) throws -> AsyncThrowingStream<RunEvent, Error> {
        startConfigurations.append(configuration)
        return try makeStream(for: startMode)
    }

    func start(
        _ configuration: RunConfiguration,
        batch: FreeTestBatchSelection
    ) throws -> AsyncThrowingStream<RunEvent, Error> {
        startConfigurations.append(configuration)
        startBatches.append(batch)
        return try makeStream(for: startMode)
    }

    func resume(_ configuration: RunConfiguration) throws -> AsyncThrowingStream<RunEvent, Error> {
        resumeConfigurations.append(configuration)
        return try makeStream(for: resumeMode)
    }

    func cancelCurrentRun() {
        cancelCallCount += 1
        pendingContinuation?.finish()
        pendingContinuation = nil
    }

    private func makeStream(for mode: StreamMode) throws -> AsyncThrowingStream<RunEvent, Error> {
        switch mode {
        case let .events(events):
            return AsyncThrowingStream { continuation in
                Task { @MainActor in
                    for event in events {
                        continuation.yield(event)
                    }
                    continuation.finish()
                }
            }
        case let .fails(error):
            throw error
        case .pending:
            return AsyncThrowingStream { continuation in
                self.pendingContinuation = continuation
            }
        }
    }
}

@MainActor
final class MockDeduplicateEngine: DeduplicateEngine {
    var clustersToEmit: [DuplicateCluster]
    var summary: DeduplicateSummary
    var commitEvents: [DeduplicateCommitEvent]
    var commitErrorForPlan: ((DeduplicationPlan) -> Error)?
    var lastScanConfiguration: DeduplicateConfiguration?
    var lastCommitPlan: DeduplicationPlan?
    var lastCommitConfiguration: DeduplicateConfiguration?

    init(
        clusters: [DuplicateCluster] = [],
        summary: DeduplicateSummary = DeduplicateSummary(),
        commitEvents: [DeduplicateCommitEvent] = [],
        identityOverride: ((PhotoCandidate) -> FileIdentity?)? = nil
    ) {
        self.clustersToEmit = clusters
        var summary = summary
        if summary.scanSnapshot.identitiesByPath.isEmpty {
            summary.scanSnapshot = DeduplicateScanSnapshot(identitiesByPath: Dictionary(
                uniqueKeysWithValues: clusters.flatMap(\.members).map { member in
                    (
                        member.path,
                        identityOverride?(member)
                            ?? FileIdentity(size: member.size, digest: Data(member.path.utf8).base64EncodedString())
                    )
                }
            ))
        }
        self.summary = summary
        self.commitEvents = commitEvents
    }

    func scan(_ configuration: DeduplicateConfiguration) throws -> AsyncThrowingStream<DeduplicateEvent, Error> {
        lastScanConfiguration = configuration
        let clusters = clustersToEmit
        let summary = summary
        return AsyncThrowingStream { continuation in
            Task { @MainActor in
                continuation.yield(.startup)
                for cluster in clusters {
                    continuation.yield(.clusterDiscovered(cluster))
                }
                continuation.yield(.complete(summary))
                continuation.finish()
            }
        }
    }

    func cancelCurrentScan() {}

    func commit(
        plan: DeduplicationPlan,
        configuration: DeduplicateConfiguration
    ) throws -> AsyncThrowingStream<DeduplicateCommitEvent, Error> {
        lastCommitPlan = plan
        lastCommitConfiguration = configuration
        let events = commitEvents
        let error = commitErrorForPlan?(plan)
        return AsyncThrowingStream { continuation in
            Task { @MainActor in
                for event in events {
                    continuation.yield(event)
                }
                continuation.finish(throwing: error)
            }
        }
    }

    func revert(receiptURL: URL, destinationRoot: String) throws -> AsyncThrowingStream<DeduplicateCommitEvent, Error> {
        AsyncThrowingStream { continuation in
            continuation.finish()
        }
    }
}

@MainActor
final class MockFolderAccessService: FolderAccessServicing {
    var nextChosenFolder: URL?
    var chooseFolderCalls: [(startingAt: String?, prompt: String)] = []
    nonisolated(unsafe) var bookmarkURLs: [URL] = []
    var resolvedBookmarks: [String: ResolvedFolderBookmark] = [:]
    nonisolated(unsafe) var validationFailures: [String: Error] = [:]
    /// Force `makeBookmark` to throw the next time it is called for any
    /// of these bookmark keys. Used to verify that the dedupe folder
    /// picker surfaces a transient error instead of silently swallowing
    /// `try?`.
    nonisolated(unsafe) var bookmarkCreationFailures: [String: Error] = [:]
    /// Force `resolveBookmark` to return `nil` for any of these keys.
    /// Used to verify that bootstrap clears the stale path when the
    /// stored bookmark no longer resolves.
    var bookmarkResolutionFailures: Set<String> = []
    /// Every bookmark key resolved or scoped through a `mounting:` call, with
    /// the policy asked for. Lets tests check that launch and background
    /// restores never mount while user-started actions may (CF-25).
    var mountingRequests: [(key: String, mounting: BookmarkMounting)] = []

    func chooseFolder(startingAt path: String?, prompt: String) -> URL? {
        chooseFolderCalls.append((startingAt: path, prompt: prompt))
        return nextChosenFolder
    }

    /// The prompt of every request for the destination panel, the one with a New Folder button.
    var destinationPanelPrompts: [String] = []

    func chooseDestinationFolder(startingAt path: String?, prompt: String) -> URL? {
        destinationPanelPrompts.append(prompt)
        return chooseFolder(startingAt: path, prompt: prompt)
    }

    /// Every `chooseFolder(openingAt:prompt:)` request, in call order.
    var openingAtCalls: [(directory: URL, prompt: String)] = []

    func chooseFolder(openingAt directory: URL, prompt: String) -> URL? {
        openingAtCalls.append((directory: directory, prompt: prompt))
        return nextChosenFolder
    }

    /// The explanation shown in each panel asked for with one.
    var openingAtMessages: [String] = []

    func chooseFolder(openingAt directory: URL, prompt: String, message: String) -> URL? {
        openingAtMessages.append(message)
        return chooseFolder(openingAt: directory, prompt: prompt)
    }

    var nextChosenFolders: [URL] = []

    func chooseFolders(startingAt path: String?, prompt: String) -> [URL] {
        chooseFolderCalls.append((startingAt: path, prompt: prompt))
        return nextChosenFolders
    }

    nonisolated func makeBookmark(for url: URL, key: String) throws -> FolderBookmark {
        if let error = bookmarkCreationFailures[key] {
            throw error
        }
        bookmarkURLs.append(url)
        return FolderBookmark(key: key, path: url.path, data: Data(url.path.utf8))
    }

    /// Snapshot of `openScopedAccessKeys` recorded on each `resolveBookmark` call.
    var openScopesAtResolve: [[[String]]] = []

    /// The single-argument calls are the user-started form (`.allowed`), as in
    /// `FolderAccessService`, so every resolution and scope is recorded once.
    func resolveBookmark(_ bookmark: FolderBookmark) -> ResolvedFolderBookmark? {
        resolveBookmark(bookmark, mounting: .allowed)
    }

    func resolveBookmark(_ bookmark: FolderBookmark, mounting: BookmarkMounting) -> ResolvedFolderBookmark? {
        mountingRequests.append((key: bookmark.key, mounting: mounting))
        openScopesAtResolve.append(openScopedAccessKeys)
        if bookmarkResolutionFailures.contains(bookmark.key) {
            return nil
        }
        return resolvedBookmarks[bookmark.key] ?? ResolvedFolderBookmark(url: URL(fileURLWithPath: bookmark.path))
    }

    /// Bookmark keys of every `scopedAccess` request, in call order. Lets
    /// tests assert that restored paths get session-long sandbox access.
    var scopedAccessRequests: [[String]] = []

    /// Bookmark keys of every scope from `scopedAccess` that is still open. Lets tests
    /// check that work needing sandbox access happens while a scope is held.
    nonisolated(unsafe) var openScopedAccessKeys: [[String]] = []

    func scopedAccess(for bookmarks: [FolderBookmark]) -> SecurityScopedFolderAccess {
        scopedAccess(for: bookmarks, mounting: .allowed)
    }

    func scopedAccess(for bookmarks: [FolderBookmark], mounting: BookmarkMounting) -> SecurityScopedFolderAccess {
        mountingRequests.append(contentsOf: bookmarks.map { (key: $0.key, mounting: mounting) })
        let keys = bookmarks.map(\.key)
        scopedAccessRequests.append(keys)
        openScopedAccessKeys.append(keys)
        return SecurityScopedFolderAccess(onClose: { [weak self] _ in
            guard let self, let index = self.openScopedAccessKeys.firstIndex(of: keys) else { return }
            self.openScopedAccessKeys.remove(at: index)
        })
    }

    /// Bookmark keys whose security scope should report as failed-to-start
    /// from `verifiedScopedAccess`. Watched-source tests use this to
    /// distinguish "volume absent" from "access lost".
    var scopeStartFailures: Set<String> = []

    func verifiedScopedAccess(for bookmarks: [FolderBookmark]) -> ScopedAccessOutcome {
        verifiedScopedAccess(for: bookmarks, mounting: .allowed)
    }

    func verifiedScopedAccess(for bookmarks: [FolderBookmark], mounting: BookmarkMounting) -> ScopedAccessOutcome {
        mountingRequests.append(contentsOf: bookmarks.map { (key: $0.key, mounting: mounting) })
        scopedAccessRequests.append(bookmarks.map(\.key))
        let startedKeys = Set(bookmarks.map(\.key)).subtracting(scopeStartFailures)
        return ScopedAccessOutcome(access: SecurityScopedFolderAccess(), startedKeys: startedKeys)
    }

    /// Snapshot of `openScopedAccessKeys` recorded on each `validateFolder` call.
    nonisolated(unsafe) var openScopesAtValidation: [[[String]]] = []

    /// Fails the next check of a path only, like a folder the sandbox refuses
    /// until the person picks it in the panel.
    nonisolated(unsafe) var validationFailuresOnce: [String: Error] = [:]

    nonisolated func validateFolder(_ url: URL, role: FolderRole) throws {
        openScopesAtValidation.append(openScopedAccessKeys)
        if let error = validationFailuresOnce.removeValue(forKey: url.path) {
            throw error
        }
        if let error = validationFailures[url.path] {
            throw error
        }
    }
}

@MainActor
final class MockFinderService: FinderServicing {
    var openedPaths: [String] = []
    var revealedPaths: [String] = []

    func openPath(_ path: String) {
        openedPaths.append(path)
    }

    func revealInFinder(_ path: String) {
        revealedPaths.append(path)
    }
}

final class MockProfilesRepository: ProfilesRepositorying {
    var profiles: [Profile] = []
    var savedProfiles: [Profile] = []
    var deletedProfileNames: [String] = []
    var loadError: Error?
    var saveError: Error?
    var deleteError: Error?

    func profilesFileURL() -> URL {
        URL(fileURLWithPath: "/tmp/mock-profiles.yaml")
    }

    func loadProfiles() throws -> [Profile] {
        if let loadError {
            throw loadError
        }
        return profiles
    }

    func save(profile: Profile) throws {
        if let saveError {
            throw saveError
        }
        savedProfiles.append(profile)
        profiles.removeAll { $0.name == profile.name }
        profiles.append(profile)
    }

    func deleteProfile(named name: String) throws {
        if let deleteError {
            throw deleteError
        }
        deletedProfileNames.append(name)
        profiles.removeAll { $0.name == name }
    }
}

// MARK: - Photos import doubles

/// Authorized access double so the Photos import scenario renders the browser
/// instead of the permission gate. No real PhotoKit is touched.
final class SamplePhotosLibraryAccess: PhotosLibraryAccessing, @unchecked Sendable {
    func currentAuthorization() -> PhotosAuthorizationStatus { .authorized }
    func requestReadAccess() async -> PhotosAuthorizationStatus { .authorized }
}

/// Fixture catalog for the Photos import scenario.
final class SamplePhotosCatalog: PhotosCatalogReading, @unchecked Sendable {
    private let albumList: [PhotosAlbumSummary]
    private let assetList: [PhotosAssetSummary]

    init(albums: [PhotosAlbumSummary], assets: [PhotosAssetSummary]) {
        self.albumList = albums
        self.assetList = assets
    }

    func albums() -> [PhotosAlbumSummary] { albumList }

    func assetPage(in album: PhotosAlbumSummary, pageIndex: Int, pageSize: Int) -> PhotosCatalogPage {
        let size = max(1, pageSize)
        let start = max(0, pageIndex) * size
        guard start < assetList.count else {
            return .empty(pageIndex: pageIndex, pageSize: size, totalCount: assetList.count)
        }
        let end = min(start + size, assetList.count)
        return PhotosCatalogPage(
            assets: Array(assetList[start..<end]),
            pageIndex: pageIndex,
            pageSize: size,
            totalCount: assetList.count
        )
    }
}

/// Inert exporter — the scenario never runs an actual import.
final class SamplePhotosExporter: PhotosResourceExporting, @unchecked Sendable {
    func originalResources(forAssetID id: String) async throws -> [PhotosExportableResource] { [] }
    func writeResource(_ resource: PhotosExportableResource, to destinationURL: URL) async throws {}
}
#endif
