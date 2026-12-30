import Foundation
import XCTest
@testable import ChronoframeAppCore
@testable import ChronoframeCore

/// Random walks over flows that keep state from one step to the next, each with one rule checked
/// after every step. The seeds are fixed and the walks are short, so a run is repeatable, and a
/// failure names the seed and the steps that led to it.
@MainActor
final class SeededWalkTests: XCTestCase {
    private var roots: [URL] = []

    override func tearDown() async throws {
        for root in roots { try? FileManager.default.removeItem(at: root) }
        roots = []
    }

    // MARK: - Camera clock: apply, rebuild, undo, redo, relaunch

    /// What the database says a file's date was set to.
    private struct SavedDate: Equatable {
        var seconds: Int
        var offset: Int?
    }

    private struct Saved {
        var dates: [String: SavedDate]
        var batchIDs: [String: UUID]
        /// Batches not yet undone, newest first.
        var activeBatches: [UUID]
    }

    private struct Batch {
        var wrote: [String: SavedDate]
        var prior: [String: SavedDate?]
    }

    private enum ClockStep: CaseIterable {
        case apply, rebuild, undoButton, menuUndo, menuRedo, editRow, relaunch
    }

    /// The preview, the camera-clock sheet and the planner over one source and destination.
    @MainActor
    private final class Clock {
        let source: URL
        let destination: URL
        let engine = SwiftOrganizerEngine(authorizer: UnrestrictedTrialAuthorizer())
        var store = PreviewReviewStore()
        var undo = UndoManager()

        init(source: URL, destination: URL) {
            self.source = source
            self.destination = destination
            store.undoManager = undo
        }

        func relaunch() {
            store = PreviewReviewStore()
            undo = UndoManager()
            store.undoManager = undo
        }

        func rebuild() async throws {
            await store.resetAfterPendingWrites()
            let configuration = RunConfiguration(mode: .preview, sourcePath: source.path, destinationPath: destination.path)
            let run = try await engine.prepare(configuration)
            defer { run.lease.release() }
            var artifact: String?
            for try await event in try engine.start(run.preflight.configuration) {
                if case let .complete(summary) = event { artifact = summary.artifacts.previewReviewPath }
            }
            await store.load(
                artifactPath: try XCTUnwrap(artifact), destinationRoot: destination.path,
                sourceRoot: source.path, folderStructure: configuration.folderStructure
            )
        }

        func saved() throws -> Saved {
            let database = try OrganizerDatabase(
                url: destination.appendingPathComponent(EngineArtifactLayout.chronoframeDefault.queueDatabaseFilename)
            )
            defer { database.close() }
            var dates: [String: SavedDate] = [:]
            var ids: [String: UUID] = [:]
            for row in try database.loadReviewOverrides() {
                if let date = row.captureDate {
                    dates[row.sourcePath] = SavedDate(
                        seconds: Int(date.timeIntervalSince1970.rounded()), offset: row.bucketTimeZoneOffsetSeconds
                    )
                }
                ids[row.sourcePath] = row.batchID
            }
            return Saved(dates: dates, batchIDs: ids, activeBatches: try database.loadReviewOverrideBatches().map(\.id))
        }
    }

    // AGENTS-INVARIANT: 36
    func testAnyOrderOfCorrectionsUndoRedoAndRelaunchKeepsTheScreenAndThePlanOnTheSavedDates() throws {
        var reached: [String: Int] = [:]
        for seed: UInt64 in [1, 2, 3, 5, 8, 13] {
            var random = SplitMix(state: seed)
            let world = try makeRealFolder("clock-walk-\(seed)")
            let source = world.appendingPathComponent("source", isDirectory: true)
            let destination = world.appendingPathComponent("destination", isDirectory: true)
            // Twins are one file twice; the planner shares a lone date between them, so rows are only
            // edited one at a time where there is no twin.
            let files = [
                "A/IMG_20240102_101010.CR3": "raw", "A/IMG_20240102_101010.JPG": "developed",
                "A/IMG_20240101_003000.jpg": "twin", "B/IMG_20240615_103000.jpg": "summer",
                "B/IMG_20240101_003000.jpg": "twin", "B/IMG_20231231_235000.jpg": "new year's eve",
            ]
            for (name, text) in files { try write(text, to: source.appendingPathComponent(name)) }
            try FileManager.default.createDirectory(at: destination, withIntermediateDirectories: true)
            let untouched = FolderSnapshot(of: source, includingRecords: true)
            let touchedAt = try modificationDates(under: source)

            let clock = Clock(source: source, destination: destination)
            try pumping { try await clock.rebuild() }
            let natural = Dictionary(uniqueKeysWithValues: clock.store.items.map {
                ($0.sourcePath, Int(($0.resolvedDate?.timeIntervalSince1970 ?? 0).rounded()))
            })
            XCTAssertEqual(natural.count, files.count)

            var batches: [UUID: Batch] = [:]
            var steps: [String] = []
            var edits = 0
            var problems: [String] = []

            for _ in 0..<16 where problems.isEmpty {
                var step = ClockStep.allCases[random.below(ClockStep.allCases.count)]
                // Corrections are what the walk is about, so take more of them.
                if random.below(4) == 0 { step = .apply }
                if step == .menuUndo, !clock.undo.canUndo { step = .apply }
                if step == .menuRedo, !clock.undo.canRedo { step = .rebuild }
                let before = try clock.saved()
                let locked = clock.store.rowsAreOutOfDate
                var mustBeStale = false

                switch step {
                case .apply:
                    let correction: BatchClockCorrection = [
                        .shift(seconds: 3_600), .shift(seconds: -3_600), .shift(seconds: 40 * 86_400),
                        .assignDay(year: 2019, month: 7, day: 4),
                    ][random.below(4)]
                    let folder = [nil, "A", "B"][random.below(3)]
                    steps.append("apply \(correction) to \(folder ?? "everything")")
                    let applied = try pumping { () -> Bool in
                        let store = clock.store
                        let sheet = BatchClockPlanner.preview(
                            items: store.items,
                            selection: BatchClockSelection(
                                folders: folder.map { [clock.source.appendingPathComponent($0).path] } ?? []
                            ),
                            correction: correction,
                            partners: await BatchClockUnits.partners(for: store.items.map(\.sourcePath)),
                            context: BatchClockContext(
                                sourceRoot: clock.source.path, destinationRoot: clock.destination.path,
                                folderStructure: .yyyyMMDD
                            )
                        )
                        return await store.applyBatch(sheet, correction: correction) != nil
                    }
                    if locked, applied { problems.append("a correction was accepted on rows that are out of date") }
                    if locked { reached["refused correction", default: 0] += 1 }
                    if applied { reached["correction", default: 0] += 1; mustBeStale = true }
                case .rebuild:
                    steps.append("rebuild")
                    try pumping { try await clock.rebuild() }
                case .relaunch:
                    steps.append("relaunch")
                    clock.relaunch()
                    try pumping { try await clock.rebuild() }
                    reached["relaunch", default: 0] += 1
                case .undoButton:
                    steps.append("undo button")
                    let undone = try pumping { await clock.store.undoLastBatch() != nil }
                    if undone { reached["button undo", default: 0] += 1; mustBeStale = true }
                case .menuUndo, .menuRedo:
                    steps.append(step == .menuUndo ? "menu undo \(clock.undo.undoActionName)" : "menu redo")
                    if step == .menuUndo { clock.undo.undo() } else { clock.undo.redo() }
                    try pumping { await clock.store.drainPendingPersists() }
                    reached[step == .menuUndo ? "menu undo" : "menu redo", default: 0] += 1
                    mustBeStale = true
                case .editRow:
                    let rows = clock.store.items.filter { !$0.sourcePath.hasSuffix("IMG_20240101_003000.jpg") }
                    let row = rows.sorted { $0.sourcePath < $1.sourcePath }[random.below(rows.count)]
                    edits += 1
                    // A day no correction can produce.
                    let date = Date(timeIntervalSince1970: TimeInterval(631_195_200 + edits * 86_400))
                    steps.append("edit \(row.sourcePath.suffix(30))")
                    try pumping { await clock.store.saveOverride(for: row, captureDate: date, eventName: nil) }
                    try pumping { await clock.store.drainPendingPersists() }
                    if !locked { reached["row edit", default: 0] += 1; mustBeStale = true }
                }

                let after = try clock.saved()
                if locked, step == .apply || step == .editRow, after.dates != before.dates {
                    problems.append("saved dates changed although the rows are out of date")
                }

                for id in after.activeBatches where !before.activeBatches.contains(id) {
                    let paths = after.batchIDs.filter { $0.value == id }.map(\.key)
                    batches[id] = Batch(
                        wrote: Dictionary(uniqueKeysWithValues: paths.compactMap { path in
                            after.dates[path].map { (path, $0) }
                        }),
                        prior: Dictionary(uniqueKeysWithValues: paths.map { ($0, before.dates[$0]) })
                    )
                }
                // Undo gives back the earlier date only where the batch's date is still there.
                for id in before.activeBatches where !after.activeBatches.contains(id) {
                    guard let batch = batches[id] else { continue }
                    for path in natural.keys {
                        let held = before.dates[path]
                        let expected: SavedDate?
                        if let wrote = batch.wrote[path], held == wrote {
                            expected = batch.prior[path] ?? nil
                        } else {
                            expected = held
                        }
                        if after.dates[path] != expected {
                            problems.append("undoing a correction left \(path.suffix(30)) at \(String(describing: after.dates[path])), expected \(String(describing: expected))")
                        }
                    }
                }

                if mustBeStale, after.dates != before.dates, !clock.store.isStale {
                    problems.append("saved dates changed and the preview may still be copied")
                }
                if step == .rebuild || step == .relaunch, clock.store.isStale || clock.store.rowsAreOutOfDate {
                    problems.append("a rebuilt preview is still stale")
                }
                if clock.store.rowsAreOutOfDate {
                    reached["rows out of date", default: 0] += 1
                    if !clock.store.isStale { problems.append("rows are out of date and the preview may still be copied") }
                } else {
                    // What is on screen, and after a rebuild what the planner uses, are the saved dates.
                    for item in clock.store.items {
                        let shown = item.resolvedDate.map { Int($0.timeIntervalSince1970.rounded()) }
                        let expected = after.dates[item.sourcePath]?.seconds ?? natural[item.sourcePath]
                        if shown != expected {
                            problems.append("\(item.sourcePath.suffix(30)) shows \(String(describing: shown)), saved \(String(describing: expected))")
                        }
                    }
                }
                let touchedNow = try modificationDates(under: source)
                if FolderSnapshot(of: source, includingRecords: true) != untouched || touchedNow != touchedAt {
                    problems.append("a source file changed")
                }
            }
            XCTAssertEqual(problems, [], "seed \(seed), steps: \(steps)")
        }
        for what in [
            "correction", "button undo", "menu undo", "menu redo", "row edit", "relaunch",
            "rows out of date", "refused correction",
        ] {
            XCTAssertGreaterThan(reached[what] ?? 0, 0, "no walk reached \"\(what)\", so it proves nothing there")
        }
    }

    // MARK: - Deduplicate: restore, then restore again

    private enum RestoreStep: CaseIterable {
        case restore, deleteFile, editFile, occupyPath, tamperTrash, emptyTrashItem, forgetRecord, cleanUpAgain
    }

    // AGENTS-INVARIANT: 20
    func testRestoringAgainAndAgainNeverOverwritesOrLosesAFile() async throws {
        let manager = FileManager.default
        var reached: [String: Int] = [:]
        for seed: UInt64 in [1, 2, 3, 5, 8, 13] {
            var random = SplitMix(state: seed)
            let world = try FolderWorld()
            roots.append(world.root)
            // Spelled as receipts spell paths (/private/var, not /var), so the two compare.
            let real = try XCTUnwrap(realpath(world.destination.path, nil))
            world.destination = URL(fileURLWithPath: String(cString: real), isDirectory: true)
            free(real)
            try await world.organizeAndDuplicate()
            try await world.deduplicate()
            let logs = world.destination.appendingPathComponent(".organize_logs")
            func receipts() throws -> [URL] {
                try manager.contentsOfDirectory(atPath: logs.path)
                    .filter { $0.hasPrefix("dedupe_audit_receipt_") && $0.hasSuffix(".json") }.sorted()
                    .map(logs.appendingPathComponent)
            }
            /// What each receipt's files held when they were moved to the Trash.
            var trashedBytes: [String: [String: Data]] = [:]
            func noteNewReceipts() throws {
                for url in try receipts() where trashedBytes[url.lastPathComponent] == nil {
                    let receipt = try JSONDecoder.dedupe.decode(DeduplicateAuditReceipt.self, from: Data(contentsOf: url))
                    XCTAssertFalse(receipt.items.isEmpty)
                    trashedBytes[url.lastPathComponent] = Dictionary(uniqueKeysWithValues: try receipt.items.map {
                        ($0.originalPath, try Data(contentsOf: try XCTUnwrap($0.trashURL.flatMap(URL.init(string:)))))
                    })
                }
            }
            try noteNewReceipts()

            var steps: [String] = []
            var problems: [String] = []
            func relative(_ path: String) -> String { String(path.dropFirst(world.destination.path.count + 1)) }

            func restore(_ receiptURL: URL) async throws -> DeduplicateCommitSummary {
                let engine = NativeDeduplicateEngine(
                    authorizer: UnrestrictedTrialAuthorizer(),
                    executor: DeduplicateExecutor(fileOperations: FolderTrash(root: world.trash))
                )
                var summary: DeduplicateCommitSummary?
                for try await event in try engine.revert(receiptURL: receiptURL, destinationRoot: world.destination.path) {
                    if case let .complete(value) = event { summary = value }
                }
                return try XCTUnwrap(summary)
            }

            /// One restore pass, checked against what the folders held just before it.
            func checkedRestore(_ receiptURL: URL, _ label: String) async throws {
                let receipt = try JSONDecoder.dedupe.decode(DeduplicateAuditReceipt.self, from: Data(contentsOf: receiptURL))
                let bytes = try XCTUnwrap(trashedBytes[receiptURL.lastPathComponent])
                let record = Set(DeduplicateRestoreRecord.load(for: receiptURL)?.restoredPaths ?? [])
                let library = FolderSnapshot(of: world.destination)
                let trash = FolderSnapshot(of: world.trash)

                // What a restore owes, worked out from the folders alone.
                var due: Set<String> = []
                var alreadyBack = 0
                for item in receipt.items {
                    if manager.fileExists(atPath: item.originalPath) {
                        if record.contains(item.originalPath)
                            || manager.contents(atPath: item.originalPath) == bytes[item.originalPath] {
                            alreadyBack += 1
                        }
                    } else if let held = item.trashURL.flatMap(URL.init(string:)),
                              manager.contents(atPath: held.path) == bytes[item.originalPath] {
                        due.insert(relative(item.originalPath))
                    }
                }

                let summary = try await restore(receiptURL)
                let after = FolderSnapshot(of: world.destination)
                for (path, entry) in library.entries where !entry.isDirectory && after.entries[path] != entry {
                    problems.append("\(label): \(path) was overwritten or removed")
                }
                let appeared = Set(after.entries.filter { !$0.value.isDirectory && library.entries[$0.key] == nil }.keys)
                if appeared != due {
                    problems.append("\(label): put back \(appeared.sorted()), owed \(due.sorted())")
                }
                for path in appeared {
                    let full = world.destination.appendingPathComponent(path).path
                    if manager.contents(atPath: full) != bytes[full] {
                        problems.append("\(label): \(path) came back with other bytes")
                    }
                }
                if (library.contents + trash.contents).sorted()
                    != (after.contents + FolderSnapshot(of: world.trash).contents).sorted() {
                    problems.append("\(label): a file was lost or copied")
                }
                if summary.deletedCount != due.count || summary.failedCount != receipt.items.count - due.count - alreadyBack {
                    problems.append("\(label): reported \(summary.deletedCount) restored and \(summary.failedCount) failed, expected \(due.count) and \(receipt.items.count - due.count - alreadyBack)")
                }
                let written = DeduplicateRestoreRecord.load(for: receiptURL)
                for path in written?.restoredPaths ?? [] where !manager.fileExists(atPath: path) {
                    problems.append("\(label): the record says \(relative(path)) is back and it is not there")
                }
                if written?.isComplete == true, receipt.items.contains(where: { !manager.fileExists(atPath: $0.originalPath) }) {
                    problems.append("\(label): recorded as complete with files still missing")
                }
                if !due.isEmpty { reached["restored", default: 0] += 1 }
                if alreadyBack > 0 { reached["already back", default: 0] += 1 }
                if summary.failedCount > 0 { reached["refused", default: 0] += 1 }
            }

            for _ in 0..<14 where problems.isEmpty {
                var step = RestoreStep.allCases[random.below(RestoreStep.allCases.count)]
                if random.below(3) == 0 { step = .restore }
                let all = try receipts()
                let chosen = all[random.below(all.count)]
                let paths = (trashedBytes[chosen.lastPathComponent] ?? [:]).keys.sorted()
                let path = paths[random.below(paths.count)]
                let receipt = try JSONDecoder.dedupe.decode(DeduplicateAuditReceipt.self, from: Data(contentsOf: chosen))
                let held = receipt.items.first { $0.originalPath == path }?.trashURL.flatMap(URL.init(string:))

                switch step {
                case .restore:
                    steps.append("restore \(all.firstIndex(of: chosen) ?? 0), then again")
                    try await checkedRestore(chosen, "restore")
                    try await checkedRestore(chosen, "restore again")
                    reached["restore twice", default: 0] += 1
                case .deleteFile:
                    steps.append("delete \(relative(path))")
                    try? manager.removeItem(atPath: path)
                case .editFile:
                    steps.append("edit \(relative(path))")
                    if manager.fileExists(atPath: path) { try Data("edited \(steps.count)".utf8).write(to: URL(fileURLWithPath: path)) }
                case .occupyPath:
                    steps.append("put another file at \(relative(path))")
                    if !manager.fileExists(atPath: path) { try world.write("newcomer \(steps.count)", to: URL(fileURLWithPath: path)) }
                case .tamperTrash:
                    steps.append("change the trashed \(relative(path))")
                    if let held, manager.fileExists(atPath: held.path) { try Data("tampered \(steps.count)".utf8).write(to: held) }
                case .emptyTrashItem:
                    steps.append("empty \(relative(path)) from the Trash")
                    if let held { try? manager.removeItem(at: held) }
                case .forgetRecord:
                    steps.append("lose the restore record")
                    try? manager.removeItem(at: DeduplicateRestoreRecord.url(for: chosen))
                case .cleanUpAgain:
                    steps.append("clean up again")
                    try world.write("extra \(steps.count)", to: world.destination.appendingPathComponent("Album/extra \(steps.count) a.jpg"))
                    try world.write("extra \(steps.count)", to: world.destination.appendingPathComponent("Album/extra \(steps.count) b.jpg"))
                    try await world.deduplicate()
                    try noteNewReceipts()
                }
            }
            XCTAssertEqual(problems, [], "seed \(seed), steps: \(steps)")
        }
        for what in ["restore twice", "restored", "already back", "refused"] {
            XCTAssertGreaterThan(reached[what] ?? 0, 0, "no walk reached \"\(what)\", so it proves nothing there")
        }
    }

    // MARK: - Files

    private func makeRealFolder(_ name: String) throws -> URL {
        let url = FileManager.default.temporaryDirectory
            .appendingPathComponent("SeededWalk-\(name)-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        let real = try XCTUnwrap(realpath(url.path, nil))
        defer { free(real) }
        let resolved = URL(fileURLWithPath: String(cString: real), isDirectory: true)
        roots.append(resolved)
        return resolved
    }

    private func write(_ text: String, to url: URL) throws {
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data(text.utf8).write(to: url)
    }

    private func modificationDates(under root: URL) throws -> [String: Date] {
        var dates: [String: Date] = [:]
        for name in try FileManager.default.subpathsOfDirectory(atPath: root.path) {
            dates[name] = try FileManager.default.attributesOfItem(atPath: root.appendingPathComponent(name).path)[.modificationDate] as? Date
        }
        return dates
    }
}
