import ChronoframeCLIKit
import ChronoframeCore
import XCTest

final class EventEmitterTests: XCTestCase {
    func testJSONEmitterUsesCompatibilityProgressKeys() throws {
        let line = try JSONLineEmitter.line(
            for: .phaseProgress(
                phase: .copy,
                completed: 2,
                total: 5,
                copiedCount: 2,
                bytesCopied: 128,
                bytesTotal: 512,
                currentFilePath: nil
            )
        )

        let payload = try XCTUnwrap(
            JSONSerialization.jsonObject(with: Data(line.utf8)) as? [String: Any]
        )
        XCTAssertEqual(payload["type"] as? String, "task_progress")
        XCTAssertEqual(payload["task"] as? String, "copy")
        XCTAssertEqual(payload["completed"] as? Int, 2)
        XCTAssertEqual(payload["total"] as? Int, 5)
        XCTAssertEqual(payload["bytes_copied"] as? Int, 128)
        XCTAssertEqual(payload["bytes_total"] as? Int, 512)
        XCTAssertEqual(payload["copied"] as? Int, 2)
    }

    func testJSONEmitterOmitsCopiedWhenProgressHasNoCopiedCount() throws {
        let line = try JSONLineEmitter.line(
            for: .phaseProgress(
                phase: .sourceHashing,
                completed: 2,
                total: 5,
                copiedCount: nil,
                bytesCopied: nil,
                bytesTotal: nil,
                currentFilePath: nil
            )
        )
        let payload = try XCTUnwrap(
            JSONSerialization.jsonObject(with: Data(line.utf8)) as? [String: Any]
        )
        XCTAssertNil(payload["copied"])
    }

    func testJSONEmitterStampsEventVersionOnEveryEvent() throws {
        // event_version is the wire-format contract for downstream
        // consumers (CI scripts, log shippers). Every emitted line carries
        // it so a consumer can branch on the schema. The version must
        // match `JSONLineEmitter.eventVersion`.
        let events: [RunEvent] = [
            .startup,
            .phaseStarted(phase: .discovery, total: 10),
            .phaseProgress(phase: .copy, completed: 1, total: 1, copiedCount: 1, bytesCopied: 0, bytesTotal: 0, currentFilePath: nil),
            .copyPlanReady(count: 5),
            .issue(RunIssue(severity: .warning, message: "test")),
        ]
        for event in events {
            let line = try JSONLineEmitter.line(for: event)
            let payload = try XCTUnwrap(
                JSONSerialization.jsonObject(with: Data(line.utf8)) as? [String: Any]
            )
            XCTAssertEqual(
                payload["event_version"] as? Int,
                JSONLineEmitter.eventVersion,
                "Event \(event) missing event_version"
            )
        }
    }

    func testJSONEmitterUsesBackendStatusNames() throws {
        let line = try JSONLineEmitter.line(
            for: .complete(
                RunSummary(
                    status: .dryRunFinished,
                    title: "Preview complete",
                    metrics: RunMetrics(plannedCount: 3),
                    artifacts: RunArtifactPaths(destinationRoot: "/out", reportPath: "/out/report.csv")
                )
            )
        )

        let payload = try XCTUnwrap(
            JSONSerialization.jsonObject(with: Data(line.utf8)) as? [String: Any]
        )
        XCTAssertEqual(payload["type"] as? String, "complete")
        XCTAssertEqual(payload["status"] as? String, "dry_run_finished")
        let artifacts = try XCTUnwrap(payload["artifacts"] as? [String: Any])
        XCTAssertEqual(artifacts["destination"] as? String, "/out")
        XCTAssertEqual(artifacts["report"] as? String, "/out/report.csv")
    }

    func testJSONArtifactsIncludeReceiptAndOutcomeRecord() throws {
        func artifacts(for paths: RunArtifactPaths) throws -> [String: Any] {
            let line = try JSONLineEmitter.line(
                for: .complete(
                    RunSummary(status: .finished, title: "Done", metrics: RunMetrics(), artifacts: paths)
                )
            )
            let payload = try XCTUnwrap(JSONSerialization.jsonObject(with: Data(line.utf8)) as? [String: Any])
            return try XCTUnwrap(payload["artifacts"] as? [String: Any])
        }

        let present = try artifacts(for: RunArtifactPaths(
            destinationRoot: "/out",
            receiptPath: "/out/.organize_logs/audit_receipt_1.json",
            outcomeRecordPath: "/out/.organize_logs/run_outcome_1.json"
        ))
        XCTAssertEqual(present["receipt"] as? String, "/out/.organize_logs/audit_receipt_1.json")
        XCTAssertEqual(present["outcome_record"] as? String, "/out/.organize_logs/run_outcome_1.json")

        let absent = try artifacts(for: RunArtifactPaths(destinationRoot: "/out"))
        XCTAssertTrue(absent.keys.contains("receipt"), "Absent paths are written as null, not left out")
        XCTAssertTrue(absent.keys.contains("outcome_record"))
        XCTAssertTrue(absent["receipt"] is NSNull)
        XCTAssertTrue(absent["outcome_record"] is NSNull)
    }

    func testHumanEmitterShowsCopiedAlongsideAttemptedForCopyPhase() {
        let copyLine = HumanLineEmitter.line(for: .phaseProgress(
            phase: .copy, completed: 6, total: 10, copiedCount: 3,
            bytesCopied: nil, bytesTotal: nil, currentFilePath: nil
        ))
        XCTAssertEqual(copyLine, "\(RunPhase.copy.title): 6/10 (3 copied)")

        let noCountLine = HumanLineEmitter.line(for: .phaseProgress(
            phase: .copy, completed: 6, total: 10, copiedCount: nil,
            bytesCopied: nil, bytesTotal: nil, currentFilePath: nil
        ))
        XCTAssertEqual(noCountLine, "\(RunPhase.copy.title): 6/10")

        let otherPhaseLine = HumanLineEmitter.line(for: .phaseProgress(
            phase: .sourceHashing, completed: 6, total: 10, copiedCount: 3,
            bytesCopied: nil, bytesTotal: nil, currentFilePath: nil
        ))
        XCTAssertEqual(otherPhaseLine, "\(RunPhase.sourceHashing.title): 6/10")
    }

    func testRevertLineIncludesUnavailableCount() throws {
        let withNone = HumanLineEmitter.line(for: .phaseCompleted(
            phase: .revert,
            result: RunPhaseResult(revertedCount: 2, skippedCount: 1, missingCount: 3)
        ))
        XCTAssertEqual(withNone, "Revert complete: 2 reverted, 1 preserved, 3 already missing.")

        let withSome = HumanLineEmitter.line(for: .phaseCompleted(
            phase: .revert,
            result: RunPhaseResult(revertedCount: 2, skippedCount: 1, missingCount: 3, unavailableCount: 4)
        ))
        XCTAssertEqual(withSome, "Revert complete: 2 reverted, 1 preserved, 3 already missing, 4 couldn't be checked.")

        let phaseLine = try JSONLineEmitter.line(for: .phaseCompleted(
            phase: .revert,
            result: RunPhaseResult(revertedCount: 2, skippedCount: 1, missingCount: 3, unavailableCount: 4)
        ))
        let phasePayload = try XCTUnwrap(JSONSerialization.jsonObject(with: Data(phaseLine.utf8)) as? [String: Any])
        XCTAssertEqual(phasePayload["missing"] as? Int, 3)
        XCTAssertEqual(phasePayload["unavailable"] as? Int, 4)

        let completeLine = try JSONLineEmitter.line(for: .complete(
            RunSummary(
                status: .reverted,
                title: "Revert complete",
                metrics: RunMetrics(revertedCount: 2, skippedCount: 1, missingCount: 3, unavailableCount: 4),
                artifacts: RunArtifactPaths(destinationRoot: "/out")
            )
        ))
        let completePayload = try XCTUnwrap(JSONSerialization.jsonObject(with: Data(completeLine.utf8)) as? [String: Any])
        let metrics = try XCTUnwrap(completePayload["metrics"] as? [String: Any])
        XCTAssertEqual(metrics["missing"] as? Int, 3)
        XCTAssertEqual(metrics["unavailable"] as? Int, 4)
    }

    func testHumanEmitterSuppressesHistogramNoise() {
        XCTAssertNil(HumanLineEmitter.line(for: .dateHistogram(buckets: [])))
    }
}
