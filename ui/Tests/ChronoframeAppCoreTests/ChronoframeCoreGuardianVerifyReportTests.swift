import Foundation
import XCTest
@testable import ChronoframeCore

final class ChronoframeCoreGuardianVerifyReportTests: XCTestCase {
    private let t0 = Date(timeIntervalSince1970: 1_600_000_000)
    private let t1 = Date(timeIntervalSince1970: 1_600_086_400)
    private let t2 = Date(timeIntervalSince1970: 1_600_172_800)
    private let verifiedAt = Date(timeIntervalSince1970: 1_599_000_000)

    // MARK: - Helpers

    private func entry(
        _ path: String,
        _ trustState: GuardianTrustState,
        lastVerifiedAt: Date? = nil
    ) -> GuardianManifestEntry {
        GuardianManifestEntry(
            relativePath: path,
            size: 10,
            modificationTime: 100,
            digest: "d1",
            trustState: trustState,
            provenance: trustState == .trusted ? .userAccepted : nil,
            firstObservedAt: t0,
            lastVerifiedAt: lastVerifiedAt
        )
    }

    private func finding(
        _ path: String,
        _ status: GuardianIntegrityStatus,
        _ trustState: GuardianTrustState = .changedPendingReview
    ) -> GuardianIntegrityFinding {
        GuardianIntegrityFinding(
            relativePath: path,
            status: status,
            trustState: trustState,
            expectedIdentity: FileIdentity(size: 10, digest: "d1"),
            observedIdentity: status == .missing ? nil : FileIdentity(size: 10, digest: "d2"),
            observedModificationTime: 100
        )
    }

    private func report(
        _ findings: [GuardianIntegrityFinding],
        partial: Bool = false,
        generatedAt: Date? = nil
    ) -> GuardianIntegrityReport {
        GuardianIntegrityReport(
            generatedAt: generatedAt ?? t1,
            libraryRoot: "/library",
            findings: findings,
            partialScan: partial
        )
    }

    private func pending(_ paths: String...) -> [String: GuardianManifestEntry] {
        Dictionary(uniqueKeysWithValues: paths.map { ($0, entry($0, .changedPendingReview, lastVerifiedAt: verifiedAt)) })
    }

    private func change(
        _ path: String,
        _ status: GuardianIntegrityStatus,
        first: Date,
        seen: Date
    ) -> GuardianVerifyChange {
        GuardianVerifyChange(relativePath: path, status: status, firstFoundAt: first, lastSeenAt: seen)
    }

    private func row(
        _ path: String,
        _ kind: GuardianVerifyRowKind,
        _ status: GuardianIntegrityStatus,
        lastVerifiedAt: Date? = nil,
        foundAt: Date? = nil
    ) -> GuardianVerifyRow {
        GuardianVerifyRow(
            relativePath: path,
            kind: kind,
            status: status,
            lastVerifiedAt: lastVerifiedAt,
            foundAt: foundAt
        )
    }

    // MARK: - Change log

    func testFirstFoundDateIsSetOnFirstDetection() {
        let log = GuardianVerifyChangeLog().updated(
            report: report([finding("a.jpg", .corrupt), finding("b.jpg", .missing)]),
            manifest: pending("a.jpg", "b.jpg"),
            now: t1
        )

        XCTAssertEqual(log.version, GuardianVerifyChangeLog.currentVersion)
        XCTAssertEqual(
            log.changes["a.jpg"],
            GuardianVerifyChange(relativePath: "a.jpg", status: .corrupt, firstFoundAt: t1, lastSeenAt: t1)
        )
        XCTAssertEqual(
            log.changes["b.jpg"],
            GuardianVerifyChange(relativePath: "b.jpg", status: .missing, firstFoundAt: t1, lastSeenAt: t1)
        )
    }

    func testFirstFoundDateSurvivesLaterChecks() {
        let manifest = pending("a.jpg")
        let first = GuardianVerifyChangeLog().updated(
            report: report([finding("a.jpg", .modified)]),
            manifest: manifest,
            now: t0
        )
        let second = first.updated(
            report: report([finding("a.jpg", .modified)]),
            manifest: manifest,
            now: t2
        )

        XCTAssertEqual(second.changes["a.jpg"]?.firstFoundAt, t0)
        XCTAssertEqual(second.changes["a.jpg"]?.lastSeenAt, t2)
        XCTAssertEqual(second.changes["a.jpg"]?.status, .modified)
    }

    func testFirstFoundDateSurvivesStatusFlipBetweenChangedAndMissing() {
        let manifest = pending("a.jpg")
        let corrupt = GuardianVerifyChangeLog().updated(
            report: report([finding("a.jpg", .corrupt)]),
            manifest: manifest,
            now: t0
        )
        let missing = corrupt.updated(
            report: report([finding("a.jpg", .missing)]),
            manifest: manifest,
            now: t1
        )
        let modified = missing.updated(
            report: report([finding("a.jpg", .modified)]),
            manifest: manifest,
            now: t2
        )

        XCTAssertEqual(missing.changes["a.jpg"]?.status, .missing)
        XCTAssertEqual(missing.changes["a.jpg"]?.firstFoundAt, t0)
        XCTAssertEqual(modified.changes["a.jpg"]?.status, .modified)
        XCTAssertEqual(modified.changes["a.jpg"]?.firstFoundAt, t0)
        XCTAssertEqual(modified.changes["a.jpg"]?.lastSeenAt, t2)
    }

    func testRecordRemovedWhenBytesMatchAgain() {
        let start = GuardianVerifyChangeLog(changes: [
            "a.jpg": change("a.jpg", .corrupt, first: t0, seen: t0),
            "b.jpg": change("b.jpg", .missing, first: t0, seen: t0),
        ])

        let log = start.updated(
            report: report([finding("a.jpg", .verified)]),
            manifest: pending("a.jpg", "b.jpg"),
            now: t1
        )

        XCTAssertNil(log.changes["a.jpg"])
        // b.jpg is not in the report, so its record stays.
        XCTAssertEqual(log.changes["b.jpg"], start.changes["b.jpg"])
    }

    func testRecordRemovedWhenEntryAcceptedOrRetired() {
        let start = GuardianVerifyChangeLog(changes: [
            "accepted.jpg": change("accepted.jpg", .modified, first: t0, seen: t0),
            "retired.jpg": change("retired.jpg", .missing, first: t0, seen: t0),
            "gone.jpg": change("gone.jpg", .corrupt, first: t0, seen: t0),
            "held.jpg": change("held.jpg", .corrupt, first: t0, seen: t0),
        ])
        var manifest = pending("held.jpg")
        manifest["accepted.jpg"] = entry("accepted.jpg", .trusted, lastVerifiedAt: t1)
        manifest["retired.jpg"] = entry("retired.jpg", .retired)

        // Findings are ambiguous or absent, so only the manifest decides.
        let log = start.updated(
            report: report([finding("accepted.jpg", .dataless, .trusted)]),
            manifest: manifest,
            now: t1
        )

        XCTAssertNil(log.changes["accepted.jpg"])
        XCTAssertNil(log.changes["retired.jpg"])
        XCTAssertNil(log.changes["gone.jpg"])
        XCTAssertEqual(log.changes["held.jpg"], start.changes["held.jpg"])
    }

    func testRecordKeptWhenPathNotInPartialReport() {
        let start = GuardianVerifyChangeLog(changes: [
            "unreached.jpg": change("unreached.jpg", .corrupt, first: t0, seen: t0),
            "unreadable.jpg": change("unreadable.jpg", .modified, first: t0, seen: t0),
            "dataless.jpg": change("dataless.jpg", .missing, first: t0, seen: t0),
            "moving.jpg": change("moving.jpg", .corrupt, first: t0, seen: t0),
        ])
        let manifest = pending("unreached.jpg", "unreadable.jpg", "dataless.jpg", "moving.jpg")

        let log = start.updated(
            report: report(
                [
                    finding("unreadable.jpg", .unreadable),
                    finding("dataless.jpg", .dataless),
                    finding("moving.jpg", .changedDuringScan),
                ],
                partial: true
            ),
            manifest: manifest,
            now: t2
        )

        XCTAssertEqual(log, start)
    }

    func testUnprotectedChangesAreNotRecorded() {
        let log = GuardianVerifyChangeLog().updated(
            report: report([
                finding("fresh.jpg", .new, .unprotected),
                finding("odd.jpg", .modified, .unprotected),
                finding("vanished.jpg", .missing, .unprotected),
            ]),
            manifest: [
                "fresh.jpg": entry("fresh.jpg", .unprotected),
                "odd.jpg": entry("odd.jpg", .unprotected),
                "vanished.jpg": entry("vanished.jpg", .unprotected),
            ],
            now: t1
        )

        XCTAssertTrue(log.changes.isEmpty)
    }

    func testChangeLogRoundTripsAndRejectsNothingUnknown() throws {
        let original = GuardianVerifyChangeLog(changes: [
            "a.jpg": change("a.jpg", .corrupt, first: t0, seen: t1),
            "b/c.jpg": change("b/c.jpg", .missing, first: t1, seen: t2),
        ])
        let data = try JSONEncoder().encode(original)
        XCTAssertEqual(try JSONDecoder().decode(GuardianVerifyChangeLog.self, from: data), original)

        // A later version may add keys at every level; they must not fail the decode.
        var object = try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [String: Any])
        object["futureField"] = "ignored"
        var changes = try XCTUnwrap(object["changes"] as? [String: Any])
        var a = try XCTUnwrap(changes["a.jpg"] as? [String: Any])
        a["futureField"] = 7
        changes["a.jpg"] = a
        object["changes"] = changes
        let extended = try JSONSerialization.data(withJSONObject: object)

        XCTAssertEqual(try JSONDecoder().decode(GuardianVerifyChangeLog.self, from: extended), original)
    }

    func testRemovingDropsOnlyNamedPaths() {
        let start = GuardianVerifyChangeLog(changes: [
            "a.jpg": change("a.jpg", .corrupt, first: t0, seen: t0),
            "b.jpg": change("b.jpg", .missing, first: t0, seen: t0),
        ])

        let log = start.removing(["a.jpg", "unknown.jpg"])

        XCTAssertNil(log.changes["a.jpg"])
        XCTAssertEqual(log.changes["b.jpg"], start.changes["b.jpg"])
        XCTAssertEqual(log.version, start.version)
    }

    // MARK: - Report builder

    func testBuilderMapsKindsAndCounts() {
        let built = GuardianVerifyReportBuilder.build(
            report: report(
                [
                    finding("ok.jpg", .verified, .trusted),
                    finding("ok2.jpg", .verified, .trusted),
                    finding("rot.jpg", .corrupt),
                    finding("edit.jpg", .modified),
                    finding("gone.jpg", .missing),
                    finding("cloud.jpg", .dataless, .trusted),
                    finding("bad.jpg", .unreadable, .trusted),
                    finding("moving.jpg", .changedDuringScan, .trusted),
                    finding("fresh.jpg", .new, .unprotected),
                ],
                generatedAt: t2
            ),
            manifest: [:],
            changeLog: GuardianVerifyChangeLog()
        )

        let kinds = Dictionary(uniqueKeysWithValues: built.rows.map { ($0.relativePath, $0.kind) })
        XCTAssertEqual(kinds["rot.jpg"], .changed)
        XCTAssertEqual(kinds["edit.jpg"], .changed)
        XCTAssertEqual(kinds["gone.jpg"], .missing)
        XCTAssertEqual(kinds["cloud.jpg"], .couldNotCheck)
        XCTAssertEqual(kinds["bad.jpg"], .couldNotCheck)
        XCTAssertEqual(kinds["moving.jpg"], .couldNotCheck)
        XCTAssertEqual(kinds["fresh.jpg"], .notTracked)
        XCTAssertNil(kinds["ok.jpg"])
        XCTAssertEqual(built.rows.count, 7)

        let statuses = Dictionary(uniqueKeysWithValues: built.rows.map { ($0.relativePath, $0.status) })
        XCTAssertEqual(statuses["rot.jpg"], .corrupt)
        XCTAssertEqual(statuses["edit.jpg"], .modified)

        XCTAssertEqual(
            built.summary,
            GuardianVerifySummary(
                checkedAt: t2,
                unchanged: 2,
                changed: 2,
                missing: 1,
                couldNotCheck: 3,
                notTracked: 1,
                isComplete: true
            )
        )
    }

    func testUntrackedFileThatDisappearsIsNotReportedMissing() {
        let built = GuardianVerifyReportBuilder.build(
            report: report([
                finding("vanished.jpg", .missing, .unprotected),
                finding("gone.jpg", .missing),
            ]),
            manifest: [:],
            changeLog: GuardianVerifyChangeLog()
        )

        XCTAssertEqual(built.rows.map(\.relativePath), ["gone.jpg"])
        XCTAssertEqual(built.summary.missing, 1)
        XCTAssertEqual(built.summary.changed, 0)
        XCTAssertEqual(built.summary.couldNotCheck, 0)
        XCTAssertEqual(built.summary.notTracked, 0)
        XCTAssertEqual(built.summary.unchanged, 0)

        let onlyUntracked = GuardianVerifyReportBuilder.build(
            report: report([finding("vanished.jpg", .missing, .unprotected)]),
            manifest: [:],
            changeLog: GuardianVerifyChangeLog()
        )
        XCTAssertTrue(onlyUntracked.rows.isEmpty)
        XCTAssertEqual(onlyUntracked.summary.missing, 0)
    }

    func testBuilderOrdersRowsByKindThenPath() {
        let built = GuardianVerifyReportBuilder.build(
            report: report(
                [
                    finding("z-new.jpg", .new, .unprotected),
                    finding("b-new.jpg", .new, .unprotected),
                    finding("z-cloud.jpg", .dataless, .trusted),
                    finding("a-cloud.jpg", .unreadable, .trusted),
                    finding("z-gone.jpg", .missing),
                    finding("a-gone.jpg", .missing),
                    finding("z-rot.jpg", .corrupt),
                    finding("m-edit.jpg", .modified),
                    finding("a-rot.jpg", .corrupt),
                ],
                partial: true
            ),
            manifest: [:],
            changeLog: GuardianVerifyChangeLog()
        )

        XCTAssertEqual(
            built.rows.map(\.relativePath),
            [
                "a-rot.jpg", "m-edit.jpg", "z-rot.jpg",
                "a-gone.jpg", "z-gone.jpg",
                "a-cloud.jpg", "z-cloud.jpg",
                "b-new.jpg", "z-new.jpg",
            ]
        )
        XCTAssertFalse(built.summary.isComplete)
    }

    func testLastVerifiedComesFromManifestAndFoundFromLog() {
        let manifest: [String: GuardianManifestEntry] = [
            "rot.jpg": entry("rot.jpg", .changedPendingReview, lastVerifiedAt: verifiedAt),
            "gone.jpg": entry("gone.jpg", .changedPendingReview, lastVerifiedAt: t0),
            "fresh.jpg": entry("fresh.jpg", .unprotected),
        ]
        let log = GuardianVerifyChangeLog(changes: [
            "rot.jpg": change("rot.jpg", .corrupt, first: t1, seen: t2),
            "gone.jpg": change("gone.jpg", .missing, first: t2, seen: t2),
            "cloud.jpg": change("cloud.jpg", .corrupt, first: t2, seen: t2),
        ])

        let built = GuardianVerifyReportBuilder.build(
            report: report([
                finding("rot.jpg", .corrupt),
                finding("gone.jpg", .missing),
                finding("fresh.jpg", .new, .unprotected),
                finding("cloud.jpg", .dataless, .trusted),
            ]),
            manifest: manifest,
            changeLog: log
        )

        let rows = Dictionary(uniqueKeysWithValues: built.rows.map { ($0.relativePath, $0) })
        XCTAssertEqual(rows["rot.jpg"]?.lastVerifiedAt, verifiedAt)
        XCTAssertEqual(rows["rot.jpg"]?.foundAt, t1)
        XCTAssertEqual(rows["gone.jpg"]?.lastVerifiedAt, t0)
        XCTAssertEqual(rows["gone.jpg"]?.foundAt, t2)
        // Not-tracked and could-not-check rows carry no found date, even if the log has a record.
        XCTAssertNil(rows["fresh.jpg"]?.lastVerifiedAt)
        XCTAssertNil(rows["fresh.jpg"]?.foundAt)
        XCTAssertNil(rows["cloud.jpg"]?.foundAt)
    }

    func testPendingReviewFileMatchingAgainCountsUnchanged() {
        let built = GuardianVerifyReportBuilder.build(
            report: report([
                finding("back.jpg", .verified, .changedPendingReview),
                finding("ok.jpg", .verified, .trusted),
            ]),
            manifest: pending("back.jpg"),
            changeLog: GuardianVerifyChangeLog()
        )

        XCTAssertEqual(built.summary.unchanged, 2)
        XCTAssertEqual(built.summary.changed, 0)
        XCTAssertTrue(built.rows.isEmpty)
    }

    // MARK: - CSV

    func testCSVHeaderAndDates() {
        XCTAssertEqual(GuardianVerifyCSV.header, "path,status,detail,last_verified,change_found")

        let csv = GuardianVerifyCSV.render(rows: [
            row("a/rot.jpg", .changed, .corrupt, lastVerifiedAt: verifiedAt, foundAt: t0),
            row("gone.jpg", .missing, .missing, lastVerifiedAt: t1, foundAt: t2),
            row("cloud.jpg", .couldNotCheck, .dataless),
            row("fresh.jpg", .notTracked, .new),
        ])

        let formatter = ISO8601DateFormatter()
        XCTAssertEqual(formatter.string(from: t0), "2020-09-13T12:26:40Z")
        let lines = csv.components(separatedBy: "\n")
        XCTAssertEqual(lines.first, "path,status,detail,last_verified,change_found")
        XCTAssertEqual(lines[1], "a/rot.jpg,changed,corrupt,\(formatter.string(from: verifiedAt)),2020-09-13T12:26:40Z")
        XCTAssertEqual(lines[2], "gone.jpg,missing,missing,\(formatter.string(from: t1)),\(formatter.string(from: t2))")
        XCTAssertEqual(lines[3], "cloud.jpg,couldNotCheck,dataless,,")
        XCTAssertEqual(lines[4], "fresh.jpg,notTracked,new,,")
        XCTAssertEqual(lines.count, 6)
        XCTAssertEqual(lines[5], "")
        XCTAssertFalse(csv.contains("\r"))
    }

    func testCSVQuotesCommasQuotesAndNewlines() {
        let csv = GuardianVerifyCSV.render(rows: [
            row("a,b.jpg", .changed, .modified),
            row("say \"hi\".jpg", .changed, .modified),
            row("line\nbreak.jpg", .changed, .modified),
            row("carriage\rreturn.jpg", .changed, .modified),
            row("plain.jpg", .changed, .modified),
            row("", .changed, .modified),
            row("crlf\r\nbreak.jpg", .changed, .modified),
            row("\"quoted.jpg", .changed, .modified),
        ])

        XCTAssertEqual(
            csv,
            [
                "path,status,detail,last_verified,change_found",
                "\"a,b.jpg\",changed,modified,,",
                "\"say \"\"hi\"\".jpg\",changed,modified,,",
                "\"line\nbreak.jpg\",changed,modified,,",
                "\"carriage\rreturn.jpg\",changed,modified,,",
                "plain.jpg,changed,modified,,",
                ",changed,modified,,",
                "\"crlf\r\nbreak.jpg\",changed,modified,,",
                "\"\"\"quoted.jpg\",changed,modified,,",
                "",
            ].joined(separator: "\n")
        )
    }

    func testCSVNeutralisesFormulaPrefixes() {
        let csv = GuardianVerifyCSV.render(rows: [
            row("=SUM(A1).jpg", .changed, .modified),
            row("+1.jpg", .changed, .modified),
            row("-2.jpg", .changed, .modified),
            row("@cmd.jpg", .changed, .modified),
            row("\tTabbed.jpg", .changed, .modified),
            row("\rReturn.jpg", .changed, .modified),
            row("=a,b.jpg", .changed, .modified),
            row("safe=1.jpg", .changed, .modified),
            row("-", .changed, .modified),
        ])

        let lines = csv.components(separatedBy: "\n")
        XCTAssertEqual(lines[1], "'=SUM(A1).jpg,changed,modified,,")
        XCTAssertEqual(lines[2], "'+1.jpg,changed,modified,,")
        XCTAssertEqual(lines[3], "'-2.jpg,changed,modified,,")
        XCTAssertEqual(lines[4], "'@cmd.jpg,changed,modified,,")
        XCTAssertEqual(lines[5], "'\tTabbed.jpg,changed,modified,,")
        // The carriage return is prefixed, then the field is quoted because it holds a CR.
        XCTAssertTrue(csv.contains("\"'\rReturn.jpg\",changed,modified,,\n"))
        // Prefix first, then quote.
        XCTAssertTrue(csv.contains("\"'=a,b.jpg\",changed,modified,,\n"))
        XCTAssertTrue(csv.contains("\nsafe=1.jpg,changed,modified,,\n"))
        XCTAssertTrue(csv.contains("\n'-,changed,modified,,\n"))
    }

    func testCSVEmptyDatesAreEmptyFields() {
        let csv = GuardianVerifyCSV.render(rows: [
            row("only-verified.jpg", .changed, .corrupt, lastVerifiedAt: t0, foundAt: nil),
            row("only-found.jpg", .missing, .missing, lastVerifiedAt: nil, foundAt: t0),
            row("neither.jpg", .notTracked, .new),
        ])

        let lines = csv.components(separatedBy: "\n")
        XCTAssertEqual(lines[1], "only-verified.jpg,changed,corrupt,2020-09-13T12:26:40Z,")
        XCTAssertEqual(lines[2], "only-found.jpg,missing,missing,,2020-09-13T12:26:40Z")
        XCTAssertEqual(lines[3], "neither.jpg,notTracked,new,,")
        XCTAssertEqual(GuardianVerifyCSV.render(rows: []), "path,status,detail,last_verified,change_found\n")
    }
}
