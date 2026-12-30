import Foundation
#if canImport(ChronoframeAppCore)
import ChronoframeAppCore
#endif

/// A saved folder that was moved or renamed in Finder. Its bookmark follows it,
/// and the person is told once, when the new place is saved.
struct FollowedFolder: Equatable {
    let from: String
    let to: String

    var message: String {
        AppLocalization.format(
            "“%@” was moved or renamed and is now at %@. Chronoframe is using it there.",
            URL(fileURLWithPath: from).lastPathComponent,
            to
        )
    }
}

@MainActor
final class BookmarkPathResolver {
    private let preferencesStore: PreferencesStore
    private let folderAccessService: any FolderAccessServicing

    /// Session-long security-scope access for the folders restored from
    /// bookmarks. Resolving a bookmark alone does not grant sandbox read
    /// access — without starting the scope, surfaces that read the restored
    /// path directly (the Setup contact sheet) see an unreadable folder until
    /// a run acquires its own per-run scope. Replaced wholesale on each
    /// restore; the superseded token stops access when it deinitializes.
    private var restoredPathAccess: SecurityScopedFolderAccess?
    /// The saved paths `restoredPathAccess` was opened for.
    private var restoredPaths: [String] = []

    /// The session's access and the saved paths it was asked for, so work that
    /// outlives a change to the list can hold on to it. A path listed here may
    /// still be closed (its bookmark did not start), so check that it opens.
    var sessionAccess: (access: SecurityScopedFolderAccess, paths: [String])? {
        restoredPathAccess.map { ($0, restoredPaths) }
    }

    /// Saved paths of folders found in the Trash during the current restore
    /// pass, for the one message that names them (chronoframe-planning#104).
    private(set) var trashedFolderPaths: [String] = []

    /// Consumes and returns the saved paths of folders found in the Trash so
    /// older launch warnings never linger after folders are restored.
    func takeTrashedFolderPaths() -> [String] {
        let paths = trashedFolderPaths
        trashedFolderPaths = []
        return paths
    }

    /// Followed folders not yet announced (chronoframe-planning#170).
    private var followedFolders: [FollowedFolder] = []
    /// Called when one is added.
    var onFollowedFolder: (() -> Void)?

    func takeFollowedFolders() -> [FollowedFolder] {
        let folders = followedFolders
        followedFolders = []
        return folders
    }

    /// Records a saved folder now found at another place. The caller saves the new
    /// place, or it would be announced again. False when it is where it was.
    @discardableResult
    func noteIfFollowed(from path: String, to newPath: String) -> Bool {
        guard !path.isEmpty, !DeduplicateRecentFolderBookmarks.isSameLocation(path, newPath) else { return false }
        let folder = FollowedFolder(from: path, to: newPath)
        // One folder can be saved in several places.
        if !followedFolders.contains(folder) {
            followedFolders.append(folder)
            onFollowedFolder?()
        }
        return true
    }

    /// `noteIfFollowed(from:to:)` for a bookmark, returning the one to save. `shownPath` is
    /// where the person last saw the folder: opening it during a session can already have
    /// refreshed the bookmark's own path.
    func followed(
        _ resolved: ResolvedFolderBookmark, savedAt bookmark: FolderBookmark, shownPath: String = ""
    ) -> FolderBookmark? {
        let path = resolved.url.path
        if noteIfFollowed(from: bookmark.path, to: path) {
            return FolderBookmark(key: bookmark.key, path: path, data: resolved.refreshedBookmark?.data ?? bookmark.data)
        }
        // Still there: another folder than this bookmark's, so not a move.
        if !FileManager.default.fileExists(atPath: shownPath) {
            noteIfFollowed(from: shownPath, to: path)
        }
        return resolved.refreshedBookmark
    }

    private enum BookmarkResolution {
        case resolved(URL)
        case movedToTrash
        case unresolved
    }

    /// A bookmark follows its folder, so a saved folder that was thrown away
    /// resolves inside the Trash. One already in the Trash when it was chosen
    /// is left alone.
    static func wasMovedToTrash(_ url: URL, savedAt bookmark: FolderBookmark) -> Bool {
        func isInTrash(_ path: String) -> Bool {
            URL(fileURLWithPath: path).pathComponents.contains { $0 == ".Trash" || $0 == ".Trashes" }
        }
        return isInTrash(url.path) && !isInTrash(bookmark.path)
    }

    /// Records a saved folder that is now in the Trash. False when it isn't.
    func noteIfMovedToTrash(_ url: URL, savedAt bookmark: FolderBookmark) -> Bool {
        guard Self.wasMovedToTrash(url, savedAt: bookmark) else { return false }
        if !trashedFolderPaths.contains(bookmark.path) {
            trashedFolderPaths.append(bookmark.path)
        }
        return true
    }

    /// The folder is back where it was saved, or was removed from the list.
    func forgetTrashed(path: String) {
        trashedFolderPaths.removeAll { $0 == path }
    }

    init(
        preferencesStore: PreferencesStore,
        folderAccessService: any FolderAccessServicing
    ) {
        self.preferencesStore = preferencesStore
        self.folderAccessService = folderAccessService
    }

    func bookmarkKey(for role: FolderRole, profileName: String?) -> String {
        if let profileName {
            return "profile.\(profileName).\(role.rawValue)"
        }
        return "manual.\(role.rawValue)"
    }

    private static let sourceItemKeyPrefix = "manual.sourceItem."

    func sourceItemBookmarkKey(index: Int) -> String {
        "\(Self.sourceItemKeyPrefix)\(index)"
    }

    func sourceItemKeysInIndexOrder() -> [String] {
        preferencesStore.bookmarkKeys(withPrefix: Self.sourceItemKeyPrefix)
            .compactMap { key -> (index: Int, key: String)? in
                guard let index = Int(key.dropFirst(Self.sourceItemKeyPrefix.count)) else { return nil }
                return (index, key)
            }
            .sorted { $0.index < $1.index }
            .map(\.key)
    }

    func persistBookmark(for url: URL, role: FolderRole, profileName: String?) async {
        trashedFolderPaths.removeAll { $0 == url.path }
        let key = bookmarkKey(for: role, profileName: profileName)
        let service = folderAccessService
        let bookmark = await Task.detached(priority: .userInitiated) {
            try? service.makeBookmark(for: url, key: key)
        }.value
        if let bookmark {
            preferencesStore.storeBookmark(bookmark)
        } else if preferencesStore.bookmark(for: key)?.path != url.path {
            // Never leave another folder's bookmark under the key: it would
            // bring that folder back at the next launch.
            if role == .destination,
               let saved = preferencesStore.bookmark(for: PreferencesStore.historyDestinationBookmarkKey(for: url.path)),
               saved.path == url.path {
                preferencesStore.storeBookmark(FolderBookmark(key: key, path: saved.path, data: saved.data))
            } else {
                preferencesStore.removeBookmark(for: key)
            }
        }
        // The folder just chosen is mounted; the other saved ones may be on a
        // share that isn't, and this must not mount it.
        retainScopedAccess(forProfileName: profileName, mounting: .never)
    }

    func removeBookmark(for role: FolderRole, profileName: String?) {
        preferencesStore.removeBookmark(for: bookmarkKey(for: role, profileName: profileName))
    }

    /// `mounting: .never` on launch, so an unmounted share cannot stall it (CF-25).
    /// Restores the destination and opens session access to the saved folders.
    /// The source folders are restored by `SetupCoordinator`, from one list.
    func restoreManualPaths(into setupStore: SetupStore, mounting: BookmarkMounting = .allowed) {
        setupStore.destinationPath = preferencesStore.lastManualDestinationPath

        switch resolveBookmarkOutcome(for: .destination, profileName: nil, mounting: mounting) {
        case let .resolved(destinationURL):
            setupStore.destinationPath = destinationURL.path
            preferencesStore.lastManualDestinationPath = destinationURL.path
        case .movedToTrash:
            // A thrown-away folder must not stay chosen: a copy could go to it.
            setupStore.destinationPath = ""
            preferencesStore.lastManualDestinationPath = ""
        case .unresolved:
            break
        }

        retainScopedAccess(forProfileName: nil, mounting: mounting)
    }

    func restoreProfilePaths(named profileName: String, into setupStore: SetupStore, mounting: BookmarkMounting = .allowed) {
        setupStore.sourceURL = nil
        switch resolveBookmarkOutcome(for: .source, profileName: profileName, mounting: mounting) {
        case let .resolved(sourceURL):
            setupStore.sourcePath = sourceURL.path
            setupStore.sourceURL = sourceURL
        case .movedToTrash:
            setupStore.sourcePath = ""
            setupStore.sourceURL = nil
        case .unresolved:
            if let profile = setupStore.profiles.first(where: { $0.name == profileName }) {
                setupStore.sourcePath = profile.sourcePath
                setupStore.sourceURL = profile.sourcePath.isEmpty ? nil : URL(fileURLWithPath: profile.sourcePath)
            }
        }

        switch resolveBookmarkOutcome(for: .destination, profileName: profileName, mounting: mounting) {
        case let .resolved(destinationURL):
            setupStore.destinationPath = destinationURL.path
        case .movedToTrash:
            setupStore.destinationPath = ""
        case .unresolved:
            break
        }

        retainScopedAccess(forProfileName: profileName, mounting: mounting)
    }

    /// Session access to the listed source folders and the manual destination,
    /// after the list changed.
    func retainManualScopedAccess(sources: [FolderBookmark], mounting: BookmarkMounting) {
        let destination = preferencesStore.bookmark(for: bookmarkKey(for: .destination, profileName: nil))
        let bookmarks = [destination].compactMap { $0 } + sources.filter { !$0.data.isEmpty }
        retain(bookmarks, mounting: mounting)
    }

    private func retain(_ bookmarks: [FolderBookmark], mounting: BookmarkMounting) {
        restoredPathAccess = bookmarks.isEmpty ? nil : folderAccessService.scopedAccess(for: bookmarks, mounting: mounting)
        restoredPaths = bookmarks.map(\.path)
    }

    private func retainScopedAccess(forProfileName profileName: String?, mounting: BookmarkMounting = .allowed) {
        let keys = [
            bookmarkKey(for: .source, profileName: profileName),
            bookmarkKey(for: .destination, profileName: profileName),
        ]
        var bookmarks = keys.compactMap { preferencesStore.bookmark(for: $0) }.filter { !$0.data.isEmpty }
        if profileName == nil {
            bookmarks += sourceItemKeysInIndexOrder()
                .compactMap { preferencesStore.bookmark(for: $0) }
                .filter { !$0.data.isEmpty }
        }

        // When profile-specific bookmarks are absent or partial (e.g. a profile
        // imported via CLI with YAML paths but no Finder-picked bookmark blobs),
        // supplement with manual bookmarks so that sandbox access acquired at
        // launch is not dropped. Without this, the contact sheet and other
        // sandboxed reads lose access to the same folders the manual scope covers.
        if profileName != nil, bookmarks.count < keys.count {
            let manualKeys = [
                bookmarkKey(for: .source, profileName: nil),
                bookmarkKey(for: .destination, profileName: nil),
            ]
            bookmarks += manualKeys
                .compactMap { preferencesStore.bookmark(for: $0) }
                .filter { !$0.data.isEmpty }
        }

        retain(bookmarks, mounting: mounting)
    }

    /// Bookmarks pointing under `/Volumes/` may fail to resolve simply because
    /// the external drive or network share is currently unmounted (especially
    /// with `.withoutMounting`). Preserve those so reconnecting restores access,
    /// while still pruning dead bookmarks on the boot volume.
    static func shouldPreserveUnresolvedBookmark(_ bookmark: FolderBookmark) -> Bool {
        URL(fileURLWithPath: bookmark.path).standardizedFileURL.path.hasPrefix("/Volumes/")
    }

    func resolveBookmarkedURL(for role: FolderRole, profileName: String?, mounting: BookmarkMounting = .allowed) -> URL? {
        guard case let .resolved(url) = resolveBookmarkOutcome(for: role, profileName: profileName, mounting: mounting) else {
            return nil
        }
        return url
    }

    func resolveBookmarkedPath(for role: FolderRole, profileName: String?, mounting: BookmarkMounting = .allowed) -> String? {
        resolveBookmarkedURL(for: role, profileName: profileName, mounting: mounting)?.path
    }

    private func resolveBookmarkOutcome(
        for role: FolderRole,
        profileName: String?,
        mounting: BookmarkMounting
    ) -> BookmarkResolution {
        let key = bookmarkKey(for: role, profileName: profileName)
        guard let bookmark = preferencesStore.bookmark(for: key) else {
            return .unresolved
        }
        // Phase 1 finding #5: when the cached bookmark no longer
        // resolves (app re-installed, sandbox metadata wiped, local folder
        // deleted), drop it from preferences instead of leaving it to
        // re-fail every launch. Preserve /Volumes/ bookmarks so an ejected
        // drive or unmounted share is not permanently forgotten.
        guard let resolvedBookmark = folderAccessService.resolveBookmark(bookmark, mounting: mounting) else {
            if !Self.shouldPreserveUnresolvedBookmark(bookmark) {
                preferencesStore.removeBookmark(for: key)
            }
            return .unresolved
        }

        if noteIfMovedToTrash(resolvedBookmark.url, savedAt: bookmark) {
            preferencesStore.removeBookmark(for: key)
            return .movedToTrash
        }

        let shownPath = role == .destination && profileName == nil ? preferencesStore.lastManualDestinationPath : ""
        if let current = followed(resolvedBookmark, savedAt: bookmark, shownPath: shownPath) {
            preferencesStore.storeBookmark(current)
        }

        return .resolved(resolvedBookmark.url)
    }
}
