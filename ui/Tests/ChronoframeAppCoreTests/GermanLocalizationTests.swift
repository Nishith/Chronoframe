import Foundation
import XCTest
@testable import ChronoframeCore
@testable import ChronoframeAppCore

final class GermanLocalizationTests: XCTestCase {
    /// The meter's noun follows "von", so German needs the dative ("von 100
    /// Duplikaten"); a nominative noun dropped into the sentence read wrongly.
    func testAllowanceMeterUsesTheDativeAfterVon() throws {
        let german = try germanBundle()
        func meter(_ remaining: Int, _ cap: Int, _ meter: TrialMeter) -> String {
            TrialIndicatorModel.text(remaining: remaining, cap: cap, meter: meter, bundle: german)
        }
        XCTAssertEqual(meter(96, 100, .dedupe), "96 von 100 Duplikaten übrig")
        XCTAssertEqual(meter(380, 500, .organize), "380 von 500 Dateien übrig")
        XCTAssertEqual(meter(0, 1, .dedupe), "0 von 1 Duplikat übrig")
        XCTAssertEqual(meter(1, 1, .organize), "1 von 1 Datei übrig")
    }

    private func germanBundle() throws -> Bundle {
        try localizedBundle("de")
    }

    /// Older SwiftPM toolchains (Xcode 16.4's Swift 6.1) copy `.xcstrings` into
    /// the resource bundle without compiling per-language `.lproj` folders, so
    /// compile the catalog here when the folder is missing.
    private func localizedBundle(_ language: String) throws -> Bundle {
        if let path = Bundle.module.path(forResource: language, ofType: "lproj") {
            return try XCTUnwrap(Bundle(path: path))
        }
        let catalog = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent("Sources/ChronoframeAppCore/Resources/LocalizableCore.xcstrings")
        let output = FileManager.default.temporaryDirectory
            .appendingPathComponent("GermanLocalizationTests-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: output, withIntermediateDirectories: true)
        addTeardownBlock { try? FileManager.default.removeItem(at: output) }
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/xcrun")
        process.arguments = ["xcstringstool", "compile", "-o", output.path, catalog.path]
        try process.run()
        process.waitUntilExit()
        XCTAssertEqual(process.terminationStatus, 0)
        return try XCTUnwrap(Bundle(path: output.appendingPathComponent("\(language).lproj").path))
    }

    func testCoreCatalogResolvesGermanInsteadOfFallingBackToEnglish() throws {
        let bundle = try germanBundle()
        XCTAssertEqual(CoreL10n.text("Find Files", bundle: bundle), "Dateien suchen")
        XCTAssertEqual(CoreL10n.text("Copy complete", bundle: bundle), "Kopieren abgeschlossen")
        XCTAssertEqual(CoreL10n.text("Needs Attention", bundle: bundle), "Benötigt Aufmerksamkeit")
    }

    /// A copy that stops because its source disconnected (#80) explains itself
    /// in German too, in the run log and in the summary.
    func testSourceDisconnectStopMessagesResolveInGerman() throws {
        let german = try germanBundle()
        let folder = "/Volumes/photo/chronoframe-h6-source"
        let runLog = CoreL10n.text("Chronoframe can't reach the source folder any more, so it stopped copying: \(folder). Reconnect the NAS or drive, then preview again to copy the rest. Copies made so far are kept, and your originals were left untouched.", bundle: german)
        XCTAssertTrue(runLog.hasPrefix("Chronoframe kann den Quellordner nicht mehr erreichen"), runLog)
        XCTAssertTrue(runLog.contains(folder), runLog)

        let stopped = TransferExecutionResult(
            copiedCount: 0, failedCount: 0, bytesCopied: 0, bytesTotal: 0,
            status: "ABORTED", stopReason: .sourceUnreachable, artifacts: RunArtifactPaths()
        )
        let summary = SwiftOrganizerEngine.copyFailureMessage(for: stopped, resumed: false, bundle: german)
        XCTAssertTrue(summary.hasPrefix("Chronoframe hat das Kopieren angehalten"), summary)
        XCTAssertTrue(summary.contains("unangetastet"), summary)
    }

    func testFolderPickerPromptsResolveInTheCoreTable() throws {
        let bundle = try germanBundle()
        for key in [
            "Add Folders", "Choose Destination Folder", "Watch Folder", "Choose Watched Folder",
            "Choose Deduplicate Folder", "Reconnect Archive Folder", "Choose Mirror Folder",
            "Choose This Folder",
        ] {
            XCTAssertNotEqual(CoreL10n.text(String.LocalizationValue(key), bundle: bundle), key, key)
        }
    }

    func testGuidedSetupFolderPickerPromptIsGerman() throws {
        let bundle = try germanBundle()
        XCTAssertEqual(CoreL10n.text(String.LocalizationValue("Choose This Folder"), bundle: bundle), "Diesen Ordner wählen")
    }

    func testGermanCountPhrasesUseSingularAndPluralWithoutEnglishSuffixes() throws {
        let bundle = try germanBundle()
        XCTAssertEqual(CoreL10n.files(1, bundle: bundle), "1 Datei")
        XCTAssertEqual(CoreL10n.files(3, bundle: bundle), "3 Dateien")
        XCTAssertEqual(CoreL10n.duplicates(1, bundle: bundle), "1 Duplikat")
        XCTAssertEqual(CoreL10n.duplicates(3, bundle: bundle), "3 Duplikate")
    }

    func testGermanAllowanceInterpolationPreservesBothCounts() throws {
        let bundle = try germanBundle()
        let remaining = 380
        let cap = 500
        let noun = CoreL10n.text("files", bundle: bundle)
        XCTAssertEqual(
            CoreL10n.text("\(remaining) of \(cap) \(noun) left", bundle: bundle),
            "380 von 500 Dateien übrig"
        )
        XCTAssertEqual(
            CoreL10n.text("\(remaining) of \(cap) left", bundle: bundle),
            "380 von 500 übrig"
        )
    }

    func testInterruptedFreeBatchPromptIsGermanAndSaysNothingChanged() throws {
        let bundle = try germanBundle()
        let singular = RunSessionStore.pendingCopyMessage(count: 1, forFreeTestBatch: true, bundle: bundle)
        let plural = RunSessionStore.pendingCopyMessage(count: 3, forFreeTestBatch: true, bundle: bundle)
        XCTAssertTrue(singular.hasPrefix("1 Datei aus einem früheren"))
        XCTAssertTrue(plural.hasPrefix("3 Dateien aus einem früheren"))
        XCTAssertTrue(plural.contains("kostenlosen Testlauf"))
        XCTAssertTrue(plural.hasSuffix("Es wurde nichts kopiert und deine Originale wurden nicht verändert."))
        XCTAssertFalse(plural.contains("files"))
    }

    func testInterruptedResumePromptIsGermanForBothCounts() throws {
        let bundle = try germanBundle()
        XCTAssertTrue(RunSessionStore.pendingCopyMessage(count: 1, forFreeTestBatch: false, bundle: bundle)
            .hasPrefix("1 Datei aus einem früheren Kopiervorgang wartet noch."))
        XCTAssertTrue(RunSessionStore.pendingCopyMessage(count: 3, forFreeTestBatch: false, bundle: bundle)
            .hasPrefix("3 Dateien aus einem früheren Kopiervorgang warten noch."))
    }

    /// The pause and resume lines of a copy waiting for disk space (#84).
    func testDiskSpacePauseAndResumeMessagesResolveInGerman() throws {
        let german = try germanBundle()
        let free = "67"
        let needed = "256"
        XCTAssertEqual(
            CoreL10n.text("Paused: Insufficient disk space on destination (\(free) MB free, \(needed) MB needed). Free up space to resume automatically.", bundle: german),
            "Angehalten: Auf dem Ziellaufwerk ist zu wenig Speicherplatz (67 MB frei, 256 MB benötigt). Gib Speicherplatz frei, dann wird das Kopieren automatisch fortgesetzt."
        )
        XCTAssertEqual(
            CoreL10n.text("Disk space check passed. Resuming run.", bundle: german),
            "Es ist wieder genug Speicherplatz frei. Das Kopieren wird fortgesetzt."
        )
    }

    func testGermanMessagesKeepUserPathsAndSafetyGuarantees() throws {
        let path = "/Volumes/Fotos/Urlaub 2026"
        let text = CoreL10n.text(
            "A folder you chose to organize is no longer available. Reconnect the drive or choose the folder again. Path: \(path).",
            bundle: try germanBundle()
        )
        XCTAssertTrue(text.contains("nicht mehr verfügbar"))
        XCTAssertTrue(text.hasSuffix("Pfad: \(path)."))
        XCTAssertEqual(
            CoreL10n.text("Nothing was moved to the Trash.", bundle: try germanBundle()),
            "Es wurde nichts in den Papierkorb gelegt."
        )
    }

    func testUnexpectedStreamStopMessageIsGermanAndSaysSourcesUntouched() throws {
        let bundle = try germanBundle()
        XCTAssertEqual(
            CoreL10n.text("The operation stopped unexpectedly before finishing. Your source files were untouched.", bundle: bundle),
            "Der Vorgang wurde unerwartet vor dem Abschluss beendet. Deine Quelldateien blieben unangetastet."
        )
    }

    func testEnglishPendingPromptRemainsUnchanged() throws {
        let bundle = try localizedBundle("en")
        XCTAssertEqual(
            RunSessionStore.pendingCopyMessage(count: 1, forFreeTestBatch: false, bundle: bundle),
            "1 file from an earlier copy is still waiting. Resume to finish them, or start over with the current plan."
        )
    }
}
