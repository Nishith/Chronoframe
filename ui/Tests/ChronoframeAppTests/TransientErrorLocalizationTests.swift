#if canImport(ChronoframeAppCore)
import ChronoframeAppCore
#endif
import Foundation
import XCTest
@testable import ChronoframeApp

/// The "Chronoframe Needs Attention" alert renders `transientErrorMessage` as a
/// plain `String`, so a message is only translated if the call site looked it
/// up when it was set.
final class TransientErrorLocalizationTests: XCTestCase {
    /// Every sentence the Setup, Source Watch, History and Run coordinators
    /// pass to the alert as a literal.
    private let coordinatorSentences = [
        "Enter a profile name before saving.",
        "A saved profile holds one folder. Keep this list as it is (Chronoframe remembers it), or remove the extra folders to save a profile.",
        "Choose both a source and destination before saving a profile.",
        "Chronoframe couldn't fully check this folder, so it can't safely ignore its items yet. Try again once the folder is readable.",
        "Choose a destination folder in Organize → Choose Folders first; watched folders import into it.",
        "Chronoframe lost access to this folder. Choose it again to keep watching.",
        "That folder can't be watched.",
        "Stop the current run before reverting history.",
        "The destination changed after this import was previewed. Open Sources and use Review & Import again.",
        "The destination changed after this import was previewed. Open Photos and use Review & Import again.",
    ]

    func testCoordinatorAlertSentencesAreCatalogKeysWithGerman() throws {
        let german = try germanAppBundle()
        for sentence in coordinatorSentences {
            XCTAssertNotEqual(
                AppLocalization.string(sentence, bundle: german),
                sentence,
                "No German for alert sentence: \(sentence)"
            )
        }
        XCTAssertEqual(
            AppLocalization.string("Enter a profile name before saving.", bundle: german),
            "Gib vor dem Sichern einen Profilnamen ein."
        )
    }

    /// A bare literal handed to the alert is shown in English whatever the
    /// language: it must be `String(localized:bundle:)` at the call site.
    func testNoCoordinatorPassesABareLiteralToTheAlert() throws {
        let appDirectory = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent("Sources/ChronoframeApp/App", isDirectory: true)
        let pattern = try NSRegularExpression(
            pattern: #"(setTransientErrorMessage|reportTransientError)\(\s*"|transientErrorMessage\s*=\s*""#
        )
        let enumerator = try XCTUnwrap(FileManager.default.enumerator(at: appDirectory, includingPropertiesForKeys: nil))
        var scanned = 0
        for case let file as URL in enumerator where file.pathExtension == "swift" {
            scanned += 1
            let text = try String(contentsOf: file, encoding: .utf8)
            let range = NSRange(text.startIndex..., in: text)
            for match in pattern.matches(in: text, range: range) {
                let line = text.prefix(match.range.location).filter { $0 == "\n" }.count + 1
                XCTFail("\(file.lastPathComponent):\(line) passes a bare string literal to the alert; wrap it in String(localized:bundle:)")
            }
        }
        XCTAssertGreaterThan(scanned, 5, "The scan found no coordinator files")
    }

    @MainActor
    func testProfileValidationMessagesResolveToGerman() throws {
        let german = try germanAppBundle()
        let harness = AppStateHarness()
        let resolver = BookmarkPathResolver(
            preferencesStore: harness.preferencesStore,
            folderAccessService: harness.folderAccessService
        )
        var messages: [String] = []
        let coordinator = SetupCoordinator(
            preferencesStore: harness.preferencesStore,
            setupStore: harness.setupStore,
            historyStore: harness.historyStore,
            folderAccessService: harness.folderAccessService,
            profilesRepository: harness.repository,
            droppedItemStager: DroppedItemStager(),
            bookmarkPathResolver: resolver,
            navigate: { _ in },
            setTransientErrorMessage: { if let message = $0 { messages.append(message) } }
        )

        coordinator.saveCurrentPathsAsProfile()
        harness.setupStore.newProfileName = "travel"
        coordinator.saveCurrentPathsAsProfile()

        XCTAssertEqual(messages.count, 2)
        for message in messages {
            XCTAssertNotEqual(AppLocalization.string(message, bundle: german), message, message)
        }
    }
}
