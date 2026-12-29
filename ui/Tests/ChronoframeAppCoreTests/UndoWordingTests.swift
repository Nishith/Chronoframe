import Foundation
import XCTest
@testable import ChronoframeAppCore
@testable import ChronoframeCore

/// The app's buttons say "Undo", so what it says afterwards does too
/// (chronoframe-planning#130).
final class UndoWordingTests: XCTestCase {
    private var directory: URL!

    override func setUpWithError() throws {
        try super.setUpWithError()
        directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("UndoWordingTests-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws {
        try? FileManager.default.removeItem(at: directory)
        directory = nil
        try super.tearDownWithError()
    }

    @MainActor
    private func summaryTitle(transfers: String) async throws -> String? {
        let receiptURL = directory.appendingPathComponent("audit_receipt_test.json")
        try Data(#"{"transfers":[\#(transfers)]}"#.utf8).write(to: receiptURL)
        let engine = SwiftOrganizerEngine(authorizer: UnrestrictedTrialAuthorizer())

        var title: String?
        for try await event in try engine.revert(receiptURL: receiptURL, destinationRoot: directory.path) {
            if case let .complete(summary) = event { title = summary.title }
        }
        return title
    }

    @MainActor
    func testTheEngineTitlesAnUndoAsAnUndo() async throws {
        let empty = try await summaryTitle(transfers: "")
        XCTAssertEqual(empty, "Nothing to undo")

        let gone = directory.appendingPathComponent("gone.jpg").path
        let finished = try await summaryTitle(transfers: #"{"source":"/src/gone.jpg","dest":"\#(gone)","hash":"1_a"}"#)
        XCTAssertEqual(finished, "Undo complete")
    }

    func testUndoReceiptProblemsSayUndo() {
        let errors: [RevertExecutorError] = [
            .receiptNotFound(path: "/r.json"),
            .receiptUnreadable(path: "/r.json", reason: "denied"),
            .invalidReceipt(reason: "bad"),
            .unsupportedSchema(version: 99),
        ]
        let issues = ["Receipt not found: /r.json", "Invalid receipt: bad", "Could not remove /a.jpg: denied"]
        let messages = errors.map { UserFacingErrorMessage.message(for: $0, context: .run) }
            + issues.map { UserFacingErrorMessage.runIssueMessage($0, severity: .warning) }

        for message in messages {
            XCTAssertFalse(message.lowercased().contains("revert"), message)
            XCTAssertTrue(message.lowercased().contains("undo"), message)
        }
    }

    /// The keys keep their old wording so no translation is lost; what English
    /// shows for them must not.
    func testNoEnglishCatalogValueSaysRevert() throws {
        let sources = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent("Sources", isDirectory: true)
        let catalogs = [
            "ChronoframeApp/Resources/Localizable.xcstrings",
            "ChronoframeAppCore/Resources/LocalizableCore.xcstrings",
        ]
        for name in catalogs {
            let data = try Data(contentsOf: sources.appendingPathComponent(name))
            let root = try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [String: Any])
            let strings = try XCTUnwrap(root["strings"] as? [String: [String: Any]])
            for (key, entry) in strings {
                let english = ((entry["localizations"] as? [String: Any])?["en"] as? [String: Any])
                let value = (english?["stringUnit"] as? [String: Any])?["value"] as? String
                let shown = value ?? key
                XCTAssertFalse(shown.lowercased().contains("revert"), "\(name): \(shown)")
            }
        }
    }
}
