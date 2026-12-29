import Darwin
import Foundation
import XCTest
@testable import ChronoframeCore

final class ChronoframeCoreMediaDiscoveryTests: XCTestCase {
    private var temporaryDirectoryURL: URL!

    override func setUpWithError() throws {
        try super.setUpWithError()
        temporaryDirectoryURL = FileManager.default.temporaryDirectory
            .appendingPathComponent("ChronoframeCoreMediaDiscoveryTests-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: temporaryDirectoryURL, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws {
        if let temporaryDirectoryURL {
            try? FileManager.default.removeItem(at: temporaryDirectoryURL)
        }
        temporaryDirectoryURL = nil
        try super.tearDownWithError()
    }

    func testDiscoverMediaFilesUsesSortedTraversalAndSupportedExtensionsOnly() throws {
        try writeFile("zeta/IMG_20240102_111111.jpg")
        try writeFile("alpha/VID_20240101_010101.mov")
        try writeFile("alpha/notes.txt")
        try writeFile("alpha/beta/PANO_20231225_090000.jpg")

        let discovered = try MediaDiscovery.discoverMediaFiles(at: temporaryDirectoryURL)

        XCTAssertEqual(
            normalize(discovered),
            [
                "alpha/VID_20240101_010101.mov",
                "alpha/beta/PANO_20231225_090000.jpg",
                "zeta/IMG_20240102_111111.jpg",
            ]
        )
    }

    // AGENTS-INVARIANT: 15
    func testDiscoverySkipsNamedPipesOnDiskAndInDropManifest() throws {
        try writeFile("photo.jpg")
        let photo = temporaryDirectoryURL.appendingPathComponent("photo.jpg")
        let pipe = temporaryDirectoryURL.appendingPathComponent("pipe.jpg")
        XCTAssertEqual(mkfifo(pipe.path, 0o600), 0)

        func checkDiscovery() throws {
            var exclusions: [RunExcludedItem] = []
            let paths = try MediaDiscovery.discoverMediaFiles(
                at: temporaryDirectoryURL,
                onExcluded: { exclusions.append($0) }
            )
            XCTAssertEqual(normalize(paths), ["photo.jpg"])
            XCTAssertEqual(exclusions.first { normalize($0.path) == "pipe.jpg" }?.reason, .unsupportedType)
        }
        try checkDiscovery()
        let items = [pipe, photo].map { ["path": $0.path, "isDirectory": false] as [String: Any] }
        try JSONSerialization.data(withJSONObject: ["items": items])
            .write(to: temporaryDirectoryURL.appendingPathComponent(".chronoframe_drop_manifest.json"))
        try checkDiscovery()
    }

    // AGENTS-INVARIANT: 15
    func testDiscoveryRefusesPipeInPlaceOfDropManifestWithoutWaitingForWriter() throws {
        let manifest = temporaryDirectoryURL.appendingPathComponent(".chronoframe_drop_manifest.json")
        XCTAssertEqual(mkfifo(manifest.path, 0o600), 0)
        let watchdog = PipeWatchdog(pipe: manifest)
        let lookup = MediaDiscovery.dropManifestLookup(inSourceRoot: temporaryDirectoryURL.path)
        XCTAssertFalse(watchdog.stop(), "discovery blocked opening the drop manifest")
        XCTAssertEqual(lookup, .unreadable)
    }

    func testDiscoverMediaFilesSkipsHiddenEntriesAndSkipFiles() throws {
        try writeFile(".hidden/IMG_20240101_010101.jpg")
        try writeFile("visible/.ignored.mov")
        try writeFile("visible/profiles.yaml")
        try writeFile("visible/README.md")
        try writeFile("visible/IMG_20240101_010101.jpg")

        let discovered = try MediaDiscovery.discoverMediaFiles(at: temporaryDirectoryURL)

        XCTAssertEqual(normalize(discovered), ["visible/IMG_20240101_010101.jpg"])
    }

    func testWalkEntriesIncludesVisibleDirectoriesInDeterministicOrder() throws {
        try writeFile("b-dir/IMG_20240102_111111.jpg")
        try writeFile("a-dir/nested/VID_20240101_010101.mov")

        let entries = try MediaDiscovery.walkEntries(at: temporaryDirectoryURL)

        XCTAssertEqual(
            entries.map { "\(normalize($0.path)):\($0.isDirectory ? "dir" : "file")" },
            [
                "a-dir:dir",
                "a-dir/nested:dir",
                "a-dir/nested/VID_20240101_010101.mov:file",
                "b-dir:dir",
                "b-dir/IMG_20240102_111111.jpg:file",
            ]
        )
    }

    func testDirectoryIssueInitializerKeepsPathAndMessage() {
        let issue = MediaDiscovery.DirectoryIssue(path: "/photos/raw", message: "Skipped unreadable folder")

        XCTAssertEqual(issue.path, "/photos/raw")
        XCTAssertEqual(issue.message, "Skipped unreadable folder")
    }

    private func writeFile(_ relativePath: String) throws {
        let url = temporaryDirectoryURL.appendingPathComponent(relativePath)
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data("chronoframe".utf8).write(to: url)
    }

    private func normalize(_ paths: [String]) -> [String] {
        paths.map(normalize)
    }

    /// Phase 1 finding #9 regression: the drop-manifest path used to
    /// descend into any directory the manifest named — including
    /// symbolic links, app bundles, and `.photoslibrary` packages —
    /// because `walk()` only filtered the children, not the root it
    /// was given. The fix applies the same symlink/package screen to
    /// each manifest entry and emits a `DirectoryIssue` for skipped
    /// ones.
    func testDropManifestSkipsSymlinkDirectoriesAndEmitsDirectoryIssue() throws {
        // Build a symlinked directory containing a JPEG that would be
        // discovered if the manifest were honored blindly.
        let stagingDir = temporaryDirectoryURL.appendingPathComponent("stage", isDirectory: true)
        try FileManager.default.createDirectory(at: stagingDir, withIntermediateDirectories: true)
        let library = stagingDir.appendingPathComponent("Real Library", isDirectory: true)
        let originals = library.appendingPathComponent("originals", isDirectory: true)
        try FileManager.default.createDirectory(at: originals, withIntermediateDirectories: true)
        try Data("payload".utf8).write(
            to: originals.appendingPathComponent("IMG_20240101_010101.jpg")
        )
        let symlinkURL = stagingDir.appendingPathComponent("Linked Library", isDirectory: true)
        try FileManager.default.createSymbolicLink(
            at: symlinkURL,
            withDestinationURL: library
        )

        // Stage a manifest pointing at the symlink as a directory.
        let manifest: [String: Any] = [
            "items": [
                ["path": symlinkURL.path, "isDirectory": true]
            ]
        ]
        let data = try JSONSerialization.data(withJSONObject: manifest)
        try data.write(to: stagingDir.appendingPathComponent(".chronoframe_drop_manifest.json"))

        let discovered = try MediaDiscovery.discoverMediaFiles(
            at: stagingDir,
            onDirectoryIssue: { issue in
                Task { @MainActor in /* keep signature sendable; no-op store */ }
                _ = issue
            }
        )
        XCTAssertTrue(discovered.isEmpty,
            "Symlink entries in the drop manifest must not produce discovered files")

        // Re-run with a synchronous collector to verify the issue is emitted.
        let collected = LockedIssues()
        _ = try MediaDiscovery.discoverMediaFiles(
            at: stagingDir,
            onDirectoryIssue: { collected.append($0) }
        )
        let issuePaths = collected.values.map(\.path)
        XCTAssertTrue(
            issuePaths.contains { $0.hasSuffix("Linked Library") },
            "Expected a DirectoryIssue for the skipped symlink; got \(issuePaths)"
        )
        XCTAssertTrue(
            collected.values.allSatisfy { $0.message.contains("package") || $0.message.contains("symlink") || $0.message.contains("photo libraries") },
            "Issue message should explain why the entry was skipped"
        )
    }

    func testDropManifestRejectsEntriesOutsideSelectedRootByDefault() throws {
        let outsideDirectory = FileManager.default.temporaryDirectory
            .appendingPathComponent("ChronoframeMediaDiscoveryOutside-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: outsideDirectory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: outsideDirectory) }

        let outsideImage = outsideDirectory.appendingPathComponent("IMG_20240101_010101.jpg")
        try Data("outside".utf8).write(to: outsideImage)

        let manifest: [String: Any] = [
            "items": [
                ["path": outsideImage.path, "isDirectory": false]
            ]
        ]
        let data = try JSONSerialization.data(withJSONObject: manifest)
        try data.write(to: temporaryDirectoryURL.appendingPathComponent(".chronoframe_drop_manifest.json"))

        let collected = LockedIssues()
        let discovered = try MediaDiscovery.discoverMediaFiles(
            at: temporaryDirectoryURL,
            onDirectoryIssue: { collected.append($0) }
        )

        XCTAssertTrue(discovered.isEmpty)
        XCTAssertEqual(collected.values.map(\.path), [outsideImage.path])
        XCTAssertTrue(collected.values[0].message.contains("outside source root"))
    }

    func testDropManifestDiscoversOnlySupportedVisibleFilesOnce() throws {
        try writeFile("IMG_20240101_010101.jpg")
        try writeFile("album/VID_20240102_020202.mov")
        try writeFile("album/notes.txt")
        try writeFile(".hidden.jpg")
        try writeFile("notes.txt")

        let imageURL = temporaryDirectoryURL.appendingPathComponent("IMG_20240101_010101.jpg")
        let albumURL = temporaryDirectoryURL.appendingPathComponent("album", isDirectory: true)
        let videoURL = temporaryDirectoryURL.appendingPathComponent("album/VID_20240102_020202.mov")
        let hiddenURL = temporaryDirectoryURL.appendingPathComponent(".hidden.jpg")
        let notesURL = temporaryDirectoryURL.appendingPathComponent("notes.txt")
        let manifest: [String: Any] = [
            "items": [
                ["path": imageURL.path, "isDirectory": false],
                ["path": albumURL.path, "isDirectory": true],
                ["path": imageURL.path, "isDirectory": false],
                ["path": hiddenURL.path, "isDirectory": false],
                ["path": notesURL.path, "isDirectory": false]
            ]
        ]
        let data = try JSONSerialization.data(withJSONObject: manifest)
        try data.write(to: temporaryDirectoryURL.appendingPathComponent(".chronoframe_drop_manifest.json"))

        let discovered = try MediaDiscovery.discoverMediaFiles(at: temporaryDirectoryURL)

        XCTAssertEqual(normalize(discovered), [
            normalize(imageURL.path),
            normalize(videoURL.path)
        ])
    }

    func testDropManifestReportsCorruptJSONInsteadOfSilentlyReturningEmptyWalk() throws {
        let manifestURL = temporaryDirectoryURL.appendingPathComponent(".chronoframe_drop_manifest.json")
        try Data("{ nope".utf8).write(to: manifestURL)

        let collected = LockedIssues()
        let discovered = try MediaDiscovery.discoverMediaFiles(
            at: temporaryDirectoryURL,
            onDirectoryIssue: { collected.append($0) }
        )

        XCTAssertTrue(discovered.isEmpty)
        XCTAssertEqual(collected.values.count, 1)
        XCTAssertEqual(collected.values[0].path, manifestURL.path)
        XCTAssertTrue(collected.values[0].message.contains("Drop manifest could not be read"))
    }

    func testWalkEntriesThrowsCancellationErrorWhenCancelled() throws {
        try writeFile("file.jpg")
        XCTAssertThrowsError(
            try MediaDiscovery.walkEntries(at: temporaryDirectoryURL, isCancelled: { true })
        ) { error in
            XCTAssertTrue(error is CancellationError)
        }
    }

    func testWalkEntriesSkipsSymbolicLinksAndPackages() throws {
        try writeFile("visible.jpg")

        let packageURL = temporaryDirectoryURL.appendingPathComponent("MyPackage.photoslibrary", isDirectory: true)
        try FileManager.default.createDirectory(at: packageURL, withIntermediateDirectories: true)
        try Data("package-file".utf8).write(to: packageURL.appendingPathComponent("file.jpg"))

        let symlinkURL = temporaryDirectoryURL.appendingPathComponent("MySymlink.jpg")
        try FileManager.default.createSymbolicLink(at: symlinkURL, withDestinationURL: temporaryDirectoryURL.appendingPathComponent("visible.jpg"))

        let entries = try MediaDiscovery.walkEntries(at: temporaryDirectoryURL)

        XCTAssertEqual(
            entries.map { "\(normalize($0.path)):\($0.isDirectory ? "dir" : "file")" },
            ["visible.jpg:file"]
        )
    }

    // MARK: - Exclusion reporting (FAA C-02)

    func testDiscoveryReportsEachExclusionReason() throws {
        try writeFile("good.jpg")
        try writeFile(".hidden.jpg")
        try writeFile(".hiddendir/IMG_20240101_010101.jpg")
        try writeFile("notes.txt")
        try writeFile("README.md")
        let packageURL = temporaryDirectoryURL.appendingPathComponent("MyPackage.photoslibrary", isDirectory: true)
        try FileManager.default.createDirectory(at: packageURL, withIntermediateDirectories: true)
        try Data("package-file".utf8).write(to: packageURL.appendingPathComponent("inside.jpg"))
        let symlinkURL = temporaryDirectoryURL.appendingPathComponent("link.jpg")
        try FileManager.default.createSymbolicLink(
            at: symlinkURL,
            withDestinationURL: temporaryDirectoryURL.appendingPathComponent("good.jpg")
        )

        let excluded = LockedExclusions()
        let discovered = try MediaDiscovery.discoverMediaFiles(
            at: temporaryDirectoryURL,
            onExcluded: { excluded.append($0) }
        )

        XCTAssertEqual(normalize(discovered), ["good.jpg"])
        let byName = Dictionary(grouping: excluded.values, by: { URL(fileURLWithPath: $0.path).lastPathComponent })
        XCTAssertEqual(byName[".hidden.jpg"]?.map(\.reason), [.hidden])
        XCTAssertEqual(byName[".hiddendir"]?.map(\.reason), [.hidden])
        XCTAssertEqual(byName["notes.txt"]?.map(\.reason), [.unsupportedType])
        XCTAssertEqual(byName["README.md"]?.map(\.reason), [.skipRule])
        XCTAssertEqual(byName["MyPackage.photoslibrary"]?.map(\.reason), [.symlinkOrPackage])
        XCTAssertEqual(byName["link.jpg"]?.map(\.reason), [.symlinkOrPackage])
        XCTAssertNil(byName["good.jpg"])
        XCTAssertNil(byName["inside.jpg"], "Package contents are never entered, so they are not listed one by one")
        XCTAssertEqual(excluded.values.count, 6)

        // Without the callback nothing changes for existing callers.
        XCTAssertEqual(normalize(try MediaDiscovery.discoverMediaFiles(at: temporaryDirectoryURL)), ["good.jpg"])

        #if DEBUG
        let cloudOnly = temporaryDirectoryURL.appendingPathComponent("cloud.jpg")
        try Data("cloud".utf8).write(to: cloudOnly)
        let originalProvider = MediaDiscovery.isICloudDatalessProvider
        MediaDiscovery.isICloudDatalessProvider = { $0.lastPathComponent == "cloud.jpg" }
        defer { MediaDiscovery.isICloudDatalessProvider = originalProvider }
        let cloudExcluded = LockedExclusions()
        _ = try MediaDiscovery.discoverMediaFiles(at: temporaryDirectoryURL, onExcluded: { cloudExcluded.append($0) })
        XCTAssertEqual(
            cloudExcluded.values.filter { $0.reason == .cloudDataless }.map { URL(fileURLWithPath: $0.path).lastPathComponent },
            ["cloud.jpg"]
        )
        #endif
    }

    func testManifestDiscoveryReportsExclusions() throws {
        let outsideDirectory = FileManager.default.temporaryDirectory
            .appendingPathComponent("ChronoframeMediaDiscoveryOutside-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: outsideDirectory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: outsideDirectory) }
        let outsideImage = outsideDirectory.appendingPathComponent("IMG_20240101_010101.jpg")
        try Data("outside".utf8).write(to: outsideImage)

        try writeFile("good.jpg")
        try writeFile(".hidden.jpg")
        try writeFile("notes.txt")
        try writeFile("real/inner.jpg")
        let symlinkURL = temporaryDirectoryURL.appendingPathComponent("linked", isDirectory: true)
        try FileManager.default.createSymbolicLink(
            at: symlinkURL,
            withDestinationURL: temporaryDirectoryURL.appendingPathComponent("real", isDirectory: true)
        )
        let goodURL = temporaryDirectoryURL.appendingPathComponent("good.jpg")
        let hiddenURL = temporaryDirectoryURL.appendingPathComponent(".hidden.jpg")
        let notesURL = temporaryDirectoryURL.appendingPathComponent("notes.txt")
        let manifest: [String: Any] = [
            "items": [
                ["path": goodURL.path, "isDirectory": false],
                ["path": hiddenURL.path, "isDirectory": false],
                ["path": notesURL.path, "isDirectory": false],
                ["path": symlinkURL.path, "isDirectory": true],
                ["path": outsideImage.path, "isDirectory": false],
            ]
        ]
        try JSONSerialization.data(withJSONObject: manifest)
            .write(to: temporaryDirectoryURL.appendingPathComponent(".chronoframe_drop_manifest.json"))

        let excluded = LockedExclusions()
        let discovered = try MediaDiscovery.discoverMediaFiles(
            at: temporaryDirectoryURL,
            onExcluded: { excluded.append($0) }
        )

        XCTAssertEqual(normalize(discovered), [normalize(goodURL.path)])
        let byName = Dictionary(grouping: excluded.values, by: { URL(fileURLWithPath: $0.path).lastPathComponent })
        XCTAssertEqual(byName[".hidden.jpg"]?.map(\.reason), [.hidden])
        XCTAssertEqual(byName["notes.txt"]?.map(\.reason), [.unsupportedType])
        XCTAssertEqual(byName["linked"]?.map(\.reason), [.symlinkOrPackage])
        XCTAssertEqual(byName["IMG_20240101_010101.jpg"]?.map(\.reason), [.outsideRoot])
        XCTAssertEqual(excluded.values.count, 4)
    }

    func testCompanionIsNotReportedAsExcluded() throws {
        try writeFile("IMG_20240101_010101.jpg")
        try writeFile("IMG_20240101_010101.xmp")
        try writeFile("IMG_E0001.AAE")
        try writeFile("notes.txt")

        let withCompanions = LockedExclusions()
        let result = try MediaDiscovery.discoverMediaAndCompanions(
            at: temporaryDirectoryURL,
            onExcluded: { withCompanions.append($0) }
        )

        XCTAssertEqual(result.companions.count, 2)
        XCTAssertEqual(withCompanions.values.map { URL(fileURLWithPath: $0.path).lastPathComponent }, ["notes.txt"])

        // Without companion collection a sidecar is just an unsupported file.
        let plain = LockedExclusions()
        _ = try MediaDiscovery.discoverMediaFiles(at: temporaryDirectoryURL, onExcluded: { plain.append($0) })
        XCTAssertEqual(
            plain.values.map { URL(fileURLWithPath: $0.path).lastPathComponent }.sorted(),
            ["IMG_20240101_010101.xmp", "IMG_E0001.AAE", "notes.txt"]
        )
    }

    func testPlannerResultCarriesExclusionsAndUnreadableFolderPaths() async throws {
        let sourceRoot = temporaryDirectoryURL.appendingPathComponent("source", isDirectory: true)
        let destinationRoot = temporaryDirectoryURL.appendingPathComponent("dest", isDirectory: true)
        try FileManager.default.createDirectory(at: sourceRoot, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: destinationRoot, withIntermediateDirectories: true)
        try Data("photo".utf8).write(to: sourceRoot.appendingPathComponent("IMG_20240101_010101.jpg"))
        try Data("notes".utf8).write(to: sourceRoot.appendingPathComponent("notes.txt"))
        try Data("hidden".utf8).write(to: sourceRoot.appendingPathComponent(".hidden.jpg"))
        let locked = sourceRoot.appendingPathComponent("locked", isDirectory: true)
        try FileManager.default.createDirectory(at: locked, withIntermediateDirectories: true)
        try FileManager.default.setAttributes([.posixPermissions: 0o000], ofItemAtPath: locked.path)
        defer { try? FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: locked.path) }

        let asyncResult = try await DryRunPlanner().planAsync(sourceRoot: sourceRoot, destinationRoot: destinationRoot)
        let syncResult = try DryRunPlanner().plan(sourceRoot: sourceRoot, destinationRoot: destinationRoot)

        for result in [asyncResult, syncResult] {
            XCTAssertEqual(result.discoveredSourceCount, 1)
            XCTAssertEqual(result.exclusions.counts[RunExclusionReason.unsupportedType.rawValue], 1)
            XCTAssertEqual(result.exclusions.counts[RunExclusionReason.hidden.rawValue], 1)
            XCTAssertEqual(result.exclusions.total, 2)
            XCTAssertEqual(
                result.exclusions.listed.map { URL(fileURLWithPath: $0.path).lastPathComponent }.sorted(),
                [".hidden.jpg", "notes.txt"]
            )
        XCTAssertEqual(
            result.exclusions.unassessedDirectories.map { URL(fileURLWithPath: $0).lastPathComponent },
            ["locked"]
        )
        }
    }

    // AGENTS-INVARIANT: 30
    func testDropManifestContainingFolderAndContainedFileYieldsEachEntryOnce() throws {
        let trip = temporaryDirectoryURL.appendingPathComponent("Trip", isDirectory: true)
        let sub = trip.appendingPathComponent("Sub", isDirectory: true)
        try FileManager.default.createDirectory(at: sub, withIntermediateDirectories: true)
        let photo = sub.appendingPathComponent("IMG_20240501_120000.jpg")
        let sidecar = sub.appendingPathComponent("IMG_20240501_120000.xmp")
        let takeout = sub.appendingPathComponent("IMG_20240501_120000.jpg.json")
        try Data("img".utf8).write(to: photo)
        try Data("xmp".utf8).write(to: sidecar)
        try Data("{}".utf8).write(to: takeout)

        // Order 1: directory before contained file/subdir.
        let stage1 = temporaryDirectoryURL.appendingPathComponent("stage1", isDirectory: true)
        try FileManager.default.createDirectory(at: stage1, withIntermediateDirectories: true)
        let manifest1: [String: Any] = [
            "allowsExternalItems": true,
            "items": [
                ["path": trip.path, "isDirectory": true],
                ["path": sub.path, "isDirectory": true],
                ["path": photo.path, "isDirectory": false],
                ["path": sidecar.path, "isDirectory": false],
                ["path": takeout.path, "isDirectory": false],
            ],
        ]
        try JSONSerialization.data(withJSONObject: manifest1)
            .write(to: stage1.appendingPathComponent(".chronoframe_drop_manifest.json"))

        let result1 = try MediaDiscovery.discoverMediaCompanionsAndTakeoutCandidates(at: stage1)
        XCTAssertEqual(result1.media.count, 1)
        XCTAssertEqual(result1.companions.count, 1)
        XCTAssertEqual(result1.takeoutCandidates.count, 1)

        // Order 2: contained file before parent directory.
        let stage2 = temporaryDirectoryURL.appendingPathComponent("stage2", isDirectory: true)
        try FileManager.default.createDirectory(at: stage2, withIntermediateDirectories: true)
        let manifest2: [String: Any] = [
            "allowsExternalItems": true,
            "items": [
                ["path": photo.path, "isDirectory": false],
                ["path": sidecar.path, "isDirectory": false],
                ["path": takeout.path, "isDirectory": false],
                ["path": trip.path, "isDirectory": true],
            ],
        ]
        try JSONSerialization.data(withJSONObject: manifest2)
            .write(to: stage2.appendingPathComponent(".chronoframe_drop_manifest.json"))

        let result2 = try MediaDiscovery.discoverMediaCompanionsAndTakeoutCandidates(at: stage2)
        XCTAssertEqual(result2.media.count, 1)
        XCTAssertEqual(result2.companions.count, 1)
        XCTAssertEqual(result2.takeoutCandidates.count, 1)
    }

    private func normalize(_ path: String) -> String {
        let absolute = URL(fileURLWithPath: path).standardizedFileURL.path
        let root = temporaryDirectoryURL.standardizedFileURL.path + "/"
        return absolute.replacingOccurrences(of: root, with: "")
    }
}

/// Thread-safe issue collector for the @Sendable callback boundary.
private final class LockedIssues: @unchecked Sendable {
    private let lock = NSLock()
    private var storage: [MediaDiscovery.DirectoryIssue] = []

    var values: [MediaDiscovery.DirectoryIssue] {
        lock.lock()
        defer { lock.unlock() }
        return storage
    }

    func append(_ issue: MediaDiscovery.DirectoryIssue) {
        lock.lock()
        storage.append(issue)
        lock.unlock()
    }
}

/// Thread-safe exclusion collector for the discovery callback.
private final class LockedExclusions: @unchecked Sendable {
    private let lock = NSLock()
    private var storage: [RunExcludedItem] = []

    var values: [RunExcludedItem] {
        lock.lock()
        defer { lock.unlock() }
        return storage
    }

    func append(_ item: RunExcludedItem) {
        lock.lock()
        storage.append(item)
        lock.unlock()
    }
}
