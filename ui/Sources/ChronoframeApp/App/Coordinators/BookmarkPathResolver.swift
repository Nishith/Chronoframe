import Foundation
#if canImport(ChronoframeAppCore)
import ChronoframeAppCore
#endif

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

    /// Writes bookmarks for `urls` under indexes 0..<n and removes every other
    /// `manual.sourceItem.*` key, so a shorter list leaves nothing behind.
    func persistSourceItemBookmarks(for urls: [URL]) async {
        let service = folderAccessService
        for (index, url) in urls.enumerated() {
            let key = sourceItemBookmarkKey(index: index)
            let bookmark = await Task.detached(priority: .userInitiated) {
                try? service.makeBookmark(for: url, key: key)
            }.value
            if let bookmark {
                preferencesStore.storeBookmark(bookmark)
            } else {
                // Never leave an older bookmark under an index it no longer describes.
                preferencesStore.removeBookmark(for: key)
            }
        }
        let wanted = Set(urls.indices.map { sourceItemBookmarkKey(index: $0) })
        for key in preferencesStore.bookmarkKeys(withPrefix: Self.sourceItemKeyPrefix) where !wanted.contains(key) {
            preferencesStore.removeBookmark(for: key)
        }
        retainScopedAccess(forProfileName: nil)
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
        let key = bookmarkKey(for: role, profileName: profileName)
        let service = folderAccessService
        let bookmark = await Task.detached(priority: .userInitiated) {
            try? service.makeBookmark(for: url, key: key)
        }.value
        guard let bookmark else { return }
        preferencesStore.storeBookmark(bookmark)
        retainScopedAccess(forProfileName: profileName)
    }

    func removeBookmark(for role: FolderRole, profileName: String?) {
        preferencesStore.removeBookmark(for: bookmarkKey(for: role, profileName: profileName))
    }

    /// `mounting: .never` on launch, so an unmounted share cannot stall it (CF-25).
    func restoreManualPaths(into setupStore: SetupStore, mounting: BookmarkMounting = .allowed) {
        setupStore.sourcePath = preferencesStore.lastManualSourcePath
        setupStore.destinationPath = preferencesStore.lastManualDestinationPath
        setupStore.sourceURL = preferencesStore.lastManualSourcePath.isEmpty ? nil : URL(fileURLWithPath: preferencesStore.lastManualSourcePath)

        if let sourceURL = resolveBookmarkedURL(for: .source, profileName: nil, mounting: mounting) {
            setupStore.sourcePath = sourceURL.path
            setupStore.sourceURL = sourceURL
            preferencesStore.lastManualSourcePath = sourceURL.path
        }

        if let destinationPath = resolveBookmarkedPath(for: .destination, profileName: nil, mounting: mounting) {
            setupStore.destinationPath = destinationPath
            preferencesStore.lastManualDestinationPath = destinationPath
        }

        retainScopedAccess(forProfileName: nil, mounting: mounting)
    }

    func restoreProfilePaths(named profileName: String, into setupStore: SetupStore, mounting: BookmarkMounting = .allowed) {
        setupStore.sourceURL = nil
        if let sourceURL = resolveBookmarkedURL(for: .source, profileName: profileName, mounting: mounting) {
            setupStore.sourcePath = sourceURL.path
            setupStore.sourceURL = sourceURL
        } else {
            if let profile = setupStore.profiles.first(where: { $0.name == profileName }) {
                setupStore.sourcePath = profile.sourcePath
                setupStore.sourceURL = profile.sourcePath.isEmpty ? nil : URL(fileURLWithPath: profile.sourcePath)
            }
        }

        if let destinationPath = resolveBookmarkedPath(for: .destination, profileName: profileName, mounting: mounting) {
            setupStore.destinationPath = destinationPath
        }

        retainScopedAccess(forProfileName: profileName, mounting: mounting)
    }

    private func retainScopedAccess(forProfileName profileName: String?, mounting: BookmarkMounting = .allowed) {
        let keys = [
            bookmarkKey(for: .source, profileName: profileName),
            bookmarkKey(for: .destination, profileName: profileName),
        ]
        var bookmarks = keys.compactMap { preferencesStore.bookmark(for: $0) }
        if profileName == nil {
            bookmarks += sourceItemKeysInIndexOrder().compactMap { preferencesStore.bookmark(for: $0) }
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
            bookmarks += manualKeys.compactMap { preferencesStore.bookmark(for: $0) }
        }

        restoredPathAccess = bookmarks.isEmpty ? nil : folderAccessService.scopedAccess(for: bookmarks, mounting: mounting)
    }

    /// Bookmarks pointing under `/Volumes/` may fail to resolve simply because
    /// the external drive or network share is currently unmounted (especially
    /// with `.withoutMounting`). Preserve those so reconnecting restores access,
    /// while still pruning dead bookmarks on the boot volume.
    static func shouldPreserveUnresolvedBookmark(_ bookmark: FolderBookmark) -> Bool {
        URL(fileURLWithPath: bookmark.path).standardizedFileURL.path.hasPrefix("/Volumes/")
    }

    func resolveBookmarkedURL(for role: FolderRole, profileName: String?, mounting: BookmarkMounting = .allowed) -> URL? {
        let key = bookmarkKey(for: role, profileName: profileName)
        guard let bookmark = preferencesStore.bookmark(for: key) else {
            return nil
        }
        guard let resolvedBookmark = folderAccessService.resolveBookmark(bookmark, mounting: mounting) else {
            if !Self.shouldPreserveUnresolvedBookmark(bookmark) {
                preferencesStore.removeBookmark(for: key)
            }
            return nil
        }

        if let refreshedBookmark = resolvedBookmark.refreshedBookmark {
            preferencesStore.storeBookmark(refreshedBookmark)
        }

        return resolvedBookmark.url
    }

    func resolveBookmarkedPath(for role: FolderRole, profileName: String?, mounting: BookmarkMounting = .allowed) -> String? {
        let key = bookmarkKey(for: role, profileName: profileName)
        guard let bookmark = preferencesStore.bookmark(for: key) else {
            return nil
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
            return nil
        }

        if let refreshedBookmark = resolvedBookmark.refreshedBookmark {
            preferencesStore.storeBookmark(refreshedBookmark)
        }

        return resolvedBookmark.url.path
    }
}
