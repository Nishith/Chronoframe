import Foundation
import XCTest
@testable import ChronoframeApp

final class GermanLocalizationTests: XCTestCase {
    func testPackagedGermanCoversNavigationAndSharedPresentationKeys() throws {
        let german = try germanAppBundle()
        let expected = [
            "Choose Folders": "Ordner wählen",
            "Privacy": "Datenschutz",
            "Not selected": "Nicht ausgewählt",
            "Nothing to deduplicate": "Nichts zu bereinigen",
        ]
        for (key, value) in expected {
            XCTAssertEqual(AppLocalization.string(key, bundle: german), value, key)
        }
    }

    func testUnknownRuntimeContentFallsBackVerbatim() throws {
        let german = try germanAppBundle()
        let pathValue = "/Volumes/Photos/Keep/IMG_0001.HEIC"
        XCTAssertEqual(AppLocalization.string(pathValue, bundle: german), pathValue)
    }

    func testEveryTranslatableCatalogEntryHasGerman() throws {
        let package = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        for relative in [
            "Sources/ChronoframeApp/Resources/Localizable.xcstrings",
            "Sources/ChronoframeAppCore/Resources/LocalizableCore.xcstrings",
        ] {
            let data = try Data(contentsOf: package.appendingPathComponent(relative))
            let catalog = try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [String: Any])
            let strings = try XCTUnwrap(catalog["strings"] as? [String: [String: Any]])
            for (key, entry) in strings where entry["shouldTranslate"] as? Bool != false {
                let languages = entry["localizations"] as? [String: Any]
                XCTAssertNotNil(languages?["de"], "Missing German: \(relative): \(key)")
            }
        }
    }

    func testPhotosPermissionDescriptionIsPackagedInGerman() throws {
        let german = try germanAppBundle()
        let description = german.localizedString(forKey: "NSPhotoLibraryUsageDescription", value: nil, table: "InfoPlist")
        XCTAssertTrue(description.contains("niemals etwas geändert, verschoben oder gelöscht"))
    }

    /// The switch and its footnote name Smart Events the same way.
    func testSmartEventsSwitchUsesTheFootnotesWords() throws {
        let german = try germanAppBundle()
        XCTAssertEqual(
            AppLocalization.string("Suggest Smart Events During Preview", bundle: german),
            "Intelligente Ereignisse in der Vorschau vorschlagen"
        )
    }

    /// The Preview & Copy ticker passes these lowercase labels as plain strings,
    /// so each needs its own catalog key (the German capture showed
    /// "ALREADY THERE" in English beside translated neighbours).
    func testRunTickerLabelsResolveInGerman() throws {
        let german = try germanAppBundle()
        for key in ["found", "to copy", "copied", "already there", "exact copies", "problems"] {
            XCTAssertNotEqual(AppLocalization.string(key, bundle: german), key, key)
        }
        XCTAssertEqual(AppLocalization.string("already there", bundle: german), "bereits vorhanden")
    }

    /// The Problems tab's suggested fixes were handed to `Label(String, …)`,
    /// which never consults the catalog, so German users saw English.
    @MainActor
    func testSuggestedFixesAreTranslated() throws {
        let german = try germanAppBundle()
        let entries = ["permission denied", "no disk space", "hash mismatch", "unknown date", "file exists"]
            .enumerated()
            .map { RunIssueLineModel(id: $0.offset, text: $0.element, tone: .danger) }

        let english = RunIssuesPanel.suggestedFixes(for: entries)
        let translated = RunIssuesPanel.suggestedFixes(for: entries, bundle: german)

        XCTAssertEqual(translated.count, english.count)
        XCTAssertGreaterThan(translated.count, 1)
        for (de, en) in zip(translated, english) {
            XCTAssertNotEqual(de, en, en)
        }
    }

    /// Row-menu accessibility labels carry the row's name, so the template
    /// (not the interpolated sentence) has to be what gets looked up.
    func testAccessibilityLabelsThatNameARowAreTranslated() throws {
        let german = try germanAppBundle()
        XCTAssertEqual(
            AppLocalization.format("Actions for %@", "Meridian Travel", bundle: german),
            "Aktionen für Meridian Travel"
        )
    }

    /// Wording fixed after the second German review: a fixed plural "konnten"
    /// read "1 konnten nicht kopiert werden", and an unselected timeline month
    /// must match the app's existing "Keine Auswahl".
    func testReviewedRunOutcomeWordingStaysFixed() throws {
        let german = try germanAppBundle()
        XCTAssertEqual(
            AppLocalization.string(
                "%@ copied, %@ could not be copied. Your originals were not changed. See Problems for details.",
                bundle: german
            ),
            "%@ kopiert, %@ nicht kopiert. Deine Originale wurden nicht verändert. Details findest du unter „Probleme“."
        )
        XCTAssertTrue(
            AppLocalization.string(
                "%lld planned files across %lld months. %lld copied so far for the run as a whole. Unselected.",
                bundle: german
            ).hasSuffix("Keine Auswahl.")
        )
        XCTAssertEqual(
            AppLocalization.string(
                "Active preview. Nothing is added to the destination, and originals stay untouched.",
                bundle: german
            ),
            "Vorschau läuft. Nichts wird zum Ziel hinzugefügt, und die Originale bleiben unangetastet."
        )
    }

    /// Issue #304 wording: the unbalanced preview line has its own sentence for a
    /// plan that lists more than was found, the free-limit line names files, and
    /// the leftover names and jargon are gone.
    func testFirstRunCopyFixesAreTranslated() throws {
        let german = try germanAppBundle()
        XCTAssertEqual(
            String(
                format: AppLocalization.string(
                    "Chronoframe found %1$@, but this plan lists %2$@ more. Rebuild the preview before copying.",
                    bundle: german
                ),
                "100 Fotos und Videos", "10"
            ),
            "Chronoframe hat 100 Fotos und Videos gefunden, aber dieser Plan führt 10 mehr auf. Erstelle die Vorschau vor dem Kopieren neu."
        )
        XCTAssertEqual(PluralPhrases.files(1, bundle: german), "1 Datei")
        XCTAssertEqual(PluralPhrases.files(18_412, bundle: german), "\(18_412.formatted()) Dateien")
        let expected = [
            "Your originals are never changed and nothing is copied yet. You can keep using your Mac.":
                "Deine Originale werden nie verändert, und es wird noch nichts kopiert. Du kannst deinen Mac weiterverwenden.",
            "Open comparison in Quick Review": "Vergleich in der Schnellprüfung öffnen",
            "Status, reports and logs": "Status, Berichte und Protokolle",
            "Each bar is one month of files this plan will copy.":
                "Jeder Balken steht für einen Monat an Dateien, die dieser Plan kopiert.",
        ]
        for (key, value) in expected {
            XCTAssertEqual(AppLocalization.string(key, bundle: german), value, key)
        }
    }

    /// Issue #304 follow-ups: the finished line has its own sentence for a copy
    /// that handled more than was found, the running timeline caption is plain,
    /// and the Quick Review progress label no longer uses the old screen name.
    func testFirstRunCopyFollowUpsAreTranslated() throws {
        let german = try germanAppBundle()
        XCTAssertEqual(
            String(
                format: AppLocalization.string(
                    "Chronoframe found %1$@, but this copy handled %2$@ more. Open History for the full record.",
                    bundle: german
                ),
                "100 Fotos und Videos", "10"
            ),
            "Chronoframe hat 100 Fotos und Videos gefunden, aber diese Kopie hat 10 mehr verarbeitet. Öffne den Verlauf für die vollständige Aufzeichnung."
        )
        let expected = [
            "Each bar is one month of files this plan is copying.":
                "Jeder Balken steht für einen Monat an Dateien, die dieser Plan gerade kopiert.",
            "Quick Review progress": "Fortschritt der Schnellprüfung",
        ]
        for (key, value) in expected {
            XCTAssertEqual(AppLocalization.string(key, bundle: german), value, key)
        }
    }

    /// The Setup tab is now "Choose Folders" ("Ordner wählen"); two hints still
    /// sent people to "Organize › Setup".
    func testDestinationHintsNameTheCurrentTab() throws {
        let german = try germanAppBundle()
        for key in [
            "Set an organize destination in Organize › Choose Folders first — imports go there.",
            "Choose a destination folder in Organize → Choose Folders first; watched folders import into it.",
        ] {
            XCTAssertTrue(AppLocalization.string(key, bundle: german).contains("Ordner wählen"), key)
        }
    }

    /// The tab is named "Choose Folders" (German "Ordner wählen"); hints and
    /// Profiles copy must not send people to a tab called "Setup".
    func testHintsAndProfilesCopyNameTheChooseFoldersTab() throws {
        let german = try germanAppBundle()
        for key in [
            "Choose a destination in Organize › Choose Folders",
            "Choose a destination in Organize › Choose Folders, then a preview will create the first report here.",
            "Return to Choose Folders",
            "Capture the source and destination set in Choose Folders.",
            "Use applies a profile to Choose Folders. Overwrite refreshes it with the current paths.",
            "Open in Choose Folders",
        ] {
            XCTAssertTrue(key.contains("Choose Folders"), key)
            XCTAssertFalse(key.contains("Setup"), key)
            XCTAssertTrue(AppLocalization.string(key, bundle: german).contains("Ordner wählen"), key)
        }
    }

    func testSharedCoreDisplayAndNativeButtonKeysResolveInTheAppTable() throws {
        let german = try germanAppBundle()
        for key in [
            "Photos", "Sort into dated folders", "Copy from Apple Photos", "Remove extra copies",
            "Ready to Organize", "Needs destination", "Run Preview",
            "Add Folders…", "Choose Destination…",
        ] {
            XCTAssertNotEqual(AppLocalization.string(key, bundle: german), key, key)
        }
    }

    func testPausedRemovalWordingIsTranslated() throws {
        let german = try germanAppBundle()
        for key in [
            "Removal is paused until “%@” is back or removed from your protected folders. Nothing was changed.",
            "Removal is paused until these protected folders are back or removed: %@. Nothing was changed.",
            "Show Protected Folders", "Removal is paused", "Your choices are kept.",
        ] {
            XCTAssertNotEqual(AppLocalization.string(key, bundle: german), key, key)
        }
    }

    /// Deduplicate banner and history metrics pass these lowercase labels as
    /// keys, so each needs its own catalog entry.
    func testDeduplicateMetricLabelsResolveInGerman() throws {
        let german = try germanAppBundle()
        let expected = [
            "group": "Gruppe", "groups": "Gruppen", "recoverable": "freigebbar",
            "file removed": "Datei entfernt", "files removed": "Dateien entfernt",
            "saved": "gespart", "failed": "fehlgeschlagen",
        ]
        for (key, value) in expected {
            XCTAssertEqual(AppLocalization.string(key, bundle: german), value, key)
        }
    }
}
