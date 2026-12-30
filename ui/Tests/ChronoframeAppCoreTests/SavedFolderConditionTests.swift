import Foundation
import XCTest
@testable import ChronoframeAppCore
@testable import ChronoframeCore

/// Every case of `SavedFolderCondition`, reached with real bookmarks on temporary folders: make
/// the bookmark, do something to the folder, resolve, classify. The bookmarks carry no security
/// scope, which the sandbox adds; they follow a folder the same way.
final class SavedFolderConditionTests: XCTestCase {
    private var root: URL!

    override func setUpWithError() throws {
        try super.setUpWithError()
        root = FileManager.default.temporaryDirectory
            .appendingPathComponent("SavedFolder-\(UUID().uuidString)", isDirectory: true)
            .resolvingSymlinksInPath()
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws {
        try? FileManager.default.removeItem(at: root)
        try super.tearDownWithError()
    }

    // MARK: - What happened to the folder

    func testAFolderLeftAloneIsPresent() throws {
        let saved = try save("Pictures")
        XCTAssertEqual(saved.condition(), .present)
    }

    func testARenamedFolderHasMoved() throws {
        let saved = try save("Pictures")
        let renamed = try move(saved.url, to: "Photos")
        XCTAssertEqual(saved.condition(), .moved(to: renamed.path))
    }

    func testAFolderMovedIntoAnotherHasMoved() throws {
        let saved = try save("Pictures")
        let moved = try move(saved.url, to: "Archive/2024/Pictures")
        XCTAssertEqual(saved.condition(), .moved(to: moved.path))
    }

    func testAFolderWhoseParentWasRenamedHasMoved() throws {
        let saved = try save("Volume/Pictures")
        try move(root.appendingPathComponent("Volume"), to: "Renamed")
        XCTAssertEqual(saved.condition(), .moved(to: root.appendingPathComponent("Renamed/Pictures").path))
    }

    func testADeletedFolderIsMissing() throws {
        let saved = try save("Pictures")
        try FileManager.default.removeItem(at: saved.url)
        XCTAssertNil(saved.resolved(), "a deleted folder's bookmark does not resolve")
        XCTAssertEqual(saved.condition(), .missing)
    }

    func testAFolderReplacedByAFileIsMissing() throws {
        let saved = try save("Pictures")
        try FileManager.default.removeItem(at: saved.url)
        try Data("a file".utf8).write(to: saved.url)
        XCTAssertEqual(saved.condition(), .missing)
    }

    func testAFolderReplacedByABrokenLinkIsMissing() throws {
        let saved = try save("Pictures")
        try FileManager.default.removeItem(at: saved.url)
        let absentTarget = root.appendingPathComponent("Gone")
        try FileManager.default.createSymbolicLink(at: saved.url, withDestinationURL: absentTarget)
        XCTAssertNil(saved.resolved())
        XCTAssertEqual(saved.condition(), .missing)
    }

    func testAFolderWithDecomposedUnicodeNameIsPresentNotALink() throws {
        // NFD on disk, NFC in the saved path — must not look like a symlink.
        let nfdName = "Cafe\u{0301}"
        let nfcName = "Caf\u{00E9}"
        let onDisk = try folder(nfdName)
        try Data("x".utf8).write(to: onDisk.appendingPathComponent("a.jpg"))
        let saved = try Saved(url: root.appendingPathComponent(nfcName, isDirectory: true))
        XCTAssertEqual(saved.condition(), .present)
    }

    func testReachedThroughLinkUsesCapturedTargetWithoutHittingDisk() {
        let observation = SavedFolderCondition.Observation(
            savedPath: "/does/not/exist/link",
            resolvedPath: "/does/not/exist/link",
            savedPathHasLink: true,
            resolvedLinkTarget: "/captured/real/target"
        )
        XCTAssertEqual(SavedFolderCondition(observation), .reachedThroughLink(target: "/captured/real/target"))
    }

    /// A bookmark prefers the path: a new folder of the same name takes the old one's place.
    func testAFolderDeletedAndMadeAgainIsPresent() throws {
        let saved = try save("Pictures")
        try FileManager.default.removeItem(at: saved.url)
        try folder("Pictures")
        XCTAssertEqual(saved.condition(), .present)
    }

    func testAFolderRenamedWithANewOneInItsPlaceIsPresent() throws {
        let saved = try save("Pictures")
        try move(saved.url, to: "Pictures old")
        try folder("Pictures")
        XCTAssertEqual(saved.condition(), .present)
    }

    func testAFolderMovedIntoATrashIsInTheTrash() throws {
        for trash in [".Trash", ".Trashes/501"] {
            let saved = try save("Pictures")
            let thrown = try move(saved.url, to: "\(trash)/Pictures")
            XCTAssertEqual(saved.condition(), .inTrash(path: thrown.path), trash)
            try FileManager.default.removeItem(at: thrown)
        }
    }

    func testAFolderChosenFromATrashIsNotReportedAsThrownAway() throws {
        let saved = try save(".Trash/Keep")
        XCTAssertEqual(saved.condition(), .present)
    }

    func testAFolderNamedLikeATrashIsNotOne() throws {
        let saved = try save("Trash/.Trash bin/Pictures")
        XCTAssertEqual(saved.condition(), .present)
    }

    func testAFolderOverlappingTheDestinationSaysSo() throws {
        let destination = try folder("Library")
        let saved = try save("Pictures")
        XCTAssertEqual(saved.condition(destination: destination.path), .present)
        try move(saved.url, to: "Library/Pictures")
        XCTAssertEqual(saved.condition(destination: destination.path), .overlapsDestination, "inside the destination")
        let around = try save("Outer")
        try folder("Outer/Library")
        XCTAssertEqual(
            around.condition(destination: around.url.appendingPathComponent("Library").path),
            .overlapsDestination, "the destination inside it"
        )
    }

    func testAFolderReachedThroughALinkSaysSo() throws {
        let saved = try save("Pictures")
        let real = try move(saved.url, to: "Real Pictures")
        try FileManager.default.createSymbolicLink(at: saved.url, withDestinationURL: real)
        XCTAssertEqual(saved.condition(), .reachedThroughLink(target: real.path))
    }

    func testALinkSavedAsItselfSaysSo() throws {
        let real = try folder("Real")
        let link = root.appendingPathComponent("Link")
        try FileManager.default.createSymbolicLink(at: link, withDestinationURL: real)
        let saved = try Saved(url: link)
        XCTAssertEqual(saved.condition(), .reachedThroughLink(target: real.path))
    }

    func testAFolderOnAVolumeThatIsNotConnectedSaysSo() throws {
        let absent = "/Volumes/Chronoframe-absent-\(UUID().uuidString)/Pictures"
        let observation = SavedFolderCondition.Observation.looking(savedPath: absent, resolvedPath: nil)
        XCTAssertFalse(observation.volumeIsMounted)
        XCTAssertEqual(SavedFolderCondition(observation), .volumeGone)
    }

    func testAScopeThatDoesNotStartSaysSo() throws {
        let saved = try save("Pictures")
        XCTAssertEqual(saved.condition(scopeStarted: false), .noSecurityScope)
        XCTAssertEqual(saved.condition(scopeStarted: true), .present)
    }

    /// INV-30: a folder that can't be looked at is never called missing.
    func testAFolderThatCannotBeLookedAtIsNotMissing() throws {
        let saved = try save("Locked/Pictures")
        let parent = root.appendingPathComponent("Locked")
        try FileManager.default.setAttributes([.posixPermissions: 0o000], ofItemAtPath: parent.path)
        defer { try? FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: parent.path) }
        let observation = SavedFolderCondition.Observation.looking(savedPath: saved.url.path, resolvedPath: nil)
        XCTAssertEqual(observation.presence, .inaccessible)
        XCTAssertEqual(SavedFolderCondition(observation), .noSecurityScope)
    }

    // MARK: - Which wins

    /// Every combination of what can be seen, so no new case can quietly reorder the others.
    func testTheMostSeriousCaseWins() {
        var seen = Set<String>()
        for resolved in [nil, "/a/b", "/a/.Trash/b"] as [String?] {
            for presence in [FilesystemPresence.exists, .missing, .inaccessible] {
                for flags in 0..<128 {
                    let observation = SavedFolderCondition.Observation(
                        savedPath: "/a/b",
                        resolvedPath: resolved,
                        presence: presence,
                        isFolder: flags & 64 == 0,
                        volumeIsMounted: flags & 1 == 0,
                        savedPathHasLink: flags & 2 != 0,
                        isSamePlace: flags & 4 == 0,
                        overlapsDestination: flags & 8 != 0,
                        scopeStarted: flags & 16 != 0 ? false : (flags & 32 != 0 ? true : nil)
                    )
                    let condition = SavedFolderCondition(observation)
                    seen.insert(String(describing: condition).prefix { $0 != "(" }.description)
                    let reachable = resolved != nil && presence == .exists && flags & 64 == 0
                    switch condition {
                    case .present:
                        XCTAssertTrue(
                            reachable && resolved == "/a/b" && flags & (2 | 4 | 8 | 16) == 0,
                            "\(observation)"
                        )
                    case .missing:
                        XCTAssertTrue(
                            !reachable && (presence == .missing || flags & 64 != 0) && flags & 1 == 0, "\(observation)"
                        )
                    case .volumeGone:
                        XCTAssertTrue(!reachable && flags & 1 != 0, "\(observation)")
                    case .inTrash:
                        XCTAssertTrue(reachable && resolved == "/a/.Trash/b", "\(observation)")
                    case .overlapsDestination:
                        XCTAssertTrue(reachable && resolved != "/a/.Trash/b" && flags & 8 != 0, "\(observation)")
                    case .moved:
                        XCTAssertTrue(reachable && resolved != "/a/.Trash/b" && flags & 4 != 0 && flags & 8 == 0, "\(observation)")
                    case .reachedThroughLink:
                        XCTAssertTrue(reachable && resolved != "/a/.Trash/b" && flags & 2 != 0 && flags & 12 == 0, "\(observation)")
                    case .noSecurityScope:
                        if reachable {
                            XCTAssertTrue(
                                resolved != "/a/.Trash/b" && flags & (2 | 4 | 8) == 0 && flags & 16 != 0,
                                "\(observation)"
                            )
                        } else {
                            XCTAssertTrue(
                                flags & 1 == 0 && presence != .missing && flags & 64 == 0,
                                "\(observation)"
                            )
                        }
                    }
                }
            }
        }
        XCTAssertEqual(seen.count, 8, "\(seen)")
    }

    // MARK: - Folders and bookmarks

    private struct Saved {
        let url: URL
        private let data: Data

        init(url: URL) throws {
            self.url = url
            data = try url.bookmarkData(options: [], includingResourceValuesForKeys: nil, relativeTo: nil)
        }

        func resolved() -> String? {
            var isStale = false
            return try? URL(
                resolvingBookmarkData: data, options: [.withoutUI, .withoutMounting],
                relativeTo: nil, bookmarkDataIsStale: &isStale
            ).path
        }

        func condition(destination: String? = nil, scopeStarted: Bool? = nil) -> SavedFolderCondition {
            SavedFolderCondition(.looking(
                savedPath: url.path,
                // The temporary directory is itself reached through /var; compare like with like.
                resolvedPath: resolved().map { URL(fileURLWithPath: $0).standardizedFileURL.path },
                destinationPath: destination,
                scopeStarted: scopeStarted
            ))
        }
    }

    @discardableResult
    private func folder(_ path: String) throws -> URL {
        let url = root.appendingPathComponent(path, isDirectory: true)
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        return url
    }

    private func save(_ path: String) throws -> Saved {
        let url = try folder(path)
        try Data("x".utf8).write(to: url.appendingPathComponent("a.jpg"))
        return try Saved(url: URL(fileURLWithPath: url.path))
    }

    @discardableResult
    private func move(_ source: URL, to path: String) throws -> URL {
        let target = root.appendingPathComponent(path)
        try FileManager.default.createDirectory(at: target.deletingLastPathComponent(), withIntermediateDirectories: true)
        try FileManager.default.moveItem(at: source, to: target)
        return URL(fileURLWithPath: target.path)
    }
}
