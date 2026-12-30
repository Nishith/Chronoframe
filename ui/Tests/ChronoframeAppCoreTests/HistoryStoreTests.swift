import Foundation
import XCTest
@testable import ChronoframeAppCore

@MainActor
final class HistoryStoreTests: XCTestCase {
    func testPermissionFailurePreservesSnapshotAndReconnectRefreshClearsError() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let entry = RunHistoryEntry(kind: .runLog, title: "Run Log", path: root.appendingPathComponent("old.log").path, createdAt: .now)
        let source = TransferredSourceRecord(sourcePath: "/Card", firstTransferredAt: .now, lastTransferredAt: .now, runCount: 1, lastCopiedCount: 344, totalCopiedCount: 344)
        let indexer = RetryingHistoryIndexer(entries: [entry])
        let store = HistoryStore(entries: [entry], transferredSources: [source], destinationRoot: root.path, indexer: indexer)
        let tracker = SecurityScopeCloseTracker()
        var requestedRoots: [String] = []
        store.setDestinationScopeProvider { path in
            requestedRoots.append(path)
            return tracker.makeScope()
        }
        await store.refresh(destinationRoot: root.path)
        XCTAssertEqual(store.entries, [entry])
        XCTAssertEqual(store.transferredSources, [source])
        XCTAssertTrue(store.needsFolderAccess)
        XCTAssertNotNil(store.lastRefreshError)
        XCTAssertEqual(tracker.closeCount, 1)

        await store.refresh(destinationRoot: root.path)
        XCTAssertEqual(store.entries, [entry])
        XCTAssertFalse(store.needsFolderAccess)
        XCTAssertNil(store.lastRefreshError)
        XCTAssertEqual(requestedRoots, [root.path, root.path])
        XCTAssertEqual(tracker.closeCount, 2)
    }

    func testLoadEntriesCallsEntriesLoadedHookBeforeScopeCloses() async {
        let entry = RunHistoryEntry(
            kind: .auditReceipt,
            title: "Audit Receipt",
            path: "/tmp/run/.organize_logs/audit_receipt.json",
            relativePath: ".organize_logs/audit_receipt.json",
            fileSizeBytes: 512,
            createdAt: Date(timeIntervalSince1970: 20)
        )
        let store = HistoryStore(indexer: MockRunHistoryIndexer(result: .success([entry])))
        let tracker = SecurityScopeCloseTracker()
        store.setDestinationScopeProvider { _ in tracker.makeScope() }

        var calls: [(entries: [RunHistoryEntry], root: String, closeCountAtCall: Int)] = []
        store.onEntriesLoaded = { entries, root in
            calls.append((entries, root, tracker.closeCount))
        }

        await store.refresh(destinationRoot: "/tmp/run")

        XCTAssertEqual(calls.count, 1)
        XCTAssertEqual(calls.first?.entries, [entry])
        XCTAssertEqual(calls.first?.root, "/tmp/run")
        XCTAssertEqual(calls.first?.closeCountAtCall, 0, "the hook runs while the destination scope is still open")
        XCTAssertEqual(tracker.closeCount, 1)
    }

    /// Both loads take the destination lock. The second used to be refused by the first, whose own
    /// result was already superseded, so neither was shown.
    func testAnOverlappingLoadStillShowsTheEntries() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let entry = RunHistoryEntry(kind: .runLog, title: "Run Log", path: root.appendingPathComponent("a.log").path, createdAt: .now)
        let indexer = HeldHistoryIndexer(entries: [entry])
        let store = HistoryStore(indexer: indexer)
        store.setDestinationRoot(root.path)

        let first = Task { await store.loadEntries() }
        while !indexer.hasStarted { try await Task.sleep(for: .milliseconds(5)) }
        // The first load holds the lock now. A second one starts, then a third.
        let second = Task { await store.loadEntries() }
        let third = Task { await store.loadEntries() }
        try await Task.sleep(for: .milliseconds(100))
        indexer.release()
        await first.value
        await second.value
        await third.value

        XCTAssertEqual(store.entries, [entry])
        XCTAssertNil(store.lastRefreshError)
        XCTAssertEqual(indexer.scanCount, 2, "the second load was superseded before it read anything")
    }

    /// A drive that doesn't answer must not hold up the folder chosen after it.
    func testALoadOfAnotherFolderDoesNotWaitForASlowOne() async throws {
        let parent = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let slow = parent.appendingPathComponent("slow"), other = parent.appendingPathComponent("other")
        for folder in [slow, other] {
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        }
        defer { try? FileManager.default.removeItem(at: parent) }
        let entry = RunHistoryEntry(kind: .runLog, title: "Run Log", path: other.appendingPathComponent("a.log").path, createdAt: .now)
        let indexer = HeldHistoryIndexer(entries: [entry])
        let store = HistoryStore(indexer: indexer)
        store.setDestinationRoot(slow.path)
        let first = Task { await store.loadEntries() }
        while !indexer.hasStarted { try await Task.sleep(for: .milliseconds(5)) }

        store.setDestinationRoot(other.path)
        let second = Task { await store.loadEntries() }
        for _ in 0..<400 where store.entries.isEmpty { try await Task.sleep(for: .milliseconds(5)) }
        XCTAssertEqual(store.entries, [entry], "shown while the first folder is still being read")

        indexer.release()
        await first.value
        await second.value
        XCTAssertEqual(store.entries, [entry])
    }

    func testEntriesLoadedHookIsNotCalledWhenIndexingFails() async {
        let store = HistoryStore(indexer: MockRunHistoryIndexer(result: .failure(MockRunHistoryIndexer.Error.sample)))
        var callCount = 0
        store.onEntriesLoaded = { _, _ in callCount += 1 }

        await store.refresh(destinationRoot: "/tmp/run")

        XCTAssertEqual(callCount, 0)
    }

    /// Taking the lock makes the folder's log directory, and with it a new, empty folder where the
    /// person's library used to be (chronoframe-planning#168).
    func testReadingHistoryOfADeletedFolderDoesNotMakeItAgain() async throws {
        let parent = FileManager.default.temporaryDirectory
            .appendingPathComponent("HistoryDeleted-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: parent, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: parent) }
        let library = parent.appendingPathComponent("Library", isDirectory: true)
        let store = HistoryStore()

        await store.refresh(destinationRoot: library.path)

        XCTAssertFalse(FileManager.default.fileExists(atPath: library.path))
        XCTAssertTrue(store.entries.isEmpty)
        XCTAssertNil(store.lastRefreshError)
    }

    /// A cleanup's own refresh and Run History opening can overlap. The second used to fail on the
    /// first one's lock while the first one's list was dropped (chronoframe-planning#183).
    func testARefreshWaitsForAnEarlierOneOfTheSameFolder() async throws {
        let folder = try makeFolderWithLogs()
        let indexer = GatedHistoryIndexer()
        let store = HistoryStore(destinationRoot: folder.path, indexer: indexer)

        let first = Task { await store.loadEntries() }
        await waitUntil { indexer.started == [folder.path] }
        let second = Task { await store.loadEntries() }
        // Long enough for a refresh that does not wait to meet the lock.
        await waitUntil(timeout: 0.5) { store.lastRefreshError != nil }
        XCTAssertNil(store.lastRefreshError)
        indexer.open()
        await first.value
        await second.value

        XCTAssertEqual(store.entries.map(\.path), [folder.path])
        XCTAssertNil(store.lastRefreshError)
        XCTAssertEqual(indexer.started, [folder.path, folder.path], "the later refresh reads again")
    }

    func testAnotherFolderDoesNotWaitAndComingBackDoes() async throws {
        let slow = try makeFolderWithLogs()
        let other = try makeFolderWithLogs()
        let indexer = GatedHistoryIndexer(holding: slow.path)
        let store = HistoryStore(destinationRoot: slow.path, indexer: indexer)
        let stuck = Task { await store.loadEntries() }
        await waitUntil { indexer.started == [slow.path] }

        let moved = Task { await store.refresh(destinationRoot: other.path) }
        await waitUntil { !store.entries.isEmpty }
        XCTAssertEqual(store.entries.map(\.path), [other.path], "listed while the slow folder is still being read")
        await moved.value

        let back = Task { await store.refresh(destinationRoot: slow.path) }
        await waitUntil(timeout: 0.5) { store.lastRefreshError != nil }
        indexer.open()
        await stuck.value
        await back.value
        XCTAssertEqual(store.entries.map(\.path), [slow.path])
        XCTAssertNil(store.lastRefreshError)
    }

    private func makeFolderWithLogs() throws -> URL {
        let folder = FileManager.default.temporaryDirectory
            .appendingPathComponent("HistoryOverlap-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(
            at: folder.appendingPathComponent(".organize_logs"), withIntermediateDirectories: true
        )
        addTeardownBlock { try? FileManager.default.removeItem(at: folder) }
        return folder
    }

    private func waitUntil(timeout: TimeInterval = 10, _ condition: () -> Bool) async {
        let deadline = Date().addingTimeInterval(timeout)
        while !condition(), Date() < deadline {
            try? await Task.sleep(nanoseconds: 5_000_000)
        }
    }

    func testChangingArchiveClearsPreviousSnapshot() {
        let entry = RunHistoryEntry(kind: .runLog, title: "Old", path: "/old/log", createdAt: .now)
        let store = HistoryStore(entries: [entry], destinationRoot: "/old")
        store.setDestinationRoot("/new")
        XCTAssertTrue(store.entries.isEmpty)
        XCTAssertEqual(store.destinationRoot, "/new")
    }

    func testRefreshUsesIndexerResults() async {
        let entries = [
            RunHistoryEntry(
                kind: .queueDatabase,
                title: "Queue Database",
                path: "/tmp/run/.organize_cache.db",
                relativePath: ".organize_cache.db",
                fileSizeBytes: 4_096,
                createdAt: Date(timeIntervalSince1970: 30)
            ),
            RunHistoryEntry(
                kind: .auditReceipt,
                title: "Audit Receipt",
                path: "/tmp/run/.organize_logs/audit_receipt.json",
                relativePath: ".organize_logs/audit_receipt.json",
                fileSizeBytes: 512,
                createdAt: Date(timeIntervalSince1970: 20)
            ),
        ]
        let indexer = MockRunHistoryIndexer(result: .success(entries))

        let store = HistoryStore(indexer: indexer)
        await store.refresh(destinationRoot: "/tmp/run")

        XCTAssertEqual(store.entries, entries)
        XCTAssertEqual(store.destinationRoot, "/tmp/run")
        XCTAssertNil(store.lastRefreshError)
    }

    func testRemoveEntryTrashesFileAndRemovesFromList() throws {
        let tempDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("HistoryStoreTests-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let fileURL = tempDir.appendingPathComponent("audit_receipt.json")
        try Data("{}".utf8).write(to: fileURL)

        let entry = RunHistoryEntry(
            kind: .auditReceipt,
            title: "Audit Receipt",
            path: fileURL.path,
            relativePath: "audit_receipt.json",
            fileSizeBytes: 2,
            createdAt: .now
        )
        let store = HistoryStore(entries: [entry], trashItem: { url in
            try FileManager.default.removeItem(at: url)
        })
        store.remove(entry: entry)

        XCTAssertTrue(store.entries.isEmpty, "Entry should be removed from the in-memory list")
        XCTAssertFalse(FileManager.default.fileExists(atPath: fileURL.path),
                       "File should no longer exist at its original path after trashing")
    }

    func testRemoveNonexistentEntryIsIdempotent() {
        let entry = RunHistoryEntry(
            kind: .runLog, title: "Gone", path: "/nonexistent/file.log", createdAt: .now
        )
        let store = HistoryStore(entries: [entry])
        // Should not throw even if file doesn't exist.
        store.remove(entry: entry)
        XCTAssertTrue(store.entries.isEmpty)
    }

    func testRemoveEntryKeepsItemAndReportsFriendlyErrorWhenTrashFails() throws {
        let tempDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("HistoryStoreTests-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let fileURL = tempDir.appendingPathComponent("audit_receipt.json")
        try Data("{}".utf8).write(to: fileURL)
        let entry = RunHistoryEntry(
            kind: .auditReceipt,
            title: "Audit Receipt",
            path: fileURL.path,
            relativePath: "audit_receipt.json",
            fileSizeBytes: 2,
            createdAt: .now
        )
        let store = HistoryStore(
            entries: [entry],
            trashItem: { _ in throw TestFailure.expectedFailure("Trash is unavailable") }
        )

        store.remove(entry: entry)

        XCTAssertEqual(store.entries, [entry])
        XCTAssertTrue(FileManager.default.fileExists(atPath: fileURL.path))
        XCTAssertEqual(
            store.lastRefreshError,
            "Chronoframe could not move this history item to Trash. Open it in Finder and remove it manually. Details: Trash is unavailable"
        )
    }

    func testRemoveAllTrashesAllFilesAndClearsList() throws {
        let tempDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("HistoryStoreTests-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tempDir) }

        var entries: [RunHistoryEntry] = []
        for i in 1...3 {
            let url = tempDir.appendingPathComponent("file_\(i).json")
            try Data("{}".utf8).write(to: url)
            entries.append(RunHistoryEntry(kind: .auditReceipt, title: "Entry \(i)", path: url.path, createdAt: .now))
        }
        let store = HistoryStore(entries: entries, trashItem: { url in
            try FileManager.default.removeItem(at: url)
        })
        store.removeAll()

        XCTAssertTrue(store.entries.isEmpty, "All entries should be removed")
        for entry in entries {
            XCTAssertFalse(FileManager.default.fileExists(atPath: entry.path),
                           "File should no longer exist: \(entry.path)")
        }
    }

    /// A cleanup's restore record follows its receipt to the Trash, and stays
    /// when the receipt stays.
    func testRemovingACleanupTakesItsRestoreRecordWithIt() throws {
        let tempDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("HistoryStoreTests-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tempDir) }

        func cleanup(_ name: String) throws -> (receipt: URL, record: URL, entry: RunHistoryEntry) {
            let receipt = tempDir.appendingPathComponent("dedupe_audit_receipt_\(name).json")
            let record = tempDir.appendingPathComponent("dedupe_restore_record_dedupe_audit_receipt_\(name).json")
            try Data("{}".utf8).write(to: receipt)
            try Data("{}".utf8).write(to: record)
            return (receipt, record, RunHistoryEntry(
                kind: .dedupeAuditReceipt, title: name, path: receipt.path, createdAt: .now
            ))
        }
        func exists(_ url: URL) -> Bool { FileManager.default.fileExists(atPath: url.path) }

        let one = try cleanup("one")
        let stuck = try cleanup("stuck")
        let all = try cleanup("all")
        var trashed: [String] = []
        let store = HistoryStore(entries: [one.entry, stuck.entry, all.entry], trashItem: { url in
            if url.lastPathComponent == stuck.receipt.lastPathComponent {
                throw TestFailure.expectedFailure("Trash is unavailable")
            }
            trashed.append(url.lastPathComponent)
            try FileManager.default.removeItem(at: url)
        })

        store.remove(entry: one.entry)
        XCTAssertEqual(trashed, [one.receipt, one.record].map(\.lastPathComponent), "Receipt first")

        store.remove(entry: stuck.entry)
        XCTAssertTrue(exists(stuck.record), "Its receipt is still there")

        store.removeAll()
        XCTAssertFalse(exists(all.receipt))
        XCTAssertFalse(exists(all.record))
        XCTAssertTrue(exists(stuck.receipt))
        XCTAssertTrue(exists(stuck.record))
    }

    func testRemoveAllKeepsFailedItemsAndReportsCount() throws {
        let tempDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("HistoryStoreTests-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let failedURL = tempDir.appendingPathComponent("failed.json")
        let removedURL = tempDir.appendingPathComponent("removed.json")
        try Data("{}".utf8).write(to: failedURL)
        try Data("{}".utf8).write(to: removedURL)

        let failedEntry = RunHistoryEntry(kind: .auditReceipt, title: "Failed", path: failedURL.path, createdAt: .now)
        let removedEntry = RunHistoryEntry(kind: .auditReceipt, title: "Removed", path: removedURL.path, createdAt: .now)
        let store = HistoryStore(
            entries: [failedEntry, removedEntry],
            trashItem: { url in
                if url.lastPathComponent == failedURL.lastPathComponent {
                    throw TestFailure.expectedFailure("Trash is unavailable")
                }
                try FileManager.default.removeItem(at: url)
            }
        )

        store.removeAll()

        XCTAssertEqual(store.entries, [failedEntry])
        XCTAssertTrue(FileManager.default.fileExists(atPath: failedURL.path))
        XCTAssertFalse(FileManager.default.fileExists(atPath: removedURL.path))
        XCTAssertEqual(
            store.lastRefreshError,
            "Chronoframe could not move 1 history item to Trash. Open the destination in Finder and remove them manually."
        )
    }

    /// Phase 1 finding #4 regression: `refresh("")` (called on
    /// profile-clear and similar setup-clearing flows) must NOT wipe a
    /// previously-loaded valid `destinationRoot`. Downstream callers
    /// (revert, transferred-sources log) treat
    /// `historyStore.destinationRoot` as the implicit "where receipts
    /// live" handle and break when it's silently zeroed.
    func testRefreshDoesNotWipePreviouslyLoadedDestinationRootForEmptyInput() async {
        let indexer = MockRunHistoryIndexer(result: .success([
            RunHistoryEntry(kind: .runLog, title: "Run Log", path: "/tmp/run.log", createdAt: .distantPast)
        ]))
        let store = HistoryStore(indexer: indexer)
        await store.refresh(destinationRoot: "/Volumes/Archive")
        XCTAssertEqual(store.destinationRoot, "/Volumes/Archive")

        // Both empty and whitespace-only inputs must be no-ops.
        await store.refresh(destinationRoot: "")
        XCTAssertEqual(store.destinationRoot, "/Volumes/Archive")
        await store.refresh(destinationRoot: "   ")
        XCTAssertEqual(store.destinationRoot, "/Volumes/Archive")
    }

    func testRefreshRecordsIndexerFailures() async {
        let indexer = MockRunHistoryIndexer(result: .failure(MockRunHistoryIndexer.Error.sample))
        let store = HistoryStore(
            entries: [
                RunHistoryEntry(kind: .runLog, title: "Run Log", path: "/tmp/old.log", createdAt: .distantPast)
            ],
            indexer: indexer
        )

        await store.refresh(destinationRoot: "/tmp/run")

        XCTAssertEqual(store.entries, [])
        XCTAssertEqual(store.destinationRoot, "/tmp/run")
        XCTAssertEqual(
            store.lastRefreshError,
            "Chronoframe could not refresh History. Check that the destination drive is connected, then try again. Details: History index failed"
        )
    }

    // CF-37: History mutations must acquire and close destination security scope.
    func testHistoryMutationsAcquireAndCloseDestinationSecurityScope() throws {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("HistoryScope-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }

        let fileA = root.appendingPathComponent("a.json")
        let fileB = root.appendingPathComponent("b.json")
        try Data("{}".utf8).write(to: fileA)
        try Data("{}".utf8).write(to: fileB)

        let entryA = RunHistoryEntry(kind: .auditReceipt, title: "A", path: fileA.path, createdAt: Date())
        let entryB = RunHistoryEntry(kind: .auditReceipt, title: "B", path: fileB.path, createdAt: Date())

        var requestedRoots: [String] = []
        var openScopeCount = 0
        var scopeOpenDuringTrash = false

        let store = HistoryStore(
            entries: [entryA, entryB],
            destinationRoot: root.path,
            trashItem: { url in
                scopeOpenDuringTrash = openScopeCount > 0
                try FileManager.default.removeItem(at: url)
            }
        )
        store.setDestinationScopeProvider { dest in
            requestedRoots.append(dest)
            openScopeCount += 1
            return SecurityScopedFolderAccess(onClose: { _ in
                openScopeCount -= 1
            })
        }

        // 1. remove(entry:)
        store.remove(entry: entryA)
        XCTAssertTrue(scopeOpenDuringTrash, "remove(entry:) must hold destination security scope while trashing")
        XCTAssertEqual(requestedRoots, [root.path])
        XCTAssertEqual(openScopeCount, 0)

        // 2. removeAll()
        scopeOpenDuringTrash = false
        store.removeAll()
        XCTAssertTrue(scopeOpenDuringTrash, "removeAll() must hold destination security scope while trashing")
        XCTAssertEqual(requestedRoots, [root.path, root.path])
        XCTAssertEqual(openScopeCount, 0)

        // 3. removeTransferredSource(_:)
        let now = Date()
        let record = TransferredSourceRecord(
            sourcePath: "/tmp/card",
            firstTransferredAt: now,
            lastTransferredAt: now,
            runCount: 1,
            lastCopiedCount: 5,
            totalCopiedCount: 5
        )
        store.removeTransferredSource(record)
        XCTAssertEqual(requestedRoots, [root.path, root.path, root.path])
        XCTAssertEqual(openScopeCount, 0)

        // 4. recordSuccessfulTransfer(_:)
        store.recordSuccessfulTransfer(sourcePath: "/tmp/card", destinationRoot: root.path, copiedCount: 2)
        XCTAssertEqual(requestedRoots, [root.path, root.path, root.path, root.path])
        XCTAssertEqual(openScopeCount, 0)
    }

    // CF-37 negative: empty destinationRoot does not request scope, and a failing
    // trashItem still closes the acquired security scope cleanly.
    func testHistoryMutationScopeClosedOnTrashErrorAndSkippedForEmptyRoot() throws {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("HistoryScopeNeg-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }

        let file = root.appendingPathComponent("locked.json")
        try Data("{}".utf8).write(to: file)
        let entry = RunHistoryEntry(kind: .auditReceipt, title: "Locked", path: file.path, createdAt: Date())

        var requestedRoots: [String] = []
        var openScopeCount = 0
        struct TrashError: Error {}

        let failingStore = HistoryStore(
            entries: [entry],
            destinationRoot: root.path,
            trashItem: { _ in throw TrashError() }
        )
        failingStore.setDestinationScopeProvider { dest in
            requestedRoots.append(dest)
            openScopeCount += 1
            return SecurityScopedFolderAccess(onClose: { _ in openScopeCount -= 1 })
        }
        failingStore.remove(entry: entry)
        XCTAssertEqual(requestedRoots, [root.path])
        XCTAssertEqual(openScopeCount, 0, "Security scope must close even when trashItem throws")
        XCTAssertNotNil(failingStore.lastRefreshError)

        // Empty destinationRoot must not invoke destinationScopeProvider.
        var emptyRequests = 0
        let emptyStore = HistoryStore(entries: [], destinationRoot: "")
        emptyStore.setDestinationScopeProvider { _ in
            emptyRequests += 1
            return SecurityScopedFolderAccess()
        }
        let now = Date()
        emptyStore.removeAll()
        emptyStore.removeTransferredSource(
            TransferredSourceRecord(
                sourcePath: "/tmp/card",
                firstTransferredAt: now,
                lastTransferredAt: now,
                runCount: 1,
                lastCopiedCount: 1,
                totalCopiedCount: 1
            )
        )
        XCTAssertEqual(emptyRequests, 0)
    }
}

private final class RetryingHistoryIndexer: RunHistoryIndexing, @unchecked Sendable {
    private let lock = NSLock()
    private var attempts = 0
    let entries: [RunHistoryEntry]
    init(entries: [RunHistoryEntry]) { self.entries = entries }
    func index(destinationRoot: String) throws -> [RunHistoryEntry] {
        lock.lock()
        defer { lock.unlock() }
        attempts += 1
        if attempts == 1 { throw NSError(domain: NSPOSIXErrorDomain, code: Int(EACCES)) }
        return entries
    }
}

/// Holds a read of one folder (or of any) until it is opened, and lists the folder itself.
private final class GatedHistoryIndexer: RunHistoryIndexing, @unchecked Sendable {
    private let condition = NSCondition()
    private let heldRoot: String?
    private var isOpen = false
    private var roots: [String] = []

    init(holding heldRoot: String? = nil) { self.heldRoot = heldRoot }

    var started: [String] {
        condition.lock()
        defer { condition.unlock() }
        return roots
    }

    func open() {
        condition.lock()
        isOpen = true
        condition.broadcast()
        condition.unlock()
    }

    func index(destinationRoot: String) throws -> [RunHistoryEntry] {
        condition.lock()
        defer { condition.unlock() }
        roots.append(destinationRoot)
        // Bounded, so a failed test cannot hang the run.
        let deadline = Date().addingTimeInterval(20)
        while !isOpen, heldRoot == nil || heldRoot == destinationRoot, condition.wait(until: deadline) {}
        return [RunHistoryEntry(kind: .runLog, title: "Run Log", path: destinationRoot, createdAt: .now)]
    }
}

private struct MockRunHistoryIndexer: RunHistoryIndexing, @unchecked Sendable {
    enum Error: LocalizedError {
        case sample

        var errorDescription: String? {
            "History index failed"
        }
    }

    let result: Result<[RunHistoryEntry], Swift.Error>

    func index(destinationRoot: String) throws -> [RunHistoryEntry] {
        try result.get()
    }
}

/// Holds its first scan until `release()`, the way a slow drive would.
private final class HeldHistoryIndexer: RunHistoryIndexing, @unchecked Sendable {
    private let entries: [RunHistoryEntry]
    private let gate = DispatchSemaphore(value: 0)
    private let lock = NSLock()
    private var scans = 0

    init(entries: [RunHistoryEntry]) { self.entries = entries }

    var scanCount: Int { lock.withLock { scans } }
    var hasStarted: Bool { scanCount > 0 }
    func release() { gate.signal() }

    func index(destinationRoot: String) throws -> [RunHistoryEntry] {
        let isFirst = lock.withLock { scans += 1; return scans == 1 }
        if isFirst { gate.wait() }
        return entries
    }
}
