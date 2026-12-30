import Foundation
#if canImport(ChronoframeAppCore)
@testable import ChronoframeAppCore
#endif
@testable import ChronoframeApp

/// Folder panels that answer as told, and real bookmarks: a saved folder is followed when it is
/// moved, just as in the app. The bookmarks carry no security scope, which only the sandbox adds.
@MainActor
final class BookmarkingFolderAccess: HeadlessFolderPanels {
    var nextChosenFolder: URL?
    var nextChosenFolders: [URL] = []

    func chooseFolder(startingAt path: String?, prompt: String) -> URL? { nextChosenFolder }
    func chooseFolders(startingAt path: String?, prompt: String) -> [URL] { nextChosenFolders }
    func chooseFolder(openingAt directory: URL, prompt: String) -> URL? { nextChosenFolder }

    nonisolated func makeBookmark(for url: URL, key: String) throws -> FolderBookmark {
        let data = try url.bookmarkData(options: [], includingResourceValuesForKeys: nil, relativeTo: nil)
        return FolderBookmark(key: key, path: url.path, data: data)
    }

    func resolveBookmark(_ bookmark: FolderBookmark) -> ResolvedFolderBookmark? {
        var isStale = false
        guard let found = try? URL(
            resolvingBookmarkData: bookmark.data, options: [.withoutUI, .withoutMounting],
            relativeTo: nil, bookmarkDataIsStale: &isStale
        ) else { return nil }
        // The temporary directory is reached through /var, which is not part of what is tested.
        let url = found.standardizedFileURL
        return ResolvedFolderBookmark(
            url: url, refreshedBookmark: isStale ? try? makeBookmark(for: url, key: bookmark.key) : nil
        )
    }

    func scopedAccess(for bookmarks: [FolderBookmark]) -> SecurityScopedFolderAccess {
        SecurityScopedFolderAccess()
    }

    func verifiedScopedAccess(for bookmarks: [FolderBookmark]) -> ScopedAccessOutcome {
        ScopedAccessOutcome(
            access: SecurityScopedFolderAccess(),
            startedKeys: Set(bookmarks.filter { resolveBookmark($0) != nil }.map(\.key))
        )
    }

    nonisolated func validateFolder(_ url: URL, role: FolderRole) throws {
        var isDirectory: ObjCBool = false
        guard FileManager.default.fileExists(atPath: url.path, isDirectory: &isDirectory) else {
            throw FolderValidationError.pathDoesNotExist(role: role, path: url.path)
        }
        guard isDirectory.boolValue else {
            throw FolderValidationError.notDirectory(role: role, path: url.path)
        }
        guard FileManager.default.isReadableFile(atPath: url.path) else {
            throw FolderValidationError.unreadable(role: role, path: url.path)
        }
        if role == .destination, !FileManager.default.isWritableFile(atPath: url.path) {
            throw FolderValidationError.unwritable(role: role, path: url.path)
        }
    }
}
