import Foundation
#if canImport(ChronoframeAppCore)
import ChronoframeAppCore
#endif

/// One security-scoped bookmark per recent Deduplicate folder, so **Use** can
/// open a folder the sandboxed app has no other access to. A bookmark lives as
/// long as its entry in the recent list.
@MainActor
struct DeduplicateRecentFolderBookmarks {
    static let keyPrefix = "deduplicate.recentFolder."

    let preferencesStore: PreferencesStore
    let folderAccessService: any FolderAccessServicing

    static func key(for folderPath: String) -> String {
        let normalized = URL(fileURLWithPath: folderPath)
            .resolvingSymlinksInPath()
            .standardizedFileURL
            .path
            .precomposedStringWithCanonicalMapping
        return keyPrefix + Data(normalized.utf8).base64EncodedString()
    }

    func store(_ bookmark: FolderBookmark, forFolder folderPath: String) {
        preferencesStore.storeBookmark(
            FolderBookmark(key: Self.key(for: folderPath), path: bookmark.path, data: bookmark.data)
        )
    }

    func forget(folderPath: String) {
        preferencesStore.removeBookmark(for: Self.key(for: folderPath))
    }

    /// Whether two paths name the same place, however they are spelled.
    static func isSameLocation(_ lhs: String, _ rhs: String) -> Bool {
        func canonical(_ path: String) -> String {
            URL(fileURLWithPath: path).resolvingSymlinksInPath().standardizedFileURL.path
                .precomposedStringWithCanonicalMapping
        }
        return canonical(lhs) == canonical(rhs)
    }

    /// Bookmarks the folder whose run was just recorded, while the app can still
    /// reach it, and drops the bookmarks of entries the list no longer holds.
    func remember(folderPath: String, keeping records: [DeduplicateFolderHistoryRecord]) {
        let key = Self.key(for: folderPath)
        if let bookmark = try? folderAccessService.makeBookmark(
            for: URL(fileURLWithPath: folderPath, isDirectory: true),
            key: key
        ) {
            preferencesStore.storeBookmark(bookmark)
        }
        let kept = Set(records.map { Self.key(for: $0.folderPath) })
        for stale in preferencesStore.bookmarkKeys(withPrefix: Self.keyPrefix) where !kept.contains(stale) {
            preferencesStore.removeBookmark(for: stale)
        }
    }

    enum Resolution {
        case folder(URL, FolderBookmark)
        /// The bookmark followed the folder into the Trash; it has been forgotten.
        case inTrash
        /// No bookmark, or one that no longer resolves.
        case unavailable
    }

    func resolve(folderPath: String) -> Resolution {
        let key = Self.key(for: folderPath)
        guard let bookmark = preferencesStore.bookmark(for: key) else { return .unavailable }
        guard let resolved = folderAccessService.resolveBookmark(bookmark) else {
            if !BookmarkPathResolver.shouldPreserveUnresolvedBookmark(bookmark) {
                preferencesStore.removeBookmark(for: key)
            }
            return .unavailable
        }
        if BookmarkPathResolver.wasMovedToTrash(resolved.url, savedAt: bookmark) {
            preferencesStore.removeBookmark(for: key)
            return .inTrash
        }
        let current = resolved.refreshedBookmark ?? bookmark
        if current != bookmark {
            preferencesStore.storeBookmark(current)
        }
        return .folder(resolved.url, current)
    }

    /// Whether nothing is at `path` any more. A folder the sandbox will not let
    /// the app look at is not missing.
    static func folderIsMissing(_ path: String) -> Bool {
        var info = stat()
        guard stat(path, &info) != 0 else { return false }
        return errno == ENOENT || errno == ENOTDIR
    }
}
