#if canImport(ChronoframeCore)
import ChronoframeCore
#endif
import Foundation
import XCTest
@testable import ChronoframeAppCore

/// Presence double: every path reports the same answer, except the ones listed.
private struct StubPresence: FilesystemPresenceChecking {
    var fallback: FilesystemPresence
    var overrides: [String: FilesystemPresence] = [:]

    func presence(at path: String) -> FilesystemPresence {
        overrides[path] ?? fallback
    }
}

final class DeduplicateFolderRulesStoreTests: XCTestCase {
    private nonisolated(unsafe) var base: URL!
    private nonisolated(unsafe) var root: URL!
    private nonisolated(unsafe) var storeDirectory: URL!
    private let now = Date(timeIntervalSince1970: 1_800_000_000)

    override func setUpWithError() throws {
        try super.setUpWithError()
        base = FileManager.default.temporaryDirectory
            .appendingPathComponent("DeduplicateFolderRulesStoreTests-\(UUID().uuidString)", isDirectory: true)
        root = base.appendingPathComponent("Library", isDirectory: true)
        storeDirectory = base.appendingPathComponent("rules", isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws {
        if let base {
            try? FileManager.default.removeItem(at: base)
        }
        base = nil
        root = nil
        storeDirectory = nil
        try super.tearDownWithError()
    }

    // MARK: Helpers

    private func makeStore() -> DeduplicateFolderRulesFileStore {
        DeduplicateFolderRulesFileStore(directory: storeDirectory)
    }

    private func makeRules(
        protected: [String] = [],
        preferred: [String] = []
    ) -> DeduplicateFolderRules {
        DeduplicateFolderRules(
            folderPath: root.path,
            protectedRelativePaths: protected,
            preferredRelativePaths: preferred,
            savedAt: now
        )
    }

    private func ruleFileURL(for folderPath: String) -> URL {
        storeDirectory
            .appendingPathComponent(DeduplicateReviewKeys.folderKey(for: folderPath))
            .appendingPathExtension("json")
    }

    /// The file a root with a readable identity is saved under.
    private func identityFileURL(for folderPath: String) throws -> URL {
        let key = try XCTUnwrap(DeduplicateFolderRulesFileStore.folderIdentityKey(for: folderPath))
        return storeDirectory
            .appendingPathComponent("id-\(key)")
            .appendingPathExtension("json")
    }

    /// A file as an earlier build wrote it: keyed by the path alone.
    private func writeLegacy(_ rules: DeduplicateFolderRules) throws {
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        try writeRaw(String(decoding: try encoder.encode(rules), as: UTF8.self), for: root.path)
    }

    private func writeRaw(_ text: String, for folderPath: String) throws {
        try FileManager.default.createDirectory(at: storeDirectory, withIntermediateDirectories: true)
        try Data(text.utf8).write(to: ruleFileURL(for: folderPath))
    }

    @discardableResult
    private func makeFolder(_ relativePath: String) throws -> URL {
        let url = root.appendingPathComponent(relativePath, isDirectory: true)
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        return url
    }

    // MARK: Store

    // AGENTS-INVARIANT: 35
    func testCorruptFileLoadsAsUnreadableNotNone() throws {
        let store = makeStore()
        try writeRaw("{ this is not json", for: root.path)
        XCTAssertEqual(store.load(folderPath: root.path), .unreadable)

        try writeRaw("", for: root.path)
        XCTAssertEqual(store.load(folderPath: root.path), .unreadable)
    }

    // AGENTS-INVARIANT: 35
    func testNewerVersionLoadsAsUnreadable() throws {
        let store = makeStore()
        let json = """
        {"version":2,"folderPath":"\(root.path)","protectedRelativePaths":["A"],\
        "preferredRelativePaths":[],"savedAt":"2027-01-15T08:00:00Z"}
        """
        try writeRaw(json, for: root.path)
        XCTAssertEqual(store.load(folderPath: root.path), .unreadable)
    }

    // AGENTS-INVARIANT: 35
    func testUnreadableResolvesToAProblemAndNoFolders() {
        let resolved = DeduplicateFolderRulesResolver.resolve(
            .unreadable,
            root: root.path,
            presence: StubPresence(fallback: .exists)
        )
        XCTAssertEqual(resolved.protectedFolders, [])
        XCTAssertEqual(resolved.preferredFolders, [])
        XCTAssertEqual(resolved.problems, [.unreadable])
    }

    func testMissingFileLoadsAsNone() {
        XCTAssertEqual(makeStore().load(folderPath: root.path), .none)
        let resolved = DeduplicateFolderRulesResolver.resolve(.none, root: root.path)
        XCTAssertEqual(resolved, ResolvedDeduplicateFolderRules(protectedFolders: [], preferredFolders: [], problems: []))
    }

    func testSaveAndLoadRoundTrip() throws {
        let store = makeStore()
        let rules = makeRules(protected: ["Albums/Best Of", "Family"], preferred: ["Originals"])
        try store.save(rules)
        XCTAssertEqual(store.load(folderPath: root.path), .loaded(rules))
    }

    func testEmptyRulesRemoveTheFile() throws {
        let store = makeStore()
        try store.save(makeRules(protected: ["Family"]))
        XCTAssertTrue(FileManager.default.fileExists(atPath: try identityFileURL(for: root.path).path))

        try store.save(makeRules())
        XCTAssertFalse(FileManager.default.fileExists(atPath: try identityFileURL(for: root.path).path))
        XCTAssertEqual(store.load(folderPath: root.path), .none)

        try store.save(makeRules(protected: ["Family"]))
        store.remove(folderPath: root.path)
        XCTAssertEqual(store.load(folderPath: root.path), .none)
    }

    func testFileLivesUnderTheDirectoryNeverInsideTheDedupeRoot() throws {
        try makeFolder("Family")
        try makeStore().save(makeRules(protected: ["Family"]))

        XCTAssertTrue(FileManager.default.fileExists(atPath: try identityFileURL(for: root.path).path))
        let rootContents = try FileManager.default.contentsOfDirectory(atPath: root.path)
        XCTAssertEqual(rootContents, ["Family"])
    }

    func testFileNameUsesTheFolderIdentityKey() throws {
        try makeStore().save(makeRules(protected: ["Family"]))
        let names = try FileManager.default.contentsOfDirectory(atPath: storeDirectory.path)
        XCTAssertEqual(names, [try identityFileURL(for: root.path).lastPathComponent])
    }

    // AGENTS-INVARIANT: 35
    func testRenamedRootKeepsItsRules() throws {
        let store = makeStore()
        try store.save(makeRules(protected: ["Family"]))
        let renamed = base.appendingPathComponent("Library 1", isDirectory: true)
        try FileManager.default.moveItem(at: root, to: renamed)

        guard case .loaded(let loaded) = store.load(folderPath: renamed.path) else {
            return XCTFail("A renamed root must keep its protected folders, not load as no rules")
        }
        XCTAssertEqual(loaded.protectedRelativePaths, ["Family"])
        XCTAssertEqual(loaded.folderPath, renamed.path, "Saved rules follow the root's current path")

        // Editing after the rename updates the same list, not a second one under the new name.
        var edited = loaded
        edited.protectedRelativePaths.append("Albums")
        try store.save(edited)
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: storeDirectory.path).count, 1)
        guard case .loaded(let reloaded) = store.load(folderPath: renamed.path) else { return XCTFail() }
        XCTAssertEqual(reloaded.protectedRelativePaths, ["Family", "Albums"])
    }

    // AGENTS-INVARIANT: 35
    func testLegacyPathKeyedFileLoadsAndMigratesSoALaterRenameKeepsIt() throws {
        let store = makeStore()
        let rules = makeRules(protected: ["Family"])
        try writeLegacy(rules)

        XCTAssertEqual(store.load(folderPath: root.path), .loaded(rules))
        XCTAssertTrue(FileManager.default.fileExists(atPath: try identityFileURL(for: root.path).path))
        XCTAssertFalse(
            FileManager.default.fileExists(atPath: ruleFileURL(for: root.path).path),
            "The old path-keyed file is retired once the identity-keyed copy exists"
        )

        let renamed = base.appendingPathComponent("Library 1", isDirectory: true)
        try FileManager.default.moveItem(at: root, to: renamed)
        guard case .loaded(let loaded) = store.load(folderPath: renamed.path) else {
            return XCTFail("A migrated list must survive a rename")
        }
        XCTAssertEqual(loaded.protectedRelativePaths, ["Family"])
    }

    // AGENTS-INVARIANT: 35
    func testRootWithoutReadableIdentityFallsBackToThePathKey() throws {
        let missingRoot = base.appendingPathComponent("NotMounted", isDirectory: true)
        XCTAssertNil(DeduplicateFolderRulesFileStore.folderIdentityKey(for: missingRoot.path))
        let store = makeStore()
        let rules = DeduplicateFolderRules(
            folderPath: missingRoot.path, protectedRelativePaths: ["Family"], savedAt: now
        )
        try store.save(rules)
        XCTAssertTrue(FileManager.default.fileExists(atPath: ruleFileURL(for: missingRoot.path).path))
        XCTAssertEqual(store.load(folderPath: missingRoot.path), .loaded(rules))
    }

    // AGENTS-INVARIANT: 35
    func testCorruptIdentityKeyedFileIsUnreadableEvenWhenALegacyFileLoads() throws {
        let store = makeStore()
        try store.save(makeRules(protected: ["Family"]))
        try Data("{ not json".utf8).write(to: try identityFileURL(for: root.path))
        try writeLegacy(makeRules(protected: ["Old"]))
        XCTAssertEqual(store.load(folderPath: root.path), .unreadable)
    }

    // AGENTS-INVARIANT: 35
    func testUnavailableRootWithIdentityKeyedRulesLoadsAsRootUnreachableNotNone() throws {
        let store = makeStore()
        // Saving on a real root writes `id-<sha256>.json` and removes any legacy path-keyed file.
        try store.save(makeRules(protected: ["Family"]))
        XCTAssertFalse(FileManager.default.fileExists(atPath: ruleFileURL(for: root.path).path))

        // Simulate the volume disconnecting or the root becoming unavailable so
        // `folderIdentityKey(for:)` returns nil (CF-21). Fail closed as `.rootUnreachable`:
        // still a block, but not a claim that the list is broken.
        try FileManager.default.removeItem(at: root)
        XCTAssertNil(DeduplicateFolderRulesFileStore.folderIdentityKey(for: root.path))
        XCTAssertEqual(store.load(folderPath: root.path), .rootUnreachable)
    }

    // AGENTS-INVARIANT: 35
    func testUnreachableRootIsRootUnreachableWhenOnlyAnotherLibrarysRulesExist() throws {
        let store = makeStore()
        // Library A has protected folders on disk.
        try store.save(makeRules(protected: ["Family"]))
        // Library B is on a drive that is not plugged in: it never had a list of its own.
        let unpluggedRoot = base.appendingPathComponent("UnpluggedDrive/Photos", isDirectory: true)
        XCTAssertNil(DeduplicateFolderRulesFileStore.folderIdentityKey(for: unpluggedRoot.path))

        let load = store.load(folderPath: unpluggedRoot.path)

        XCTAssertEqual(load, .rootUnreachable, "Another library's list must not read as a broken list for this one")
        // It still blocks every removal: the resolver reports a problem, and no folders are protected.
        let resolved = DeduplicateFolderRulesResolver.resolve(load, root: unpluggedRoot.path)
        XCTAssertEqual(resolved.problems, [.rootUnreachable])
        XCTAssertTrue(resolved.protectedFolders.isEmpty)
        // And the other library's list is untouched.
        XCTAssertEqual(store.load(folderPath: root.path), .loaded(makeRules(protected: ["Family"])))
    }

    // AGENTS-INVARIANT: 35
    func testUnavailableRootWithoutAnyIdentityKeyedRulesLoadsAsNoneAndUnreadableStoreDirFailsClosed() throws {
        let store = makeStore()
        let missingRoot = base.appendingPathComponent("NeverHadRules", isDirectory: true)
        // Positive: when no identity-keyed rules exist anywhere in the store, an unavailable root
        // does not spuriously fail with `.unreadable`.
        XCTAssertEqual(store.load(folderPath: missingRoot.path), .none)

        // Negative: when the rules directory exists but cannot be listed (EACCES), fail closed as `.unreadable`.
        try FileManager.default.createDirectory(at: storeDirectory, withIntermediateDirectories: true)
        try FileManager.default.setAttributes([.posixPermissions: 0o000], ofItemAtPath: storeDirectory.path)
        defer { try? FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: storeDirectory.path) }
        XCTAssertEqual(store.load(folderPath: missingRoot.path), .unreadable)
    }

    func testRemoveDeletesBothTheIdentityAndLegacyFiles() throws {
        let store = makeStore()
        try store.save(makeRules(protected: ["Family"]))
        try writeLegacy(makeRules(protected: ["Family"]))
        store.remove(folderPath: root.path)
        XCTAssertEqual(store.load(folderPath: root.path), .none)
        XCTAssertTrue(try FileManager.default.contentsOfDirectory(atPath: storeDirectory.path).isEmpty)
    }

    func testDefaultDirectoryIsTemporaryUnderXCTest() {
        let first = DeduplicateFolderRulesFileStore.defaultDirectory()
        let second = DeduplicateFolderRulesFileStore.defaultDirectory()
        XCTAssertTrue(first.path.hasPrefix(FileManager.default.temporaryDirectory.path))
        XCTAssertNotEqual(first, second)
    }

    // MARK: Resolver

    func testRelativePathsResolveAgainstTheRoot() throws {
        try makeFolder("Albums/Best Of")
        try makeFolder("Family")
        let rules = makeRules(protected: ["Albums/Best Of", "Family"], preferred: ["Albums"])
        let resolved = DeduplicateFolderRulesResolver.resolve(.loaded(rules), root: root.path)

        let standardizedRoot = root.standardizedFileURL.path
        XCTAssertEqual(
            resolved.protectedFolders,
            ["\(standardizedRoot)/Albums/Best Of", "\(standardizedRoot)/Family"]
        )
        XCTAssertEqual(resolved.preferredFolders, ["\(standardizedRoot)/Albums"])
        XCTAssertEqual(resolved.problems, [])
    }

    func testRenamedRootStillResolvesTheSameRelativePaths() throws {
        try makeFolder("Family")
        let rules = makeRules(protected: ["Family"])
        let renamed = base.appendingPathComponent("Library Renamed", isDirectory: true)
        try FileManager.default.moveItem(at: root, to: renamed)

        let resolved = DeduplicateFolderRulesResolver.resolve(.loaded(rules), root: renamed.path)
        XCTAssertEqual(resolved.protectedFolders, ["\(renamed.standardizedFileURL.path)/Family"])
        XCTAssertEqual(resolved.problems, [])
    }

    // AGENTS-INVARIANT: 35
    func testMissingProtectedFolderIsStillListedAndReportedMissing() throws {
        try makeFolder("Family")
        let rules = makeRules(protected: ["Family", "Gone"])
        let resolved = DeduplicateFolderRulesResolver.resolve(.loaded(rules), root: root.path)

        let standardizedRoot = root.standardizedFileURL.path
        XCTAssertEqual(resolved.protectedFolders, ["\(standardizedRoot)/Family", "\(standardizedRoot)/Gone"])
        XCTAssertEqual(resolved.problems, [.protectedFolderMissing(relativePath: "Gone")])
    }

    /// The scan does not follow links (INV-15), so a link where a protected folder was, or anywhere
    /// on the way to it, leads to photos the scan lists under another path. The protected folder
    /// is not there, whatever the link points at (chronoframe-planning#166).
    // AGENTS-INVARIANT: 35
    func testAProtectedFolderReplacedByALinkIsReportedMissing() throws {
        let files = FileManager.default
        try makeFolder("Family moved")
        try files.createSymbolicLink(at: root.appendingPathComponent("Family"), withDestinationURL: root.appendingPathComponent("Family moved"))
        try makeFolder("Albums moved/Best Of")
        try files.createSymbolicLink(at: root.appendingPathComponent("Albums"), withDestinationURL: root.appendingPathComponent("Albums moved"))

        let resolved = DeduplicateFolderRulesResolver.resolve(
            .loaded(makeRules(protected: ["Family", "Albums/Best Of"])), root: root.path
        )

        XCTAssertEqual(resolved.problems, [
            .protectedFolderMissing(relativePath: "Family"),
            .protectedFolderMissing(relativePath: "Albums/Best Of"),
        ])
    }

    // AGENTS-INVARIANT: 35
    func testAFileWhereAProtectedFolderWasIsReportedMissing() throws {
        try Data("not a folder".utf8).write(to: root.appendingPathComponent("Family"))
        let resolved = DeduplicateFolderRulesResolver.resolve(.loaded(makeRules(protected: ["Family"])), root: root.path)
        XCTAssertEqual(resolved.problems, [.protectedFolderMissing(relativePath: "Family")])
    }

    /// The chosen folder itself may be reached through a link: only the way down from it counts.
    func testAProtectedFolderUnderALinkedRootIsFound() throws {
        try makeFolder("Family")
        let link = base.appendingPathComponent("Library link")
        try FileManager.default.createSymbolicLink(at: link, withDestinationURL: root)
        let resolved = DeduplicateFolderRulesResolver.resolve(.loaded(makeRules(protected: ["Family"])), root: link.path)
        XCTAssertEqual(resolved.problems, [])
    }

    // AGENTS-INVARIANT: 35
    func testInaccessibleProtectedFolderReportsUnavailableNotMissing() {
        let rules = makeRules(protected: ["Family"], preferred: ["Originals"])
        let resolved = DeduplicateFolderRulesResolver.resolve(
            .loaded(rules),
            root: root.path,
            presence: StubPresence(fallback: .inaccessible)
        )

        let standardizedRoot = root.standardizedFileURL.path
        XCTAssertEqual(resolved.protectedFolders, ["\(standardizedRoot)/Family"])
        XCTAssertEqual(resolved.problems, [.protectedFolderUnavailable(relativePath: "Family")])
        XCTAssertFalse(resolved.problems.contains(.protectedFolderMissing(relativePath: "Family")))
        // A preferred folder that cannot be checked is skipped and never blocks.
        XCTAssertEqual(resolved.preferredFolders, [])
    }

    func testMissingPreferredFolderIsSkippedWithoutAProblem() {
        let rules = makeRules(preferred: ["Originals"])
        let resolved = DeduplicateFolderRulesResolver.resolve(
            .loaded(rules),
            root: root.path,
            presence: StubPresence(fallback: .missing)
        )
        XCTAssertEqual(resolved.preferredFolders, [])
        XCTAssertEqual(resolved.problems, [])
    }

    func testPreferredRelativePathsDefaultToEmptyAndDecodeWhenAbsent() throws {
        XCTAssertEqual(makeRules().preferredRelativePaths, [])

        let json = """
        {"version":1,"folderPath":"\(root.path)","protectedRelativePaths":["Family"],\
        "savedAt":"2027-01-15T08:00:00Z"}
        """
        try writeRaw(json, for: root.path)
        guard case .loaded(let rules) = makeStore().load(folderPath: root.path) else {
            return XCTFail("A file without preferredRelativePaths must still load")
        }
        XCTAssertEqual(rules.preferredRelativePaths, [])
        XCTAssertEqual(rules.protectedRelativePaths, ["Family"])
    }

    // MARK: Editing

    func testAddRefusesTheRoot() {
        var rules = makeRules()
        XCTAssertThrowsError(try rules.addProtectedFolder(root, root: root.path, now: now)) {
            XCTAssertEqual($0 as? DeduplicateFolderRulesError, .isTheRoot)
        }
        XCTAssertEqual(rules.protectedRelativePaths, [])
    }

    func testAddRefusesAFolderOutsideTheRoot() throws {
        let outside = base.appendingPathComponent("Elsewhere", isDirectory: true)
        try FileManager.default.createDirectory(at: outside, withIntermediateDirectories: true)
        // A sibling whose name starts with the root's name is not inside it.
        let lookalike = base.appendingPathComponent("Library2", isDirectory: true)
        try FileManager.default.createDirectory(at: lookalike, withIntermediateDirectories: true)

        var rules = makeRules()
        let parent: URL = base
        for candidate in [outside, lookalike, parent] {
            XCTAssertThrowsError(try rules.addProtectedFolder(candidate, root: root.path, now: now)) {
                XCTAssertEqual($0 as? DeduplicateFolderRulesError, .outsideRoot)
            }
        }
        XCTAssertEqual(rules.protectedRelativePaths, [])
    }

    func testAddRefusesAFile() throws {
        let file = root.appendingPathComponent("photo.jpg")
        try Data("x".utf8).write(to: file)

        var rules = makeRules()
        XCTAssertThrowsError(try rules.addProtectedFolder(file, root: root.path, now: now)) {
            XCTAssertEqual($0 as? DeduplicateFolderRulesError, .notAFolder)
        }
        let missing = root.appendingPathComponent("Nothing Here", isDirectory: true)
        XCTAssertThrowsError(try rules.addProtectedFolder(missing, root: root.path, now: now)) {
            XCTAssertEqual($0 as? DeduplicateFolderRulesError, .notAFolder)
        }
        XCTAssertEqual(rules.protectedRelativePaths, [])
    }

    func testAddRefusesASymbolicLink() throws {
        let real = try makeFolder("Real")
        let link = root.appendingPathComponent("Link", isDirectory: true)
        try FileManager.default.createSymbolicLink(at: link, withDestinationURL: real)

        var rules = makeRules()
        XCTAssertThrowsError(try rules.addProtectedFolder(link, root: root.path, now: now)) {
            XCTAssertEqual($0 as? DeduplicateFolderRulesError, .isALink)
        }
        XCTAssertEqual(rules.protectedRelativePaths, [])
    }

    func testAddRefusesAFolderAlreadyCovered() throws {
        let albums = try makeFolder("Albums")
        let nested = try makeFolder("Albums/2019")

        var rules = makeRules()
        try rules.addProtectedFolder(albums, root: root.path, now: now)
        XCTAssertThrowsError(try rules.addProtectedFolder(nested, root: root.path, now: now)) {
            XCTAssertEqual($0 as? DeduplicateFolderRulesError, .alreadyProtected)
        }
        XCTAssertThrowsError(try rules.addProtectedFolder(albums, root: root.path, now: now)) {
            XCTAssertEqual($0 as? DeduplicateFolderRulesError, .alreadyProtected)
        }
        XCTAssertEqual(rules.protectedRelativePaths, ["Albums"])
    }

    func testAddingAParentReplacesItsNestedEntries() throws {
        let albums = try makeFolder("Albums")
        let nestedA = try makeFolder("Albums/2019")
        let nestedB = try makeFolder("Albums/2020/Trip")
        let other = try makeFolder("Albums2")
        let family = try makeFolder("Family")

        var rules = makeRules()
        for url in [nestedA, nestedB, other, family] {
            try rules.addProtectedFolder(url, root: root.path, now: now)
        }
        XCTAssertEqual(rules.protectedRelativePaths, ["Albums/2019", "Albums/2020/Trip", "Albums2", "Family"])

        let later = now.addingTimeInterval(60)
        try rules.addProtectedFolder(albums, root: root.path, now: later)
        // "Albums2" is a sibling, not a child, so it stays.
        XCTAssertEqual(rules.protectedRelativePaths, ["Albums", "Albums2", "Family"])
        XCTAssertEqual(rules.savedAt, later)
    }

    func testAddKeepsTheChosenSpellingOfTheRelativePath() throws {
        let nfd = "Cafe\u{301} Photos"
        try makeFolder("Albums/Best OF")
        try makeFolder(nfd)

        var rules = makeRules()
        try rules.addProtectedFolder(
            root.appendingPathComponent("Albums/Best OF", isDirectory: true),
            root: root.path,
            now: now
        )
        try rules.addProtectedFolder(
            root.appendingPathComponent(nfd, isDirectory: true),
            root: root.path,
            now: now
        )

        XCTAssertEqual(rules.protectedRelativePaths.count, 2)
        XCTAssertTrue(rules.protectedRelativePaths.contains("Albums/Best OF"))
        let stored = try XCTUnwrap(rules.protectedRelativePaths.first { $0.hasSuffix("Photos") })
        XCTAssertEqual(Array(stored.unicodeScalars), Array(nfd.unicodeScalars), "must keep the decomposed form")
    }

    func testRelativePathsNeverContainDotComponents() throws {
        try makeFolder("Albums/Best Of")
        let spelled = URL(fileURLWithPath: root.path + "/./Albums/Other/../Best Of/")

        var rules = makeRules()
        try rules.addProtectedFolder(spelled, root: root.path + "/", now: now)
        XCTAssertEqual(rules.protectedRelativePaths, ["Albums/Best Of"])

        for path in rules.protectedRelativePaths {
            XCTAssertFalse(path.hasPrefix("/"))
            let components = path.split(separator: "/", omittingEmptySubsequences: false)
            XCTAssertFalse(components.contains("."))
            XCTAssertFalse(components.contains(".."))
            XCTAssertFalse(components.contains(""))
        }
    }

    func testRemoveProtectedFolderDropsOnlyThatEntry() {
        var rules = makeRules(protected: ["Albums", "Family"])
        let later = now.addingTimeInterval(60)
        rules.removeProtectedFolder(relativePath: "Albums", now: later)
        XCTAssertEqual(rules.protectedRelativePaths, ["Family"])
        XCTAssertEqual(rules.savedAt, later)

        rules.removeProtectedFolder(relativePath: "Nothing", now: later.addingTimeInterval(60))
        XCTAssertEqual(rules.protectedRelativePaths, ["Family"])
        XCTAssertEqual(rules.savedAt, later)
        XCTAssertFalse(rules.isEmpty)
    }
}
