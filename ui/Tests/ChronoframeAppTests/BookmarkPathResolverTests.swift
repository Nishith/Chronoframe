#if canImport(ChronoframeAppCore)
import ChronoframeAppCore
#endif
import Foundation
import XCTest
@testable import ChronoframeApp

final class BookmarkPathResolverTests: XCTestCase {
    @MainActor
    func testRestoreManualPathsRefreshesResolvedBookmarks() {
        let harness = AppStateHarness()
        let resolver = BookmarkPathResolver(
            preferencesStore: harness.preferencesStore,
            folderAccessService: harness.folderAccessService
        )

        harness.preferencesStore.storeBookmark(
            FolderBookmark(key: "manual.source", path: "/Volumes/OldCard", data: Data([0x01]))
        )
        harness.preferencesStore.storeBookmark(
            FolderBookmark(key: "manual.destination", path: "/Volumes/OldArchive", data: Data([0x02]))
        )
        harness.folderAccessService.resolvedBookmarks["manual.destination"] = ResolvedFolderBookmark(
            url: URL(fileURLWithPath: "/Volumes/NewArchive"),
            refreshedBookmark: FolderBookmark(key: "manual.destination", path: "/Volumes/NewArchive", data: Data([0x22]))
        )

        resolver.restoreManualPaths(into: harness.setupStore)

        // The source folders are SetupCoordinator's to restore, from one list.
        XCTAssertEqual(harness.setupStore.sourcePath, "")
        XCTAssertEqual(harness.preferencesStore.bookmark(for: "manual.source")?.path, "/Volumes/OldCard")
        XCTAssertEqual(harness.setupStore.destinationPath, "/Volumes/NewArchive")
        XCTAssertEqual(harness.preferencesStore.lastManualDestinationPath, "/Volumes/NewArchive")
        XCTAssertEqual(harness.preferencesStore.bookmark(for: "manual.destination")?.path, "/Volumes/NewArchive")
    }

    /// Restoring a bookmarked path must also start session-long
    /// security-scope access. Resolving alone returns a bare path the sandbox
    /// won't let the app read — the Setup contact sheet then shows
    /// "No previewable frames" for a folder full of photos, because only
    /// in-run engine work acquired scope.
    @MainActor
    func testRestoreManualPathsAcquiresSessionScopedAccess() {
        let harness = AppStateHarness()
        let resolver = BookmarkPathResolver(
            preferencesStore: harness.preferencesStore,
            folderAccessService: harness.folderAccessService
        )

        harness.preferencesStore.storeBookmark(
            FolderBookmark(key: "manual.source", path: "/Volumes/Card", data: Data([0x01]))
        )
        harness.preferencesStore.storeBookmark(
            FolderBookmark(key: "manual.destination", path: "/Volumes/Archive", data: Data([0x02]))
        )

        resolver.restoreManualPaths(into: harness.setupStore)

        XCTAssertEqual(
            harness.folderAccessService.scopedAccessRequests,
            [["manual.source", "manual.destination"]]
        )
    }

    /// When a profile has no profile-specific bookmarks but manual bookmarks
    /// exist (e.g. a profile imported via CLI with YAML paths), the manual
    /// bookmarks are used as a fallback so the sandbox scope is not dropped.
    @MainActor
    func testRestoreProfilePathsFallsBackToManualBookmarksWhenProfileBookmarksAbsent() {
        let harness = AppStateHarness()
        let resolver = BookmarkPathResolver(
            preferencesStore: harness.preferencesStore,
            folderAccessService: harness.folderAccessService
        )

        harness.preferencesStore.storeBookmark(
            FolderBookmark(key: "manual.source", path: "/Volumes/Card", data: Data([0x01]))
        )
        harness.preferencesStore.storeBookmark(
            FolderBookmark(key: "manual.destination", path: "/Volumes/Archive", data: Data([0x02]))
        )

        // Profile "Trip" has paths stored in SetupStore but no bookmark blobs.
        resolver.restoreProfilePaths(named: "Trip", into: harness.setupStore)

        XCTAssertEqual(
            harness.folderAccessService.scopedAccessRequests,
            [["manual.source", "manual.destination"]],
            "Should fall back to manual bookmarks when profile bookmarks are absent"
        )
    }

    /// Profile restores acquire scope under the profile's bookmark keys, and
    /// a restore with no stored bookmarks must not request scope at all.
    @MainActor
    func testRestoreProfilePathsAcquiresScopeOnlyForStoredBookmarks() {
        let harness = AppStateHarness()
        let resolver = BookmarkPathResolver(
            preferencesStore: harness.preferencesStore,
            folderAccessService: harness.folderAccessService
        )

        resolver.restoreProfilePaths(named: "Trip", into: harness.setupStore)
        XCTAssertTrue(harness.folderAccessService.scopedAccessRequests.isEmpty)

        harness.preferencesStore.storeBookmark(
            FolderBookmark(key: "profile.Trip.source", path: "/Volumes/Card", data: Data([0x01]))
        )
        resolver.restoreProfilePaths(named: "Trip", into: harness.setupStore)
        XCTAssertEqual(
            harness.folderAccessService.scopedAccessRequests,
            [["profile.Trip.source"]]
        )
    }

    // MARK: - Folder list bookmarks (CLP WP-04)

    @MainActor
    func testRetainScopedAccessIncludesSourceItems() async {
        let harness = AppStateHarness()
        let resolver = BookmarkPathResolver(
            preferencesStore: harness.preferencesStore,
            folderAccessService: harness.folderAccessService
        )
        harness.preferencesStore.storeBookmark(
            FolderBookmark(key: "manual.source", path: "/Volumes/Card", data: Data([0x01]))
        )
        harness.preferencesStore.storeBookmark(
            FolderBookmark(key: "manual.destination", path: "/Volumes/Archive", data: Data([0x02]))
        )
        for index in [1, 0] {
            harness.preferencesStore.storeBookmark(
                FolderBookmark(key: "manual.sourceItem.\(index)", path: "/Volumes/Item\(index)", data: Data([0x10]))
            )
        }

        resolver.restoreManualPaths(into: harness.setupStore)

        XCTAssertEqual(
            harness.folderAccessService.scopedAccessRequests,
            [["manual.source", "manual.destination", "manual.sourceItem.0", "manual.sourceItem.1"]]
        )

        // A profile restore does not hold the folder list's scope.
        harness.folderAccessService.scopedAccessRequests = []
        harness.preferencesStore.storeBookmark(
            FolderBookmark(key: "profile.Trip.source", path: "/Volumes/Card", data: Data([0x03]))
        )
        harness.preferencesStore.storeBookmark(
            FolderBookmark(key: "profile.Trip.destination", path: "/Volumes/Archive", data: Data([0x04]))
        )
        resolver.restoreProfilePaths(named: "Trip", into: harness.setupStore)
        XCTAssertEqual(
            harness.folderAccessService.scopedAccessRequests,
            [["profile.Trip.source", "profile.Trip.destination"]]
        )

        // After a list change: the listed folders and the destination.
        harness.folderAccessService.scopedAccessRequests = []
        resolver.retainManualScopedAccess(
            sources: [FolderBookmark(key: "manual.sourceItem.0", path: "/Volumes/New", data: Data([0x11]))],
            mounting: .never
        )
        XCTAssertEqual(
            harness.folderAccessService.scopedAccessRequests,
            [["manual.destination", "manual.sourceItem.0"]]
        )
    }

    // CF-25: Unresolved bookmarks under /Volumes/ represent unmounted drives or
    // network shares (when resolved with .withoutMounting) and must be preserved
    // across relaunches, while broken local-disk bookmarks are still pruned.
    @MainActor
    func testRestoreManualPathsPreservesUnmountedVolumeBookmarksAndPrunesLocalDeadBookmarks() {
        let harness = AppStateHarness()
        let resolver = BookmarkPathResolver(
            preferencesStore: harness.preferencesStore,
            folderAccessService: harness.folderAccessService
        )

        harness.preferencesStore.storeBookmark(
            FolderBookmark(key: "manual.source", path: "/Volumes/OfflineNAS/Inbox", data: Data([0x01]))
        )
        harness.preferencesStore.storeBookmark(
            FolderBookmark(key: "manual.destination", path: "/Users/example/DeletedArchive", data: Data([0x02]))
        )
        harness.folderAccessService.bookmarkResolutionFailures = ["manual.source", "manual.destination"]

        resolver.restoreManualPaths(into: harness.setupStore)

        XCTAssertNotNil(
            harness.preferencesStore.bookmark(for: "manual.source"),
            "Unmounted /Volumes/ bookmark must be preserved so reconnecting the drive restores access"
        )
        XCTAssertNil(
            harness.preferencesStore.bookmark(for: "manual.destination"),
            "Dead non-/Volumes/ bookmark should still be removed"
        )

        // Symmetric check for resolveBookmarkedPath (destination under /Volumes/ vs local).
        harness.preferencesStore.storeBookmark(
            FolderBookmark(key: "manual.destination", path: "/Volumes/OfflineNAS/Archive", data: Data([0x03]))
        )
        harness.folderAccessService.bookmarkResolutionFailures = ["manual.destination"]
        XCTAssertNil(resolver.resolveBookmarkedPath(for: .destination, profileName: nil))
        XCTAssertNotNil(
            harness.preferencesStore.bookmark(for: "manual.destination"),
            "resolveBookmarkedPath must also preserve unresolved /Volumes/ bookmarks"
        )
    }
}
