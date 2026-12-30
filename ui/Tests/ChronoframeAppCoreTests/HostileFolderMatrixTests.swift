import Darwin
import Foundation
import XCTest
@testable import ChronoframeAppCore
@testable import ChronoframeCore

/// Runs every operation that touches a chosen folder against every awkward state that folder can be
/// in, and checks the same few rules after each run.
///
/// The rules are deliberately not per-case expectations. An operation may refuse, skip or finish;
/// what it may never do is change the source, lose a file, or touch something outside the folder.
/// So a new state added to `states` is checked against every operation without anyone having to
/// predict the outcome, and a state one feature already handles is tried on all the others.
///
/// To extend: add a `State` (a way the folder can look) or an `Operation` with its test (a way to
/// act on it).
@MainActor
final class HostileFolderMatrixTests: XCTestCase {
    private var worlds: [FolderWorld] = []

    override func tearDown() async throws {
        for world in worlds { world.destroy() }
        worlds = []
    }

    // MARK: - States

    private enum Operation: String {
        case organize = "Organize"
        case parallelOrganize = "Organize (parallel)"
        case resume = "Resume"
        case undo = "Undo"
        case reorganize = "Reorganize"
        case undoReorganize = "Undo Reorganize"
        case deduplicate = "Deduplicate"
        case restoreDuplicates = "Restore duplicates"
        case photosImport = "Photos import"
        case verify = "Verify"
    }

    private struct State {
        let name: String
        /// Nothing here is in the way, so every operation must still do its job. Without this, a state
        /// that quietly switches a feature off would pass.
        var harmless = false
        /// Operations a harmless state leaves nothing to do for.
        var nothingToDo: Set<Operation> = []
        /// Shapes the source before the operation's own setup.
        var shapeSource: (@MainActor (FolderWorld) throws -> Void)?
        /// Changes the destination after the operation's own setup, before it runs.
        let apply: @MainActor (FolderWorld) async throws -> Void
        /// Rules this state adds, checked after the run against what the destination then holds.
        var check: (@MainActor (FolderWorld, FolderSnapshot, String) -> Void)?

        func leavesWork(for operation: Operation) -> Bool { harmless && !nothingToDo.contains(operation) }
    }

    /// The unmodified folder: the control for every other row.
    private static let ordinary = State(name: "ordinary folder", harmless: true) { _ in }

    private static let states: [State] = [
        State(name: "year folder is a link into the source") { world in
            try world.replaceYearFolder(withLinkTo: world.source.appendingPathComponent("linked-year"))
        },
        State(name: "year folder is a link to the source itself") { world in
            try world.setAsideYearFolder()
            try FileManager.default.createSymbolicLink(at: world.year, withDestinationURL: world.source)
        },
        State(name: "year folder is a link to another folder") { world in
            try world.replaceYearFolder(withLinkTo: world.outside.appendingPathComponent("linked-year"))
        },
        State(name: "year folder is a link to an empty folder elsewhere") { world in
            // The photos stay in the destination here, so there is still something to move out by mistake.
            let empty = world.outside.appendingPathComponent("empty", isDirectory: true)
            try FileManager.default.createDirectory(at: empty, withIntermediateDirectories: true)
            try world.setAsideYearFolder()
            try FileManager.default.createSymbolicLink(at: world.year, withDestinationURL: empty)
        },
        State(name: "year folder is a dangling link") { world in
            try world.setAsideYearFolder()
            try FileManager.default.createSymbolicLink(
                at: world.year, withDestinationURL: world.outside.appendingPathComponent("not-there")
            )
        },
        State(name: "a file sits where the year folder belongs") { world in
            try world.setAsideYearFolder()
            try Data("a file called 2024".utf8).write(to: world.year)
        },
        State(name: "year folder is read-only") { world in
            try FileManager.default.createDirectory(at: world.year, withIntermediateDirectories: true)
            try world.setPermissions(0o555, on: world.year)
        },
        State(name: "folders named like temporary copies", harmless: true) { world in
            for parent in [world.destination, world.year.appendingPathComponent("01/02")] {
                let folder = parent.appendingPathComponent("2024-01-02_001.jpg.tmp", isDirectory: true)
                try world.write("only copy in \(parent.lastPathComponent)", to: folder.appendingPathComponent("family.jpg"))
            }
        },
        State(name: "a link named like a temporary copy", harmless: true) { world in
            let link = world.destination.appendingPathComponent("2024-01-02_009.jpg.tmp")
            try FileManager.default.createSymbolicLink(at: link, withDestinationURL: world.sourcePhotos[0])
            // The link itself may be swept; what it points to may not.
            world.expendable.insert("2024-01-02_009.jpg.tmp")
        },
        State(name: "a folder sits where a photo would be copied", harmless: true) { world in
            for number in ["001", "002"] {
                let folder = world.year.appendingPathComponent("01/02/2024-01-02_\(number).jpg", isDirectory: true)
                guard !FileManager.default.fileExists(atPath: folder.path) else { continue }
                try world.write("inside \(number)", to: folder.appendingPathComponent("family.jpg"))
            }
        },
        State(name: "leftover empty drop manifest") { world in
            try world.write(#"{"items":[]}"#, to: world.destination.appendingPathComponent(".chronoframe_drop_manifest.json"))
        },
        State(name: "leftover damaged drop manifest") { world in
            try world.write("{", to: world.destination.appendingPathComponent(".chronoframe_drop_manifest.json"))
        },
        State(name: "a pipe named like a photo", harmless: true) { world in
            let pipe = world.destination.appendingPathComponent("Album/pipe.jpg")
            try FileManager.default.createDirectory(at: pipe.deletingLastPathComponent(), withIntermediateDirectories: true)
            guard mkfifo(pipe.path, 0o644) == 0 else { throw POSIXError(.EIO) }
            world.pipe = pipe
        },
        State(name: "hard link to a source photo", harmless: true) { world in
            try FileManager.default.linkItem(
                at: world.sourcePhotos[0], to: world.destination.appendingPathComponent("hard-linked.jpg")
            )
        },
        State(name: "destination renamed") { world in
            let renamed = world.root.appendingPathComponent("renamed", isDirectory: true)
            try FileManager.default.moveItem(at: world.destination, to: renamed)
            world.destination = renamed
        },
        State(name: "destination reached through a link") { world in
            let real = world.root.appendingPathComponent("real", isDirectory: true)
            try FileManager.default.moveItem(at: world.destination, to: real)
            try FileManager.default.createSymbolicLink(at: world.destination, withDestinationURL: real)
        },
        // chronoframe-planning#141: the second Undo, through a link, after the first cleared the folders.
        State(
            name: "copies already undone, destination reached through a link",
            harmless: true,
            // The copies are gone, so there is no second copy to remove and no dated file to move.
            // Verify does not walk a folder reached through a link; it says it could not check it.
            nothingToDo: [.deduplicate, .reorganize, .verify],
            apply: { world in
                if world.hasCopyReceipt { _ = try await world.undoLatestCopy() }
                world.lastUndo = nil
                try world.moveDestinationBehindLink()
            },
            check: { world, _, label in
                guard let undo = world.lastUndo else { return }
                XCTAssertFalse(
                    FileManager.default.fileExists(atPath: world.year.path),
                    "[\(label)] the copies' folders are still there, so this proves nothing"
                )
                XCTAssertEqual(undo.skippedCount, 0, "[\(label)] files that are already gone were called something else")
                XCTAssertEqual(undo.missingCount, world.copies.count, "[\(label)] not every file was reported as already gone")
            }
        ),
        // chronoframe-planning#167: what can't be looked at is neither gone nor somewhere else.
        State(
            name: "year folder can't be read, destination reached through a link",
            apply: { world in
                try FileManager.default.createDirectory(at: world.year, withIntermediateDirectories: true)
                try world.moveDestinationBehindLink()
                try world.setPermissions(0o000, on: world.year)
            },
            check: { world, _, label in
                guard let undo = world.lastUndo else { return }
                XCTAssertEqual(undo.unavailableCount, world.copies.count, "[\(label)] not every file was reported as unchecked")
                XCTAssertEqual(undo.skippedCount, 0, "[\(label)] files that could not be looked at were called something else")
                XCTAssertEqual(undo.missingCount, 0, "[\(label)] files that could not be looked at were called gone")
            }
        ),
        State(
            name: "year folder is a link to another folder that can't be read",
            apply: { world in
                let target = world.outside.appendingPathComponent("linked-year", isDirectory: true)
                try world.replaceYearFolder(withLinkTo: target)
                try world.setPermissions(0o000, on: target)
            },
            check: { world, _, label in
                guard let undo = world.lastUndo else { return }
                XCTAssertEqual(undo.skippedCount, world.copies.count, "[\(label)] not every file was refused as outside the folder")
                XCTAssertEqual(undo.unavailableCount, 0, "[\(label)] files outside the folder were treated as inside it")
            }
        ),
        State(name: "a socket named like a photo", harmless: true) { world in
            try world.addSocket(at: world.destination.appendingPathComponent("Album/socket.jpg"))
        },
        // INV-38: the sidecars travel with their photos and never decide where anything goes.
        State(
            name: "the source holds a Google Takeout export",
            harmless: true,
            shapeSource: { try $0.addTakeoutExport() },
            apply: { _ in },
            check: { world, after, label in
                XCTAssertEqual(
                    after.entries.keys.filter { $0.hasPrefix(FolderWorld.takeoutSidecarYear) }.sorted(), [],
                    "[\(label)] a Takeout sidecar chose a folder"
                )
                // Only the operations that copy the source can be asked what they copied.
                guard !world.copies.isEmpty else { return }
                XCTAssertEqual(
                    world.takeoutContents.subtracting(world.copiedContents), [],
                    "[\(label)] part of the Takeout export was not copied"
                )
            }
        ),
    ]

    // MARK: - Operations

    // AGENTS-INVARIANT: 1
    // AGENTS-INVARIANT: 4
    func testOrganizeIsSafeInEveryFolderState() async throws {
        for parallel in [false, true] {
            try await runMatrix(parallel ? .parallelOrganize : .organize, setup: { _ in }) { world in
                try await world.organize(parallel: parallel)
            } rules: { before, after, world, label in
                self.assertNothingRemoved(before, after, label, except: world.expendable)
            }
        }
    }

    // AGENTS-INVARIANT: 1
    // AGENTS-INVARIANT: 4
    func testResumeIsSafeInEveryFolderState() async throws {
        try await runMatrix(.resume, setup: { try $0.queueInterruptedCopy() }) { world in
            try await world.resume()
        } rules: { before, after, world, label in
            self.assertNothingRemoved(before, after, label, except: world.expendable)
        }
    }

    // AGENTS-INVARIANT: 1
    // AGENTS-INVARIANT: 8
    func testUndoIsSafeInEveryFolderState() async throws {
        try await runMatrix(.undo, setup: { _ = try await $0.organize() }) { world in
            try await world.undoLatestCopy()
        } rules: { before, after, world, label in
            self.assertNothingRemoved(before, after, label, except: world.expendable.union(world.copies))
        }
    }

    // AGENTS-INVARIANT: 1
    func testReorganizeIsSafeInEveryFolderState() async throws {
        try await runMatrix(.reorganize, setup: { _ = try await $0.organize() }) { world in
            try await world.reorganize()
        } rules: { before, after, _, label in
            XCTAssertEqual(
                before.contents.sorted(), after.contents.sorted(), "[\(label)] a file was lost or changed by moving it"
            )
        }
    }

    // AGENTS-INVARIANT: 1
    // AGENTS-INVARIANT: 12
    func testDeduplicateIsSafeInEveryFolderState() async throws {
        try await runMatrix(.deduplicate, setup: { try await $0.organizeAndDuplicate() }) { world in
            try await world.deduplicate()
        } rules: { before, after, world, label in
            self.assertDeduplicateRules(before, after, world, label)
        }
    }

    // AGENTS-INVARIANT: 1
    func testUndoReorganizeIsSafeInEveryFolderState() async throws {
        try await runMatrix(.undoReorganize, setup: { world in
            _ = try await world.organize()
            _ = try await world.reorganize()
        }) { world in
            try await world.undoReorganize()
        } rules: { before, after, _, label in
            XCTAssertEqual(
                before.contents.sorted(), after.contents.sorted(), "[\(label)] a file was lost or changed by moving it back"
            )
        }
    }

    // AGENTS-INVARIANT: 1
    // AGENTS-INVARIANT: 20
    func testRestoringDuplicatesIsSafeInEveryFolderState() async throws {
        try await runMatrix(.restoreDuplicates, setup: { world in
            try await world.organizeAndDuplicate()
            // One removed copy sits in the dated folders and two in an album, so a state that blocks
            // the dated folders still leaves something to put back.
            let removed = try await world.deduplicate(removing: { path, group in
                path.contains("/2024/") == group.contains { $0.hasSuffix("again 0.jpg") }
            })
            XCTAssertEqual(removed, 3, "[\(world.label)] the cleanup to restore did not happen")
        }) { world in
            try await world.restoreDuplicates()
        } rules: { before, after, world, label in
            self.assertNothingRemoved(before, after, label, except: world.expendable)
            XCTAssertEqual(
                (before.contents + world.trashedBeforeRun).sorted(),
                (after.contents + FolderSnapshot(of: world.trash).contents).sorted(),
                "[\(label)] a file is neither in the folder nor the Trash, or is in both"
            )
        }
    }

    // AGENTS-INVARIANT: 1
    // AGENTS-INVARIANT: 22
    func testPhotosImportHandOffIsSafeInEveryFolderState() async throws {
        try await runMatrix(.photosImport, setup: { _ in }) { world in
            try await world.importFromPhotos()
        } rules: { before, after, world, label in
            self.assertNothingRemoved(before, after, label, except: world.expendable)
        }
    }

    /// The folder changes after the plan was made and confirmed, before anything is moved.
    // AGENTS-INVARIANT: 18
    func testDeduplicateIsSafeWhenTheFolderChangesAfterTheReview() async throws {
        let changes: [(name: String, apply: @MainActor (FolderWorld, DeduplicationPlan, [String]) throws -> Void)] = [
            ("the kept copy is deleted", { _, _, kept in
                for path in kept { try FileManager.default.removeItem(atPath: path) }
            }),
            ("the kept copy is edited", { _, _, kept in
                for path in kept {
                    try Data("edited kept since the scan: \(path)".utf8).write(to: URL(fileURLWithPath: path))
                }
            }),
            ("the kept copy is moved out of the folder", { world, _, kept in
                for path in kept {
                    let to = world.outside.appendingPathComponent(URL(fileURLWithPath: path).lastPathComponent)
                    try FileManager.default.moveItem(atPath: path, toPath: to.path)
                }
            }),
            ("the kept copy becomes a link to the copy being removed", { _, plan, kept in
                let target = try XCTUnwrap(plan.items.first).path
                for path in kept {
                    try FileManager.default.removeItem(atPath: path)
                    try FileManager.default.createSymbolicLink(atPath: path, withDestinationPath: target)
                }
            }),
            ("the kept copy becomes a folder", { world, _, kept in
                for path in kept {
                    try FileManager.default.removeItem(atPath: path)
                    try world.write("inside", to: URL(fileURLWithPath: path).appendingPathComponent("a.jpg"))
                }
            }),
            ("the copy being removed is edited", { _, plan, _ in
                for item in plan.items {
                    try Data("edited target since the scan: \(item.path)".utf8).write(to: URL(fileURLWithPath: item.path))
                }
            }),
        ]
        for change in changes {
            let world = try makeWorld()
            try await world.organizeAndDuplicate()
            var before = FolderSnapshot(of: world.destination)
            var planned = 0
            _ = try? await world.deduplicate { plan, kept in
                planned = plan.items.count
                try change.apply(world, plan, kept)
                // What the person did in between is theirs; the rules start from here.
                before = FolderSnapshot(of: world.destination)
            }
            XCTAssertGreaterThan(planned, 0, "[\(change.name)] nothing was planned, so this proves nothing")
            XCTAssertEqual(
                FolderSnapshot(of: world.trash).contents, [],
                "[\(change.name)] a tampered target or last copy was moved to Trash"
            )
            assertDeduplicateRules(
                before, FolderSnapshot(of: world.destination), world, "Deduplicate × \(change.name)"
            )
        }
    }

    // AGENTS-INVARIANT: 23
    // AGENTS-INVARIANT: 33
    func testVerifyIsSafeAndTruthfulInEveryFolderState() async throws {
        try await runMatrix(.verify, setup: { world in
            _ = try await world.organize()
            _ = try await world.verify()
            try await world.startTracking()
        }) { world in
            let whole = try world.snapshot(of: world.destination, includingRecords: true)
            let outcome = try await world.verify()
            XCTAssertEqual(
                whole.difference(to: try world.snapshot(of: world.destination, includingRecords: true)), [],
                "[\(world.label)] Verify wrote to the folder it checks"
            )
            let wronglyMissing = outcome.rows.filter { $0.kind == .missing }.map(\.relativePath)
                .filter { whole.entries[$0]?.isFile == true }
            XCTAssertEqual(wronglyMissing, [], "[\(world.label)] Verify reported files that are there as missing")
            return outcome.summary.unchanged
        } rules: { before, after, _, label in
            XCTAssertEqual(before, after, "[\(label)] Verify changed the folder")
        }
    }

    // MARK: - Running and checking

    private func makeWorld() throws -> FolderWorld {
        let world = try FolderWorld()
        worlds.append(world)
        return world
    }

    private func runMatrix(
        _ operation: Operation,
        setup: @MainActor (FolderWorld) async throws -> Void,
        run: @MainActor (FolderWorld) async throws -> Int,
        rules: @MainActor (FolderSnapshot, FolderSnapshot, FolderWorld, String) -> Void
    ) async throws {
        for state in [Self.ordinary] + Self.states {
            let label = "\(operation.rawValue) × \(state.name)"
            let world = try makeWorld()
            world.label = label
            try state.shapeSource?(world)
            try await setup(world)
            try await state.apply(world)

            let destination = try world.snapshot(of: world.destination)
            let source = try world.snapshot(of: world.source, includingRecords: true)
            let outside = try world.snapshot(of: world.outside, includingRecords: true)
            let neighbours = world.neighbours()
            world.trashedBeforeRun = FolderSnapshot(of: world.trash).contents

            var work = 0
            let watchdog = world.pipe.map(PipeWatchdog.init)
            do {
                work = try await run(world)
            } catch {
                // Refusing is allowed, except where there is nothing to refuse.
                if state.leavesWork(for: operation) { XCTFail("[\(label)] failed: \(error)") }
            }
            if watchdog?.stop() == true { XCTFail("[\(label)] waited on a pipe as if it were a photo") }
            world.restorePermissions()
            if state.leavesWork(for: operation) { XCTAssertGreaterThan(work, 0, "[\(label)] did nothing") }

            XCTAssertEqual(
                source.difference(to: FolderSnapshot(of: world.source, includingRecords: true)), [],
                "[\(label)] the source folder changed"
            )
            XCTAssertEqual(
                outside.difference(to: FolderSnapshot(of: world.outside, includingRecords: true)), [],
                "[\(label)] a folder that was not chosen changed"
            )
            XCTAssertEqual(neighbours, world.neighbours(), "[\(label)] something appeared or vanished beside the folder")
            let after = FolderSnapshot(of: world.destination)
            rules(destination, after, world, label)
            state.check?(world, after, label)
        }
    }

    private func assertNothingRemoved(
        _ before: FolderSnapshot, _ after: FolderSnapshot, _ label: String, except allowed: Set<String> = []
    ) {
        let lost = before.entries.filter { path, entry in
            !entry.isDirectory && !allowed.contains(path) && after.entries[path] != entry
        }
        XCTAssertEqual(lost.keys.sorted(), [], "[\(label)] existing files were removed or changed")
    }

    private func assertDeduplicateRules(
        _ before: FolderSnapshot, _ after: FolderSnapshot, _ world: FolderWorld, _ label: String
    ) {
        XCTAssertEqual(
            Set(before.contents).subtracting(after.contents), [], "[\(label)] the last copy of a file left the folder"
        )
        let trashed = FolderSnapshot(of: world.trash).contents
        XCTAssertEqual(
            before.contents.sorted(), (after.contents + trashed).sorted(), "[\(label)] a file is neither in the folder nor the Trash"
        )
    }
}

// MARK: - What a folder holds

/// Every entry under a folder, without following links. Chronoframe's own records are left out
/// unless asked for.
struct FolderSnapshot: Equatable {
    enum Entry: Equatable {
        case directory
        case file(Data)
        case link(String)
        case other

        var isDirectory: Bool { self == .directory }
        var isFile: Bool { if case .file = self { return true } else { return false } }
    }

    private(set) var entries: [String: Entry] = [:]

    init(of root: URL, includingRecords: Bool = false) {
        // The chosen folder itself may be reached through a link; nothing below it is followed.
        let base = root.resolvingSymlinksInPath().path
        guard let enumerator = FileManager.default.enumerator(atPath: base) else { return }
        for case let relative as String in enumerator {
            if !includingRecords, relative.hasPrefix(".organize") { continue }
            let path = base + "/" + relative
            var info = stat()
            guard lstat(path, &info) == 0 else { continue }
            switch info.st_mode & S_IFMT {
            case S_IFDIR: entries[relative] = .directory
            case S_IFREG: entries[relative] = .file(FileManager.default.contents(atPath: path) ?? Data("unreadable".utf8))
            case S_IFLNK: entries[relative] = .link((try? FileManager.default.destinationOfSymbolicLink(atPath: path)) ?? "")
            default: entries[relative] = .other
            }
        }
    }

    /// The text of every file, with repeats.
    var contents: [String] {
        entries.values.compactMap { if case let .file(data) = $0 { return String(decoding: data, as: UTF8.self) } else { return nil } }
    }

    func difference(to other: FolderSnapshot) -> [String] {
        Set(entries.keys).union(other.entries.keys).filter { entries[$0] != other.entries[$0] }.sorted()
    }
}

// MARK: - One disposable set of folders

/// A source, a destination, an unrelated folder, a stand-in Trash and app state, all in one temporary
/// folder, driven through the real engines.
@MainActor
final class FolderWorld {
    let root: URL
    let source: URL
    let outside: URL
    let trash: URL
    let state: URL
    var destination: URL
    /// Destination entries an operation may remove.
    var expendable: Set<String> = []
    /// Where Organize put its copies, relative to the destination.
    private(set) var copies: Set<String> = []
    /// Which row of the matrix this is, for messages.
    var label = ""
    /// Set by the state that adds a pipe, so a run that blocks on it can be freed and reported.
    var pipe: URL?
    private var restricted: [(url: URL, mode: Int)] = []
    /// The text of every file Organize put in the destination.
    private(set) var copiedContents: Set<String> = []
    /// The text of the Takeout export's photos and sidecars, when the source holds one.
    private(set) var takeoutContents: Set<String> = []
    /// How the last Undo of a copy counted its files.
    var lastUndo: RunMetrics?
    var trashedBeforeRun: [String] = []
    /// The year the Takeout sidecars claim. No photo here was taken then.
    nonisolated static let takeoutSidecarYear = "2011"

    var year: URL { destination.appendingPathComponent("2024", isDirectory: true) }
    var sourcePhotos: [URL] {
        ["camera/IMG_20240102_101010.jpg", "camera/IMG_20240102_111111.jpg", "camera/IMG_20240315_121212.jpg"]
            .map(source.appendingPathComponent)
    }

    init() throws {
        root = FileManager.default.temporaryDirectory
            .appendingPathComponent("HostileFolder-\(UUID().uuidString)", isDirectory: true).resolvingSymlinksInPath()
        source = root.appendingPathComponent("source", isDirectory: true)
        destination = root.appendingPathComponent("destination", isDirectory: true)
        outside = root.appendingPathComponent("outside", isDirectory: true)
        trash = root.appendingPathComponent("trash", isDirectory: true)
        state = root.appendingPathComponent("state", isDirectory: true)
        for folder in [source, destination, outside, trash, state] {
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        }
        for (index, photo) in sourcePhotos.enumerated() { try write("photo \(index)", to: photo) }
        try write("someone else's file", to: outside.appendingPathComponent("bystander.jpg"))
        try write("already here", to: destination.appendingPathComponent("2023/05/05/family.jpg"))
        try write("notes", to: destination.appendingPathComponent("notes.txt"))
    }

    func destroy() {
        restorePermissions()
        try? FileManager.default.removeItem(at: root)
    }

    func write(_ text: String, to url: URL) throws {
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data(text.utf8).write(to: url)
    }

    func setPermissions(_ mode: Int, on url: URL) throws {
        try FileManager.default.setAttributes([.posixPermissions: mode], ofItemAtPath: url.path)
        restricted.append((url, mode))
    }

    /// What `folder` holds, including what the state made unreadable: the rules must see the files an
    /// operation could not. The permissions are put back before returning.
    func snapshot(of folder: URL, includingRecords: Bool = false) throws -> FolderSnapshot {
        for item in restricted {
            try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: item.url.path)
        }
        let snapshot = FolderSnapshot(of: folder, includingRecords: includingRecords)
        for item in restricted {
            try FileManager.default.setAttributes([.posixPermissions: item.mode], ofItemAtPath: item.url.path)
        }
        return snapshot
    }

    func restorePermissions() {
        for item in restricted {
            try? FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: item.url.path)
        }
        restricted = []
    }

    func neighbours() -> [String] {
        ((try? FileManager.default.contentsOfDirectory(atPath: root.path)) ?? []).sorted()
    }

    /// Moves an existing year folder to a name nothing plans to use.
    func setAsideYearFolder() throws {
        guard FileManager.default.fileExists(atPath: year.path) else { return }
        try FileManager.default.moveItem(at: year, to: destination.appendingPathComponent("Older photos"))
    }

    func replaceYearFolder(withLinkTo target: URL) throws {
        if FileManager.default.fileExists(atPath: year.path) {
            try FileManager.default.moveItem(at: year, to: target)
        } else {
            try FileManager.default.createDirectory(at: target, withIntermediateDirectories: true)
        }
        try FileManager.default.createSymbolicLink(at: year, withDestinationURL: target)
    }

    /// A Google Takeout export inside the source: two photos, each with a sidecar giving a date in
    /// another year.
    func addTakeoutExport() throws {
        let builder = try TakeoutFixtureBuilder(existingRoot: source)
        var files: [URL] = []
        for name in ["DSC_0042.jpg", "IMG_20240203_153000.jpg"] {
            let photo = try builder.addMedia(name)
            files.append(photo)
            files.append(try builder.sidecar(for: photo, takenAt: TakeoutFixtureBuilder.utc(2011, 7, 21, 10)))
        }
        takeoutContents = Set(try files.map { String(decoding: try Data(contentsOf: $0), as: UTF8.self) })
    }

    /// A Unix socket where a photo might be. A socket address is limited to 104 bytes, so it is
    /// made under a short name and then moved into place.
    func addSocket(at url: URL) throws {
        let short = FileManager.default.temporaryDirectory.appendingPathComponent("s-\(UUID().uuidString.prefix(8))")
        let descriptor = socket(AF_UNIX, SOCK_STREAM, 0)
        guard descriptor >= 0 else { throw POSIXError(.EIO) }
        defer { close(descriptor) }
        var address = sockaddr_un()
        address.sun_family = sa_family_t(AF_UNIX)
        let path = Array(short.path.utf8)
        guard path.count < MemoryLayout.size(ofValue: address.sun_path) else { throw POSIXError(.ENAMETOOLONG) }
        withUnsafeMutableBytes(of: &address.sun_path) { $0.copyBytes(from: path) }
        let bound = withUnsafePointer(to: &address) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                bind(descriptor, $0, socklen_t(MemoryLayout<sockaddr_un>.size))
            }
        }
        guard bound == 0 else { throw POSIXError(.EIO) }
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        guard rename(short.path, url.path) == 0 else { throw POSIXError(.EIO) }
    }

    /// Moves the destination elsewhere and leaves a link under its old name, so the same path
    /// still reaches it.
    func moveDestinationBehindLink() throws {
        let real = root.appendingPathComponent("real", isDirectory: true)
        try FileManager.default.moveItem(at: destination, to: real)
        try FileManager.default.createSymbolicLink(at: destination, withDestinationURL: real)
    }

    // MARK: Operations. Each returns how much it did.

    private func organizer() -> SwiftOrganizerEngine {
        SwiftOrganizerEngine(
            authorizer: UnrestrictedTrialAuthorizer(),
            profilesRepository: NoProfiles(fileURL: state.appendingPathComponent("profiles.yaml"))
        )
    }

    private func drain(_ stream: AsyncThrowingStream<RunEvent, Error>) async throws {
        for try await _ in stream {}
    }

    /// Files in the destination that were not there before `body`.
    private func added(by body: () async throws -> Void) async rethrows -> Set<String> {
        let before = FolderSnapshot(of: destination)
        try await body()
        return Set(FolderSnapshot(of: destination).entries.filter { $0.value.isFile && before.entries[$0.key] == nil }.keys)
    }

    @discardableResult
    func organize(parallel: Bool = false) async throws -> Int {
        let new = try await added {
            let engine = organizer()
            let prepared = try await engine.prepare(RunConfiguration(
                mode: .transfer, sourcePath: source.path, destinationPath: destination.path,
                parallelTransferEnabled: parallel
            ))
            defer { prepared.lease.release() }
            try await drain(engine.start(prepared.preflight.configuration))
        }
        copies.formUnion(new)
        for path in new {
            copiedContents.insert(String(decoding: try Data(contentsOf: destination.appendingPathComponent(path)), as: UTF8.self))
        }
        return new.count
    }

    func queueInterruptedCopy() throws {
        let database = try OrganizerDatabase(url: destination.appendingPathComponent(".organize_cache.db"))
        defer { database.close() }
        try database.enqueueQueuedJobs(try sourcePhotos.prefix(2).enumerated().map { index, photo in
            QueuedCopyJob(
                sourcePath: photo.path,
                destinationPath: year.appendingPathComponent("01/02/2024-01-02_00\(index + 1).jpg").path,
                hash: try FileIdentityHasher().hashIdentity(at: photo).rawValue,
                status: .pending
            )
        })
    }

    func resume() async throws -> Int {
        try await added {
            let engine = organizer()
            let prepared = try await engine.prepare(RunConfiguration(
                mode: .transfer, sourcePath: source.path, destinationPath: destination.path
            ))
            defer { prepared.lease.release() }
            try await drain(engine.resume(prepared.preflight.configuration))
        }.count
    }

    private func latestReceipt(_ prefix: String) throws -> URL? {
        let logs = destination.appendingPathComponent(".organize_logs")
        let names = (try? FileManager.default.contentsOfDirectory(atPath: logs.path)) ?? []
        return names.filter { $0.hasPrefix(prefix) && $0.hasSuffix(".json") }.sorted().last
            .map(logs.appendingPathComponent)
    }

    var hasCopyReceipt: Bool { (try? latestReceipt("audit_receipt_")) != nil }

    /// Counts what Undo removed, and what it rightly reported as already gone.
    func undoLatestCopy() async throws -> Int {
        let receipt = try XCTUnwrap(try latestReceipt("audit_receipt_"))
        let before = FolderSnapshot(of: destination)
        let goneAlready = copies.filter { before.entries[$0] == nil }.count
        var metrics = RunMetrics()
        for try await event in try organizer().revert(receiptURL: receipt, destinationRoot: destination.path) {
            if case let .complete(summary) = event { metrics = summary.metrics }
        }
        lastUndo = metrics
        let removed = before.contents.count - FolderSnapshot(of: destination).contents.count
        return removed + min(metrics.missingCount, goneAlready)
    }

    /// Undo of a layout change, through the run store as History does it.
    func undoReorganize() async throws -> Int {
        let receipt = try XCTUnwrap(try latestReceipt("reorganize_audit_receipt_"))
        let store = RunSessionStore(engine: organizer(), logStore: RunLogStore(), historyStore: HistoryStore())
        let moved = try await added {
            store.requestReorganizeRevert(receiptURL: receipt, destinationRoot: destination.path)
            let ended = await waitForCondition(timeoutNanoseconds: 60_000_000_000) { store.status != .running }
            XCTAssertTrue(ended, "[\(label)] Undo Reorganize did not end")
        }
        if store.status == .failed { throw UndoFailed(message: store.lastErrorMessage ?? "no message") }
        return moved.count
    }

    private struct UndoFailed: Error { let message: String }

    /// Restores the latest cleanup from the stand-in Trash.
    func restoreDuplicates() async throws -> Int {
        let receipt = try XCTUnwrap(try latestReceipt("dedupe_audit_receipt_"))
        return try await added {
            let engine = dedupeEngine()
            for try await _ in try engine.revert(receiptURL: receipt, destinationRoot: destination.path) {}
        }.count
    }

    /// An Apple Photos import, from the selection to the verified copy: export into staging, preview
    /// and copy from there, then clear the staging folder. PhotoKit is stood in for.
    func importFromPhotos() async throws -> Int {
        let ids = ["a", "b", "c"]
        let assets = ids.map {
            PhotosAssetSummary(
                id: $0, mediaKind: .photo, creationDate: Date(timeIntervalSince1970: 1_704_200_000),
                pixelWidth: 1, pixelHeight: 1, originalFilename: "\($0).jpg", isFavorite: false, isCloudStoredOnly: false
            )
        }
        let album = PhotosAlbumSummary(id: "all", title: "all", kind: .allPhotos, approximateCount: ids.count)
        let imports = PhotosImportStore(
            access: AllowedPhotosLibrary(),
            catalog: FakePhotosCatalog(albums: [album], assetsByAlbum: ["all": assets]),
            exporter: NamedBytesPhotosExporter(),
            stagingParentURL: state.appendingPathComponent("photos_import_staging", isDirectory: true)
        )
        imports.loadAlbumsIfAuthorized()
        for id in ids { imports.toggleSelection(id) }
        let prepared = await imports.prepareImport(destination: .init(path: destination.path, bookmarkKeys: []))
        let context = try XCTUnwrap(prepared, "[\(label)] nothing was exported: \(imports.statusMessage ?? "no reason")")
        let staged = FolderSnapshot(of: context.stagingDirectoryURL, includingRecords: true)
        XCTAssertEqual(staged.contents.filter { $0.hasPrefix("bytes of ") }.count, ids.count)

        let new = try await added {
            for mode in [RunMode.preview, .transfer] {
                let engine = organizer()
                let run = try await engine.prepare(RunConfiguration(
                    mode: mode, sourcePath: context.stagingDirectoryURL.path, destinationPath: context.destinationPath,
                    sourceDateHints: context.sourceDateHints, sourceAssetIdentifiers: context.assetIdentifiersByStagedPath
                ))
                defer { run.lease.release() }
                try await drain(engine.start(run.preflight.configuration))
            }
        }
        XCTAssertEqual(
            staged.difference(to: FolderSnapshot(of: context.stagingDirectoryURL, includingRecords: true)), [],
            "[\(label)] copying changed the staged originals"
        )
        // The copy's queue can still be closing when its events end, and cleanup keeps the folder
        // whenever it cannot read the queue. Cleanup may be asked again.
        let cleared = await waitForCondition(timeoutNanoseconds: 30_000_000_000) {
            imports.cleanupStaging(for: context)
            return !FileManager.default.fileExists(atPath: context.stagingDirectoryURL.path)
        }
        XCTAssertTrue(cleared, "[\(label)] the staged originals were left behind")
        let arrived = try new.map { String(decoding: try Data(contentsOf: destination.appendingPathComponent($0)), as: UTF8.self) }
        return Set(arrived).intersection(ids.map(NamedBytesPhotosExporter.bytes)).count
    }

    func reorganize() async throws -> Int {
        try await added {
            try await drain(organizer().reorganize(destinationRoot: destination.path, targetStructure: .yyyyMM))
        }.count
    }

    func organizeAndDuplicate() async throws {
        try await organize()
        for (index, _) in sourcePhotos.enumerated() {
            try write("photo \(index)", to: destination.appendingPathComponent("Album/again \(index).jpg"))
        }
    }

    private func dedupeEngine() -> NativeDeduplicateEngine {
        NativeDeduplicateEngine(
            authorizer: UnrestrictedTrialAuthorizer(),
            executor: DeduplicateExecutor(fileOperations: FolderTrash(root: trash))
        )
    }

    /// Scans, accepts every suggestion, and commits. `beforeCommit` gets the plan and the paths of the
    /// copies the plan relies on staying. `removing` overrides the suggestions: it is asked, for each
    /// photo of each group, whether that one goes.
    @discardableResult
    func deduplicate(
        beforeCommit: (DeduplicationPlan, [String]) throws -> Void = { _, _ in },
        removing: ((_ path: String, _ group: [String]) -> Bool)? = nil
    ) async throws -> Int {
        let configuration = DeduplicateConfiguration(destinationPath: destination.path)
        let engine = dedupeEngine()
        var clusters: [DuplicateCluster] = []
        var summary: DeduplicateSummary?
        for try await event in try engine.scan(configuration) {
            if case let .clusterDiscovered(cluster) = event { clusters.append(cluster) }
            if case let .complete(value) = event { summary = value }
        }
        var decisions = DeduplicationPlanner.suggestedDecisions(for: clusters, configuration: configuration)
        if let removing {
            for group in clusters.map({ $0.members.map(\.path) }) {
                for path in group { decisions.byPath[path] = removing(path, group) ? .delete : .keep }
            }
        }
        let plan = DeduplicationPlanner.plan(
            decisions: decisions,
            clusters: clusters,
            configuration: configuration,
            snapshot: try XCTUnwrap(summary).scanSnapshot
        )
        let removed = Set(plan.items.map(\.path))
        try beforeCommit(plan, clusters.flatMap(\.members).map(\.path).filter { !removed.contains($0) })
        for try await _ in try engine.commit(plan: plan, configuration: configuration) {}
        return FolderSnapshot(of: trash).contents.count
    }

    private var lastVerify: GuardianVerifyOutcome?
    private let libraryIdentity = GuardianLibraryIdentity(libraryUUID: "hostile-folder")

    private func verifier() -> SwiftGuardianVerifyEngine {
        let state = self.state
        return SwiftGuardianVerifyEngine(
            probe: GuardianLibraryProbe(), receiptReader: GuardianVerifyReceiptReader(),
            clock: { Date(timeIntervalSince1970: 1_700_000_000) }, stateDirectory: { _ in state }
        )
    }

    func verify() async throws -> GuardianVerifyOutcome {
        let outcome = try await verifier().verify(
            libraryURL: destination, libraryIdentity: libraryIdentity, isCancelled: { false }
        )
        lastVerify = outcome
        return outcome
    }

    func startTracking() async throws {
        _ = try await verifier().startTracking(
            libraryURL: destination, outcome: try XCTUnwrap(lastVerify), libraryIdentity: libraryIdentity
        )
    }
}

private final class NoProfiles: ProfilesRepositorying {
    private let fileURL: URL
    init(fileURL: URL) { self.fileURL = fileURL }
    func profilesFileURL() -> URL { fileURL }
    func loadProfiles() throws -> [Profile] { [] }
    func save(profile: Profile) throws {}
    func deleteProfile(named name: String) throws {}
}

/// Opening a pipe nobody writes to blocks for good. Asking to write without waiting succeeds only when
/// something has it open to read, and frees it, so a hang becomes a failure instead of a stuck suite.
/// It steps in only after a long stall: looking at a pipe without waiting on it is fine.
final class PipeWatchdog: @unchecked Sendable {
    private let lock = NSLock()
    private var stopped = false
    private var freedAReader = false

    init(pipe: URL) {
        let start = Date()
        Thread.detachNewThread { [self] in
            while !lock.withLock({ stopped }), Date().timeIntervalSince(start) < 10 { usleep(50_000) }
            while !lock.withLock({ stopped }) {
                let writer = open(pipe.path, O_WRONLY | O_NONBLOCK)
                if writer >= 0 {
                    lock.withLock { freedAReader = true }
                    close(writer)
                }
                usleep(50_000)
            }
        }
    }

    /// Whether anything had to be freed.
    func stop() -> Bool {
        lock.withLock { stopped = true; return freedAReader }
    }
}
