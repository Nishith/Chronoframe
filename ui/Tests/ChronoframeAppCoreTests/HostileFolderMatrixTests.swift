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
/// To extend: add a `State` (a way the folder can look) or an operation test (a way to act on it).
@MainActor
final class HostileFolderMatrixTests: XCTestCase {
    private var worlds: [FolderWorld] = []

    override func tearDown() async throws {
        for world in worlds { world.destroy() }
        worlds = []
    }

    // MARK: - States

    private struct State {
        let name: String
        /// Nothing here is in the way, so every operation must still do its job. Without this, a state
        /// that quietly switches a feature off would pass.
        var harmless = false
        /// Changes the destination after the operation's own setup, before it runs.
        let apply: @MainActor (FolderWorld) throws -> Void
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
    ]

    // MARK: - Operations

    // AGENTS-INVARIANT: 1
    // AGENTS-INVARIANT: 4
    func testOrganizeIsSafeInEveryFolderState() async throws {
        for parallel in [false, true] {
            try await runMatrix("Organize\(parallel ? " (parallel)" : "")", setup: { _ in }) { world in
                try await world.organize(parallel: parallel)
            } rules: { before, after, world, label in
                self.assertNothingRemoved(before, after, label, except: world.expendable)
            }
        }
    }

    // AGENTS-INVARIANT: 1
    // AGENTS-INVARIANT: 4
    func testResumeIsSafeInEveryFolderState() async throws {
        try await runMatrix("Resume", setup: { try $0.queueInterruptedCopy() }) { world in
            try await world.resume()
        } rules: { before, after, world, label in
            self.assertNothingRemoved(before, after, label, except: world.expendable)
        }
    }

    // AGENTS-INVARIANT: 1
    // AGENTS-INVARIANT: 8
    func testUndoIsSafeInEveryFolderState() async throws {
        try await runMatrix("Undo", setup: { _ = try await $0.organize() }) { world in
            try await world.undoLatestCopy()
        } rules: { before, after, world, label in
            self.assertNothingRemoved(before, after, label, except: world.expendable.union(world.copies))
        }
    }

    // AGENTS-INVARIANT: 1
    func testReorganizeIsSafeInEveryFolderState() async throws {
        try await runMatrix("Reorganize", setup: { _ = try await $0.organize() }) { world in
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
        try await runMatrix("Deduplicate", setup: { try await $0.organizeAndDuplicate() }) { world in
            try await world.deduplicate()
        } rules: { before, after, world, label in
            self.assertDeduplicateRules(before, after, world, label)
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
                for path in kept { try Data("edited since the scan".utf8).write(to: URL(fileURLWithPath: path)) }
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
                    try Data("edited since the scan".utf8).write(to: URL(fileURLWithPath: item.path))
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
            assertDeduplicateRules(
                before, FolderSnapshot(of: world.destination), world, "Deduplicate × \(change.name)"
            )
        }
    }

    // AGENTS-INVARIANT: 23
    // AGENTS-INVARIANT: 33
    func testVerifyIsSafeAndTruthfulInEveryFolderState() async throws {
        try await runMatrix("Verify", setup: { world in
            _ = try await world.organize()
            _ = try await world.verify()
            try await world.startTracking()
        }) { world in
            let whole = FolderSnapshot(of: world.destination, includingRecords: true)
            let outcome = try await world.verify()
            XCTAssertEqual(
                whole.difference(to: FolderSnapshot(of: world.destination, includingRecords: true)), [],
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
        _ operation: String,
        setup: @MainActor (FolderWorld) async throws -> Void,
        run: @MainActor (FolderWorld) async throws -> Int,
        rules: @MainActor (FolderSnapshot, FolderSnapshot, FolderWorld, String) -> Void
    ) async throws {
        for state in [Self.ordinary] + Self.states {
            let label = "\(operation) × \(state.name)"
            let world = try makeWorld()
            world.label = label
            try await setup(world)
            try state.apply(world)

            let destination = FolderSnapshot(of: world.destination)
            let source = FolderSnapshot(of: world.source, includingRecords: true)
            let outside = FolderSnapshot(of: world.outside, includingRecords: true)
            let neighbours = world.neighbours()

            var work = 0
            let watchdog = world.pipe.map(PipeWatchdog.init)
            do {
                work = try await run(world)
            } catch {
                // Refusing is allowed, except where there is nothing to refuse.
                if state.harmless { XCTFail("[\(label)] failed: \(error)") }
            }
            if watchdog?.stop() == true { XCTFail("[\(label)] waited on a pipe as if it were a photo") }
            world.restorePermissions()
            if state.harmless { XCTAssertGreaterThan(work, 0, "[\(label)] did nothing") }

            XCTAssertEqual(
                source.difference(to: FolderSnapshot(of: world.source, includingRecords: true)), [],
                "[\(label)] the source folder changed"
            )
            XCTAssertEqual(
                outside.difference(to: FolderSnapshot(of: world.outside, includingRecords: true)), [],
                "[\(label)] a folder that was not chosen changed"
            )
            XCTAssertEqual(neighbours, world.neighbours(), "[\(label)] something appeared or vanished beside the folder")
            rules(destination, FolderSnapshot(of: world.destination), world, label)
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
    private var restricted: [URL] = []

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
        restricted.append(url)
    }

    func restorePermissions() {
        for url in restricted { try? FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: url.path) }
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

    func undoLatestCopy() async throws -> Int {
        let logs = destination.appendingPathComponent(".organize_logs")
        let receipts = try FileManager.default.contentsOfDirectory(atPath: logs.path)
            .filter { $0.hasPrefix("audit_receipt_") && $0.hasSuffix(".json") }.sorted()
        let receipt = logs.appendingPathComponent(try XCTUnwrap(receipts.last))
        let before = FolderSnapshot(of: destination).contents.count
        try await drain(organizer().revert(receiptURL: receipt, destinationRoot: destination.path))
        return before - FolderSnapshot(of: destination).contents.count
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

    /// Scans, accepts every suggestion, and commits. `beforeCommit` gets the plan and the paths of the
    /// copies the plan relies on staying.
    func deduplicate(
        beforeCommit: (DeduplicationPlan, [String]) throws -> Void = { _, _ in }
    ) async throws -> Int {
        let configuration = DeduplicateConfiguration(destinationPath: destination.path)
        let engine = NativeDeduplicateEngine(
            authorizer: UnrestrictedTrialAuthorizer(),
            executor: DeduplicateExecutor(fileOperations: FolderTrash(root: trash))
        )
        var clusters: [DuplicateCluster] = []
        var summary: DeduplicateSummary?
        for try await event in try engine.scan(configuration) {
            if case let .clusterDiscovered(cluster) = event { clusters.append(cluster) }
            if case let .complete(value) = event { summary = value }
        }
        let plan = DeduplicationPlanner.plan(
            decisions: DeduplicationPlanner.suggestedDecisions(for: clusters, configuration: configuration),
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
private final class PipeWatchdog: @unchecked Sendable {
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

/// Moves to a folder instead of the real Trash.
private final class FolderTrash: DeduplicateFileOperations, @unchecked Sendable {
    private let root: URL
    init(root: URL) { self.root = root }

    func removeItem(at url: URL) throws { try FileManager.default.removeItem(at: url) }
    func trashItem(at url: URL) throws -> URL? {
        let destination = root.appendingPathComponent("\(UUID().uuidString)-\(url.lastPathComponent)")
        try FileManager.default.moveItem(at: url, to: destination)
        return destination
    }
    func moveItem(at sourceURL: URL, to destinationURL: URL) throws {
        try FileManager.default.moveItem(at: sourceURL, to: destinationURL)
    }
    func createDirectory(at url: URL, withIntermediateDirectories createIntermediates: Bool) throws {
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: createIntermediates)
    }
}
