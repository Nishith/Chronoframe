import Foundation
import XCTest
@testable import ChronoframeAppCore

final class ModelAndServiceTests: XCTestCase {
    func testRunStatusMappingAndIssueRendering() {
        XCTAssertEqual(RunStatus(backendStatus: "dry_run_finished"), .dryRunFinished)
        XCTAssertEqual(RunStatus(backendStatus: "finished"), .finished)
        XCTAssertEqual(RunStatus(backendStatus: "nothing_to_copy"), .nothingToCopy)
        XCTAssertEqual(RunStatus(backendStatus: "cancelled"), .cancelled)
        XCTAssertEqual(RunStatus(backendStatus: "idle"), .idle)
        XCTAssertEqual(RunStatus(backendStatus: "mystery"), .failed)

        XCTAssertEqual(RunIssue(severity: .info, message: "Started").renderedLine, "ℹ Started")
        XCTAssertEqual(RunIssue(severity: .warning, message: "Slow disk").renderedLine, "⚠ Slow disk")
        XCTAssertEqual(RunIssue(severity: .error, message: "Copy failed").renderedLine, "ERROR: Copy failed")
    }

    func testPhaseAndSidebarMetadataAreNonEmpty() {
        XCTAssertEqual(SidebarDestination.primaryNavigationCases, [.organize, .photos, .deduplicate, .verify])
        XCTAssertTrue(SidebarDestination.allCases.contains(.profiles))
        XCTAssertFalse(SidebarDestination.primaryNavigationCases.contains(.profiles))
        XCTAssertTrue(SidebarDestination.allCases.contains(.guardian))
        XCTAssertEqual(SidebarDestination.primaryNavigationCases.contains(.guardian), GuardianCapability.isEnabled)

        for phase in RunPhase.allCases {
            XCTAssertFalse(phase.title.isEmpty)
            XCTAssertFalse(phase.runningTitle.isEmpty)
        }

        for destination in SidebarDestination.allCases {
            XCTAssertFalse(destination.title.isEmpty)
            XCTAssertFalse(destination.subtitle.isEmpty)
            XCTAssertFalse(destination.systemImage.isEmpty)
        }

        for kind in RunHistoryEntryKind.allCases {
            XCTAssertFalse(kind.title.isEmpty)
            XCTAssertFalse(kind.systemImage.isEmpty)
        }
    }

    func testOrganizerEngineErrorsExposeDescriptions() {
        let errors: [OrganizerEngineError] = [
            .profileNotFound("travel"),
            .sourceDoesNotExist("/tmp/source"),
            .destinationMissing,
            .failedToLaunch("boom"),
            .invalidPreflight("bad input"),
            .invalidOutput("not json"),
        ]

        for error in errors {
            XCTAssertFalse((error.errorDescription ?? "").isEmpty)
        }
    }

    @MainActor
    func testFinderServiceIgnoresEmptyPaths() {
        let service = FinderService()
        service.openPath("")
        service.revealInFinder("")
    }

    /// Phase 1 finding #5 regression: a corrupt bookmark used to
    /// produce a fabricated `URL(fileURLWithPath: bookmark.path)`
    /// fallback that callers couldn't tell apart from a real resolution.
    /// `startAccessingSecurityScopedResource` returned false on that
    /// URL, so sandboxed runs hit `EPERM` deep in file enumeration with
    /// no clear diagnosis. `resolveBookmark` now returns `nil` instead,
    /// letting callers explicitly drop the stale bookmark and prompt
    /// for a re-pick.
    @MainActor
    func testFolderAccessServiceReturnsNilForInvalidBookmark() {
        let service = FolderAccessService()
        let bookmark = FolderBookmark(key: "manual.source", path: "/tmp/fallback", data: Data([0x00, 0x01]))

        XCTAssertNil(service.resolveBookmark(bookmark))
    }

    @MainActor
    func testFolderAccessServiceAvoidsStaleVolumePaths() {
        // A /Volumes/ path that doesn't exist (stale bookmark, ejected drive,
        // or network mount that isn't currently available) falls back to home.
        XCTAssertEqual(
            FolderAccessService.initialPanelDirectoryURL(startingAt: "/Volumes/Photos/Large Library").path,
            FileManager.default.homeDirectoryForCurrentUser.path
        )
    }

    @MainActor
    func testFolderAccessServiceStartsPickerAtParentOfLocalSavedFolder() {
        XCTAssertEqual(
            FolderAccessService.initialPanelDirectoryURL(startingAt: "/Users/example/Pictures/Library").path,
            "/Users/example/Pictures"
        )
        XCTAssertEqual(
            FolderAccessService.initialPanelDirectoryURL(startingAt: "  ").path,
            FileManager.default.homeDirectoryForCurrentUser.path
        )
    }

    @MainActor
    func testFolderAccessServiceStartsPickerAtParentOfExistingLocalFolderWithOrWithoutNetworkStart() throws {
        let root = URL(fileURLWithPath: NSTemporaryDirectory())
            .appendingPathComponent("FolderAccessPanel-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }

        let expectedParent = URL(fileURLWithPath: root.path, isDirectory: true)
            .standardizedFileURL
            .deletingLastPathComponent()
            .path

        XCTAssertEqual(
            FolderAccessService.initialPanelDirectoryURL(startingAt: root.path, allowNetworkStart: false).path,
            expectedParent
        )
        XCTAssertEqual(
            FolderAccessService.initialPanelDirectoryURL(startingAt: root.path, allowNetworkStart: true).path,
            expectedParent
        )
    }

    @MainActor
    func testFolderAccessServiceDoesNotProbeProtectedMediaLibraryPaths() {
        let home = FileManager.default.homeDirectoryForCurrentUser.path

        XCTAssertEqual(
            FolderAccessService.initialPanelDirectoryURL(startingAt: "\(home)/Music/iTunes").path,
            home
        )
        XCTAssertEqual(
            FolderAccessService.initialPanelDirectoryURL(startingAt: "\(home)/Movies/Archive").path,
            home
        )
    }

    @MainActor
    func testOpeningAtExistingLocalFolderStartsThere() throws {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("FolderAccessOpeningAt-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }

        // Unlike `initialPanelDirectoryURL`, which opens at the parent, this opens in the folder itself.
        XCTAssertEqual(
            FolderAccessService.panelDirectoryURL(openingAt: root).standardizedFileURL.path,
            root.standardizedFileURL.path
        )
    }

    @MainActor
    func testOpeningAtProtectedMediaLibraryFallsBackToTheStartingPlace() throws {
        let home = FileManager.default.homeDirectoryForCurrentUser
        let fallback = FolderAccessService.initialPanelDirectoryURL(startingAt: nil).path
        var checkedAnExistingLibrary = false
        for name in ["Music", "Movies"] {
            let library = home.appendingPathComponent(name, isDirectory: true)
            XCTAssertEqual(FolderAccessService.panelDirectoryURL(openingAt: library.appendingPathComponent("Archive")).path, fallback)
            var isDirectory: ObjCBool = false
            if FileManager.default.fileExists(atPath: library.path, isDirectory: &isDirectory), isDirectory.boolValue {
                checkedAnExistingLibrary = true
                XCTAssertEqual(FolderAccessService.panelDirectoryURL(openingAt: library).path, fallback, name)
            }
        }
        try XCTSkipUnless(checkedAnExistingLibrary, "No ~/Music or ~/Movies folder on this machine to open inside.")
    }

    @MainActor
    func testOpeningAtMissingFolderFallsBack() throws {
        let missing = FileManager.default.temporaryDirectory
            .appendingPathComponent("FolderAccessMissing-\(UUID().uuidString)", isDirectory: true)
        let fallback = FolderAccessService.initialPanelDirectoryURL(startingAt: nil).path

        XCTAssertEqual(FolderAccessService.panelDirectoryURL(openingAt: missing).path, fallback)

        // A regular file is not a folder to open in.
        let file = FileManager.default.temporaryDirectory
            .appendingPathComponent("FolderAccessFile-\(UUID().uuidString)")
        try Data([1]).write(to: file)
        defer { try? FileManager.default.removeItem(at: file) }
        XCTAssertEqual(FolderAccessService.panelDirectoryURL(openingAt: file).path, fallback)
    }

    @MainActor
    func testProtocolDefaultForwardsToStartingAt() {
        let recorder = StartingAtRecordingFolderAccess()
        recorder.chosen = URL(fileURLWithPath: "/tmp/chosen")
        let directory = URL(fileURLWithPath: "/Users/example/Pictures", isDirectory: true)

        let result = (recorder as any FolderAccessServicing).chooseFolder(openingAt: directory, prompt: "Choose Source")

        XCTAssertEqual(result?.path, "/tmp/chosen")
        XCTAssertEqual(recorder.requests.count, 1)
        XCTAssertEqual(recorder.requests.first?.startingAt, "/Users/example/Pictures")
        XCTAssertEqual(recorder.requests.first?.prompt, "Choose Source")
    }

    func testRealHomeDirectoryIsNotInsideAContainer() throws {
        let home = FolderAccessService.realHomeDirectoryURL()

        XCTAssertFalse(home.path.contains("/Library/Containers/"))
        XCTAssertTrue(home.path.hasPrefix("/"))
        let entry = try XCTUnwrap(getpwuid(getuid()))
        XCTAssertEqual(home.path, URL(fileURLWithPath: String(cString: entry.pointee.pw_dir)).path)
    }

    // CF-25: launch and background restores resolve with .withoutMounting so
    // disconnected network shares or ejected volumes never stall them; a
    // user-started action may still mount the share.
    @MainActor
    func testBookmarkResolutionOptionsMountOnlyWhenAllowed() {
        let never = FolderAccessService.bookmarkResolutionOptions(for: .never)
        XCTAssertTrue(never.contains(.withSecurityScope))
        XCTAssertTrue(never.contains(.withoutUI))
        XCTAssertTrue(never.contains(.withoutMounting))

        let allowed = FolderAccessService.bookmarkResolutionOptions(for: .allowed)
        XCTAssertTrue(allowed.contains(.withSecurityScope))
        XCTAssertTrue(allowed.contains(.withoutUI))
        XCTAssertFalse(allowed.contains(.withoutMounting))
    }

    // CF-38: Under App Sandbox, FileManager.default.homeDirectoryForCurrentUser points
    // inside the app container, whereas realHomeDirectoryURL() returns the user's real home.
    // initialPanelDirectoryURL and protected media library checks must use realHomeDirectoryURL().
    @MainActor
    func testInitialPanelDirectoryAndProtectedMediaCheckUseRealHomeNotContainerHome() throws {
        let realHome = FolderAccessService.realHomeDirectoryURL().standardizedFileURL
        XCTAssertEqual(
            FolderAccessService.initialPanelDirectoryURL(startingAt: nil).standardizedFileURL.path,
            realHome.path,
            "Fallback panel directory must be the user's real home, not the sandbox container"
        )

        let syntheticRealHome = URL(fileURLWithPath: "/Users/realuser", isDirectory: true)
        XCTAssertEqual(
            FolderAccessService.initialPanelDirectoryURL(
                startingAt: nil,
                homeDirectory: syntheticRealHome
            ).path,
            "/Users/realuser"
        )
        XCTAssertTrue(
            FolderAccessService.isProtectedMediaLibraryPath(
                URL(fileURLWithPath: "/Users/realuser/Music/Library", isDirectory: true),
                homeDirectory: syntheticRealHome
            )
        )
        XCTAssertTrue(
            FolderAccessService.isProtectedMediaLibraryPath(
                URL(fileURLWithPath: "/Users/realuser/Movies/Archive", isDirectory: true),
                homeDirectory: syntheticRealHome
            )
        )
        XCTAssertFalse(
            FolderAccessService.isProtectedMediaLibraryPath(
                URL(fileURLWithPath: "/Users/realuser/Library/Containers/app.chronoframe/Data/Music", isDirectory: true),
                homeDirectory: syntheticRealHome
            )
        )
        XCTAssertEqual(
            FolderAccessService.initialPanelDirectoryURL(
                startingAt: "/Users/realuser/Music/iTunes",
                homeDirectory: syntheticRealHome
            ).path,
            "/Users/realuser"
        )
        XCTAssertEqual(
            FolderAccessService.initialPanelDirectoryURL(
                startingAt: "/Users/realuser/Movies/Archive",
                homeDirectory: syntheticRealHome
            ).path,
            "/Users/realuser"
        )
        // Negative: ordinary folders and prefix-similar names ("MusicArchive") must not be treated as protected.
        XCTAssertFalse(
            FolderAccessService.isProtectedMediaLibraryPath(
                URL(fileURLWithPath: "/Users/realuser/Pictures/Trips", isDirectory: true),
                homeDirectory: syntheticRealHome
            )
        )
        XCTAssertFalse(
            FolderAccessService.isProtectedMediaLibraryPath(
                URL(fileURLWithPath: "/Users/realuser/MusicArchive/Album", isDirectory: true),
                homeDirectory: syntheticRealHome
            )
        )
        XCTAssertEqual(
            FolderAccessService.initialPanelDirectoryURL(
                startingAt: "/Users/realuser/MusicArchive/Album",
                homeDirectory: syntheticRealHome
            ).path,
            "/Users/realuser/MusicArchive"
        )
    }

    @MainActor
    func testFolderAccessServiceValidatesDirectoryCapabilities() throws {
        let service = FolderAccessService()
        let root = URL(fileURLWithPath: NSTemporaryDirectory()).appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }

        let fileURL = root.appendingPathComponent("item.txt")
        try Data("hello".utf8).write(to: fileURL)

        XCTAssertNoThrow(try service.validateFolder(root, role: .source))
        XCTAssertNoThrow(try service.validateFolder(root, role: .destination))

        XCTAssertThrowsError(try service.validateFolder(fileURL, role: .source)) { error in
            XCTAssertEqual(
                error as? FolderValidationError,
                .notDirectory(role: .source, path: fileURL.path)
            )
        }

        let missingURL = root.appendingPathComponent("missing", isDirectory: true)
        XCTAssertThrowsError(try service.validateFolder(missingURL, role: .destination)) { error in
            XCTAssertEqual(
                error as? FolderValidationError,
                .pathDoesNotExist(role: .destination, path: missingURL.path)
            )
        }
    }
}

/// Conforms with only the requirements a protocol-extension default cannot supply, so the
/// `chooseFolder(openingAt:prompt:)` default is the code under test.
private final class StartingAtRecordingFolderAccess: FolderAccessServicing, @unchecked Sendable {
    var chosen: URL?
    private(set) var requests: [(startingAt: String?, prompt: String)] = []

    @MainActor func chooseFolder(startingAt path: String?, prompt: String) -> URL? {
        requests.append((path, prompt))
        return chosen
    }

    @MainActor func chooseFolders(startingAt path: String?, prompt: String) -> [URL] { [] }

    func makeBookmark(for url: URL, key: String) throws -> FolderBookmark {
        FolderBookmark(key: key, path: url.path, data: Data())
    }

    @MainActor func resolveBookmark(_ bookmark: FolderBookmark) -> ResolvedFolderBookmark? { nil }
    @MainActor func scopedAccess(for bookmarks: [FolderBookmark]) -> SecurityScopedFolderAccess { SecurityScopedFolderAccess() }
    @MainActor func verifiedScopedAccess(for bookmarks: [FolderBookmark]) -> ScopedAccessOutcome {
        ScopedAccessOutcome(access: SecurityScopedFolderAccess(), startedKeys: [])
    }
    func validateFolder(_ url: URL, role: FolderRole) throws {}
}
