import Foundation
import XCTest
@testable import ChronoframeAppCore

final class RunHistoryIndexerTests: XCTestCase {
    private var temporaryDirectoryURL: URL!

    override func setUpWithError() throws {
        try super.setUpWithError()
        temporaryDirectoryURL = FileManager.default.temporaryDirectory
            .appendingPathComponent("ChronoframeRunHistoryIndexerTests-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: temporaryDirectoryURL, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws {
        if let temporaryDirectoryURL {
            try? FileManager.default.removeItem(at: temporaryDirectoryURL)
        }
        temporaryDirectoryURL = nil
        try super.tearDownWithError()
    }

    func testIndexDiscoversQueueDatabaseAndStructuredArtifacts() throws {
        let logFile = temporaryDirectoryURL.appendingPathComponent(".organize_log.txt")
        let queueDatabase = temporaryDirectoryURL.appendingPathComponent(".organize_cache.db")
        let logsDirectory = temporaryDirectoryURL.appendingPathComponent(".organize_logs", isDirectory: true)
        try FileManager.default.createDirectory(at: logsDirectory, withIntermediateDirectories: true)

        let report = logsDirectory.appendingPathComponent("dry_run_report_20260413_120000.csv")
        let receipt = logsDirectory.appendingPathComponent("audit_receipt_20260413_121500.json")
        let stats = logsDirectory.appendingPathComponent("hash_stats.csv")
        let summary = logsDirectory.appendingPathComponent("queue_summary.json")
        let ignored = logsDirectory.appendingPathComponent("preview.txt")

        try "run log".write(to: logFile, atomically: true, encoding: .utf8)
        try "sqlite".write(to: queueDatabase, atomically: true, encoding: .utf8)
        try "report".write(to: report, atomically: true, encoding: .utf8)
        try "{}".write(to: receipt, atomically: true, encoding: .utf8)
        try "bytes".write(to: stats, atomically: true, encoding: .utf8)
        try "{\"status\": \"ok\"}".write(to: summary, atomically: true, encoding: .utf8)
        try "skip".write(to: ignored, atomically: true, encoding: .utf8)

        try setModificationDate(Date(timeIntervalSince1970: 10), for: logFile)
        try setModificationDate(Date(timeIntervalSince1970: 20), for: queueDatabase)
        try setModificationDate(Date(timeIntervalSince1970: 30), for: report)
        try setModificationDate(Date(timeIntervalSince1970: 40), for: receipt)
        try setModificationDate(Date(timeIntervalSince1970: 50), for: stats)
        try setModificationDate(Date(timeIntervalSince1970: 60), for: summary)

        let indexer = RunHistoryIndexer()
        let entries = try indexer.index(destinationRoot: temporaryDirectoryURL.path)

        XCTAssertEqual(entries.map(\.kind), [
            .auditReceipt,
            .dryRunReport,
            .jsonArtifact,
            .csvArtifact,
            .queueDatabase,
            .runLog,
        ])

        XCTAssertEqual(entries.map(\.relativePath), [
            ".organize_logs/audit_receipt_20260413_121500.json",
            ".organize_logs/dry_run_report_20260413_120000.csv",
            ".organize_logs/queue_summary.json",
            ".organize_logs/hash_stats.csv",
            ".organize_cache.db",
            ".organize_log.txt",
        ])

        XCTAssertEqual(entries.first?.title, "Audit Receipt")
        XCTAssertEqual(entries[1].title, "Dry Run Report")
        XCTAssertEqual(entries[4].title, "Queue Database")
        XCTAssertEqual(entries[2].fileSizeBytes, 16)
        XCTAssertEqual(entries.last?.fileSizeBytes, 7)
    }

    func testIndexReturnsEmptyEntriesForBlankDestination() throws {
        let indexer = RunHistoryIndexer()

        XCTAssertEqual(try indexer.index(destinationRoot: ""), [])
        XCTAssertEqual(try indexer.index(destinationRoot: "   "), [])
    }

    func testIndexClassifiesDedupeAuditReceipt() throws {
        let logsDirectory = temporaryDirectoryURL.appendingPathComponent(".organize_logs", isDirectory: true)
        try FileManager.default.createDirectory(at: logsDirectory, withIntermediateDirectories: true)

        let receipt = logsDirectory.appendingPathComponent("dedupe_audit_receipt_20260420_140000.json")
        try "{}".write(to: receipt, atomically: true, encoding: .utf8)
        try setModificationDate(Date(timeIntervalSince1970: 100), for: receipt)

        let indexer = RunHistoryIndexer()
        let entries = try indexer.index(destinationRoot: temporaryDirectoryURL.path)

        let dedupeEntries = entries.filter { $0.kind == .dedupeAuditReceipt }
        XCTAssertEqual(dedupeEntries.count, 1)
        XCTAssertEqual(dedupeEntries.first?.title, "Dedupe Receipt")
        XCTAssertEqual(dedupeEntries.first?.relativePath, ".organize_logs/dedupe_audit_receipt_20260420_140000.json")
    }

    func testIndexerClassifiesRunOutcomeRecords() throws {
        let logsDirectory = temporaryDirectoryURL.appendingPathComponent(".organize_logs", isDirectory: true)
        try FileManager.default.createDirectory(at: logsDirectory, withIntermediateDirectories: true)

        let record = logsDirectory.appendingPathComponent("run_outcome_20260413_121500_ABC.json")
        let other = logsDirectory.appendingPathComponent("queue_summary.json")
        try "{}".write(to: record, atomically: true, encoding: .utf8)
        try "{}".write(to: other, atomically: true, encoding: .utf8)
        try setModificationDate(Date(timeIntervalSince1970: 1), for: record)
        try setModificationDate(Date(timeIntervalSince1970: 2), for: other)

        let losAngeles = try XCTUnwrap(TimeZone(identifier: "America/Los_Angeles"))
        let indexer = RunHistoryIndexer(artifactTimestampTimeZone: losAngeles)
        let entries = try indexer.index(destinationRoot: temporaryDirectoryURL.path)

        let outcomeEntries = entries.filter { $0.kind == .runOutcome }
        XCTAssertEqual(outcomeEntries.count, 1)
        let entry = try XCTUnwrap(outcomeEntries.first)
        XCTAssertEqual(entry.title, "Copy Summary")
        XCTAssertEqual(entry.relativePath, ".organize_logs/run_outcome_20260413_121500_ABC.json")
        XCTAssertEqual(RunHistoryEntryKind.runOutcome.systemImage, "list.bullet.rectangle")
        XCTAssertEqual(entries.filter { $0.kind == .jsonArtifact }.map(\.relativePath), [".organize_logs/queue_summary.json"])

        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = losAngeles
        let components = calendar.dateComponents([.year, .month, .day, .hour, .minute, .second], from: entry.createdAt)
        XCTAssertEqual([components.year, components.month, components.day], [2026, 4, 13])
        XCTAssertEqual([components.hour, components.minute, components.second], [12, 15, 0])
    }

    func testFilenameTimestampsAreParsedInArtifactTimezone() throws {
        let logsDirectory = temporaryDirectoryURL.appendingPathComponent(".organize_logs", isDirectory: true)
        try FileManager.default.createDirectory(at: logsDirectory, withIntermediateDirectories: true)

        let receipt = logsDirectory.appendingPathComponent("audit_receipt_20260524_234106_ABC.json")
        try "{}".write(to: receipt, atomically: true, encoding: .utf8)
        try setModificationDate(Date(timeIntervalSince1970: 1), for: receipt)

        let losAngeles = try XCTUnwrap(TimeZone(identifier: "America/Los_Angeles"))
        let indexer = RunHistoryIndexer(artifactTimestampTimeZone: losAngeles)
        let entry = try XCTUnwrap(try indexer.index(destinationRoot: temporaryDirectoryURL.path).first)

        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = losAngeles
        let components = calendar.dateComponents([.year, .month, .day, .hour, .minute, .second], from: entry.createdAt)
        XCTAssertEqual(components.year, 2026)
        XCTAssertEqual(components.month, 5)
        XCTAssertEqual(components.day, 24)
        XCTAssertEqual(components.hour, 23)
        XCTAssertEqual(components.minute, 41)
        XCTAssertEqual(components.second, 6)
    }

    func testDedupeAndReorganizeReceiptTimestampsAreParsedAsUTC() throws {
        let logsDirectory = temporaryDirectoryURL.appendingPathComponent(".organize_logs", isDirectory: true)
        try FileManager.default.createDirectory(at: logsDirectory, withIntermediateDirectories: true)

        let dedupeReceipt = logsDirectory.appendingPathComponent("dedupe_audit_receipt_20260525_070101_FA24.json")
        let reorganizeReceipt = logsDirectory.appendingPathComponent("reorganize_audit_receipt_20260525_070203_ABCD.json")
        try "{}".write(to: dedupeReceipt, atomically: true, encoding: .utf8)
        try "{}".write(to: reorganizeReceipt, atomically: true, encoding: .utf8)
        try setModificationDate(Date(timeIntervalSince1970: 1), for: dedupeReceipt)
        try setModificationDate(Date(timeIntervalSince1970: 2), for: reorganizeReceipt)

        let losAngeles = try XCTUnwrap(TimeZone(identifier: "America/Los_Angeles"))
        let indexer = RunHistoryIndexer(artifactTimestampTimeZone: losAngeles)
        let entries = try indexer.index(destinationRoot: temporaryDirectoryURL.path)

        let dedupeEntry = try XCTUnwrap(entries.first { $0.kind == .dedupeAuditReceipt })
        let reorganizeEntry = try XCTUnwrap(entries.first { $0.kind == .reorganizeAuditReceipt })

        var utcCalendar = Calendar(identifier: .gregorian)
        utcCalendar.timeZone = TimeZone(secondsFromGMT: 0)!

        let dedupeComponents = utcCalendar.dateComponents([.year, .month, .day, .hour, .minute, .second], from: dedupeEntry.createdAt)
        XCTAssertEqual(dedupeComponents.year, 2026)
        XCTAssertEqual(dedupeComponents.month, 5)
        XCTAssertEqual(dedupeComponents.day, 25)
        XCTAssertEqual(dedupeComponents.hour, 7)
        XCTAssertEqual(dedupeComponents.minute, 1)
        XCTAssertEqual(dedupeComponents.second, 1)

        let reorgComponents = utcCalendar.dateComponents([.year, .month, .day, .hour, .minute, .second], from: reorganizeEntry.createdAt)
        XCTAssertEqual(reorgComponents.year, 2026)
        XCTAssertEqual(reorgComponents.month, 5)
        XCTAssertEqual(reorgComponents.day, 25)
        XCTAssertEqual(reorgComponents.hour, 7)
        XCTAssertEqual(reorgComponents.minute, 2)
        XCTAssertEqual(reorgComponents.second, 3)
    }

    func testIndexSkipsNonRegularArtifactsAndFallsBackForMalformedReceiptTimestamps() throws {
        let logsDirectory = temporaryDirectoryURL.appendingPathComponent(".organize_logs", isDirectory: true)
        try FileManager.default.createDirectory(at: logsDirectory, withIntermediateDirectories: true)

        let malformedReceipt = logsDirectory.appendingPathComponent("audit_receipt_not-a-date.json")
        let tooShortReceipt = logsDirectory.appendingPathComponent("audit_receipt_short.json")
        let symlinkArtifact = logsDirectory.appendingPathComponent("dry_run_report_20260525_070000.csv")
        let directoryArtifact = logsDirectory.appendingPathComponent("queue_summary.json", isDirectory: true)
        let symlinkTarget = temporaryDirectoryURL.appendingPathComponent("target.csv")
        let fallbackDate = Date(timeIntervalSince1970: 42)

        try "{}".write(to: malformedReceipt, atomically: true, encoding: .utf8)
        try "{}".write(to: tooShortReceipt, atomically: true, encoding: .utf8)
        try "target".write(to: symlinkTarget, atomically: true, encoding: .utf8)
        try FileManager.default.createSymbolicLink(at: symlinkArtifact, withDestinationURL: symlinkTarget)
        try FileManager.default.createDirectory(at: directoryArtifact, withIntermediateDirectories: true)
        try setModificationDate(fallbackDate, for: malformedReceipt)
        try setModificationDate(Date(timeIntervalSince1970: 41), for: tooShortReceipt)

        let entries = try RunHistoryIndexer().index(destinationRoot: temporaryDirectoryURL.path)

        XCTAssertEqual(entries.map(\.relativePath), [
            ".organize_logs/audit_receipt_not-a-date.json",
            ".organize_logs/audit_receipt_short.json",
        ])
        XCTAssertEqual(entries.map(\.kind), [.auditReceipt, .auditReceipt])
        XCTAssertEqual(entries.first?.createdAt, fallbackDate)
    }

    private func setModificationDate(_ date: Date, for url: URL) throws {
        try FileManager.default.setAttributes([.modificationDate: date], ofItemAtPath: url.path)
    }
}
