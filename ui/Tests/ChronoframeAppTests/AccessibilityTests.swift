#if canImport(ChronoframeAppCore)
import ChronoframeAppCore
#endif
import Foundation
import SwiftUI
import XCTest
@testable import ChronoframeApp

/// Validates that accessibility identifiers referenced from XCUITest lookup code are stable
/// string constants, and documents how to run the full VoiceOver / accessibility audit.
///
/// ## Full accessibility audit (automated):
/// `ChronoframeUITests.testAccessibilityAuditAcrossScenarios` runs Apple's
/// `performAccessibilityAudit()` against every UI scenario on a GUI runner
/// (macOS 14+). It is warn-only until the initial backlog is cleared (see
/// `auditFailsBuild` in that file), then becomes a hard gate.
///
/// ## VoiceOver smoke test (manual):
/// 1. Build and launch Chronoframe.
/// 2. Enable VoiceOver (Cmd+F5).
/// 3. Navigate with Tab and VO+arrow keys through Setup → Preview → Run History.
/// 4. Confirm all interactive elements are announced with meaningful labels.
final class AccessibilityTests: XCTestCase {

    // MARK: - Identifier stability

    /// Ensures every centralized accessibility identifier is non-empty and free of
    /// spaces. A typo or stray space here would cause XCUITest queries to silently
    /// miss elements.
    func testAccessibilityIdentifiersAreNonEmptyAndSpaceFree() {
        XCTAssertFalse(AccessibilityIdentifiers.all.isEmpty, "Expected a non-empty identifier table")
        for id in AccessibilityIdentifiers.all {
            XCTAssertFalse(id.isEmpty, "Accessibility identifier must be non-empty")
            XCTAssertFalse(id.contains(" "), "Accessibility identifier must not contain spaces: \(id)")
        }
    }

    /// Catches copy-paste collisions: two distinct constants resolving to the same
    /// string would make XCUITest queries ambiguous.
    func testAccessibilityIdentifiersAreUnique() {
        let all = AccessibilityIdentifiers.all
        XCTAssertEqual(Set(all).count, all.count, "Accessibility identifiers must be unique")
    }

    /// Contract test binding the App target to the XCUITest target: the identifiers
    /// `ChronoframeUITests` looks up by literal must keep resolving to those literals.
    /// If a constant value changes, update the UI test (or this assertion) deliberately.
    func testAccessibilityIdentifierContractWithUITests() {
        XCTAssertEqual(AccessibilityIdentifiers.previewButton, "previewButton")
        XCTAssertEqual(AccessibilityIdentifiers.transferButton, "transferButton")
        XCTAssertEqual(AccessibilityIdentifiers.startTransferFromPreviewButton, "startTransferFromPreviewButton")
        XCTAssertEqual(AccessibilityIdentifiers.openDestinationButton, "openDestinationButton")
        XCTAssertEqual(AccessibilityIdentifiers.runPreviewSummary, "run.preview.summary")
        XCTAssertEqual(AccessibilityIdentifiers.chooseSourceButton, "chooseSourceButton")
        XCTAssertEqual(AccessibilityIdentifiers.chooseDestinationButton, "chooseDestinationButton")
        XCTAssertEqual(AccessibilityIdentifiers.dropZone, "dropZone")
        XCTAssertEqual(AccessibilityIdentifiers.runWorkspaceTabs, "runWorkspaceTabs")
        XCTAssertEqual(AccessibilityIdentifiers.historyFilterControl, "historyFilterControl")
        XCTAssertEqual(AccessibilityIdentifiers.activeProfileBadge, "activeProfileBadge")
        XCTAssertEqual(AccessibilityIdentifiers.dedupeReviewClusterList, "dedupeReviewClusterList")
        XCTAssertEqual(AccessibilityIdentifiers.dedupeCommitFooter, "dedupeCommitFooter")
        XCTAssertEqual(AccessibilityIdentifiers.dedupeAcceptClusterSuggestionButton, "dedupeAcceptClusterSuggestionButton")
        XCTAssertEqual(AccessibilityIdentifiers.dedupeAcceptAllSuggestionsButton, "dedupeAcceptAllSuggestionsButton")
        XCTAssertEqual(AccessibilityIdentifiers.dedupeCommitButton, "dedupeCommitButton")
        // Set on SetupHeroSection's DetailHeroCard title so the accessibility
        // audit can tell it apart from the identically-worded
        // `.navigationTitle("Setup")` toolbar title (BASH-06 follow-up); the
        // literal is also asserted directly in ChronoframeUITests.swift's
        // testSetupHeroCardTitleIsNotBypassedAsToolbarTitleFalsePositive.
        XCTAssertEqual(AccessibilityIdentifiers.setupHeroTitle, "setupHeroTitle")
        XCTAssertEqual(AccessibilityIdentifiers.dedupeDecisionControl, "dedupeDecisionControl")
        XCTAssertEqual(AccessibilityIdentifiers.dedupeMemberStrip, "dedupeMemberStrip")
        XCTAssertEqual(AccessibilityIdentifiers.dedupeProtectedFoldersCard, "dedupeProtectedFoldersCard")
        XCTAssertEqual(AccessibilityIdentifiers.dedupeAddProtectedFolderButton, "dedupeAddProtectedFolderButton")
        XCTAssertEqual(AccessibilityIdentifiers.dedupeProtectedFolderRow, "dedupeProtectedFolderRow")
        XCTAssertEqual(AccessibilityIdentifiers.dedupeRemoveProtectedFolderButton, "dedupeRemoveProtectedFolderButton")
        XCTAssertEqual(AccessibilityIdentifiers.dedupeStartNewProtectedListButton, "dedupeStartNewProtectedListButton")
        XCTAssertEqual(AccessibilityIdentifiers.dedupeProtectionBlockNote, "dedupeProtectionBlockNote")
        XCTAssertEqual(AccessibilityIdentifiers.dedupeShowProtectedFoldersButton, "dedupeShowProtectedFoldersButton")
        XCTAssertEqual(AccessibilityIdentifiers.dedupeProtectThisFolderButton, "dedupeProtectThisFolderButton")
        XCTAssertEqual(AccessibilityIdentifiers.dedupeProtectedBadge, "dedupeProtectedBadge")
        XCTAssertEqual(AccessibilityIdentifiers.dedupeProtectedKeptNote, "dedupeProtectedKeptNote")
        XCTAssertEqual(AccessibilityIdentifiers.trialIndicatorOrganize, "trialIndicator.organize")
        XCTAssertEqual(AccessibilityIdentifiers.trialIndicatorDedupe, "trialIndicator.dedupe")
        // Parameterized identifiers must keep their prefix shape.
        XCTAssertEqual(AccessibilityIdentifiers.profileName("Meridian Travel"), "profileName-Meridian Travel")
        XCTAssertEqual(AccessibilityIdentifiers.openArtifact("abc"), "openArtifact_abc")
        XCTAssertEqual(AccessibilityIdentifiers.revealArtifact("abc"), "revealArtifact_abc")
        XCTAssertEqual(AccessibilityIdentifiers.revertArtifact("abc"), "revertArtifact_abc")
        XCTAssertEqual(AccessibilityIdentifiers.sidebarDestination("organize"), "sidebarDestination-organize")
        XCTAssertEqual(AccessibilityIdentifiers.sidebarDestination("verify"), "sidebarDestination-verify")
        // Verify workspace.
        XCTAssertEqual(AccessibilityIdentifiers.Verify.chooseFolder, "verify.chooseFolder")
        XCTAssertEqual(AccessibilityIdentifiers.Verify.checkNow, "verify.checkNow")
        XCTAssertEqual(AccessibilityIdentifiers.Verify.stop, "verify.stop")
        XCTAssertEqual(AccessibilityIdentifiers.Verify.startTracking, "verify.startTracking")
        XCTAssertEqual(AccessibilityIdentifiers.Verify.markExpected, "verify.markExpected")
        XCTAssertEqual(AccessibilityIdentifiers.Verify.exportList, "verify.exportList")
        XCTAssertEqual(AccessibilityIdentifiers.Verify.filter, "verify.filter")
        XCTAssertEqual(AccessibilityIdentifiers.Verify.findingsTable, "verify.findingsTable")
        XCTAssertEqual(AccessibilityIdentifiers.Verify.scheduleToggle, "verify.scheduleToggle")
        XCTAssertEqual(AccessibilityIdentifiers.Verify.intervalPicker, "verify.intervalPicker")
        XCTAssertEqual(AccessibilityIdentifiers.Verify.statusMessage, "verify.statusMessage")
        XCTAssertEqual(AccessibilityIdentifiers.Verify.stateBlock, "verify.stateBlock")
        for identifier in AccessibilityIdentifiers.Verify.all {
            XCTAssertTrue(AccessibilityIdentifiers.all.contains(identifier), "\(identifier) is missing from the table")
        }
    }

    /// The camera-clock sheet's controls are registered, so the uniqueness and
    /// spacing checks above cover them.
    func testBatchClockIdentifiersAreRegistered() {
        let expected = [
            AccessibilityIdentifiers.previewReviewFixClock: "previewReviewFixClock",
            AccessibilityIdentifiers.previewReviewUndoBatch: "previewReviewUndoBatch",
            AccessibilityIdentifiers.batchClockSheet: "batchClockSheet",
            AccessibilityIdentifiers.batchClockMode: "batchClockMode",
            AccessibilityIdentifiers.batchClockApply: "batchClockApply",
            AccessibilityIdentifiers.batchClockRow: "batchClockRow",
        ]
        for (identifier, literal) in expected {
            XCTAssertEqual(identifier, literal)
            XCTAssertTrue(AccessibilityIdentifiers.all.contains(literal), "\(literal) is missing from AccessibilityIdentifiers.all")
        }
    }

    // MARK: - DesignTokens sanity

    /// Verifies that layout constants are positive values so the views render with non-zero frames.
    func testDesignTokensArePositive() {
        XCTAssertGreaterThan(DesignTokens.Layout.contentMaxWidth, 0)
        XCTAssertGreaterThan(DesignTokens.Layout.setupMaxWidth, 0)
        XCTAssertGreaterThan(DesignTokens.Layout.contentPadding, 0)
        XCTAssertGreaterThan(DesignTokens.Layout.cardPadding, 0)
        XCTAssertGreaterThan(DesignTokens.Layout.consoleFontSize, 0)
        XCTAssertGreaterThan(DesignTokens.Layout.consoleMinHeight, 0)
        XCTAssertGreaterThan(DesignTokens.Layout.consoleIdealHeight, DesignTokens.Layout.consoleMinHeight)
        XCTAssertGreaterThan(DesignTokens.Layout.phaseIndicatorSize, 0)
        XCTAssertGreaterThan(DesignTokens.Layout.phaseConnectorHeight, 0)

        XCTAssertGreaterThan(DesignTokens.Window.mainMinWidth, 0)
        XCTAssertGreaterThan(DesignTokens.Window.mainIdealWidth, DesignTokens.Window.mainMinWidth)
        XCTAssertGreaterThan(DesignTokens.Window.mainMinHeight, 0)
        XCTAssertGreaterThan(DesignTokens.Window.settingsMinWidth, 0)
        XCTAssertGreaterThan(DesignTokens.Window.settingsMinHeight, 0)

        XCTAssertGreaterThan(DesignTokens.Sidebar.minWidth, 0)
        XCTAssertGreaterThan(DesignTokens.Sidebar.maxWidth, DesignTokens.Sidebar.idealWidth)
        XCTAssertGreaterThanOrEqual(DesignTokens.Sidebar.titlebarClearance(sidebarSitsBelowToolbar: false), 80)
        XCTAssertLessThanOrEqual(DesignTokens.Sidebar.titlebarClearance(sidebarSitsBelowToolbar: true), 24)
        XCTAssertEqual(
            DesignTokens.Sidebar.titlebarClearance,
            DesignTokens.Sidebar.titlebarClearance(
                sidebarSitsBelowToolbar: DesignTokens.Sidebar.systemPlacesSidebarBelowToolbar
            )
        )
    }

    // MARK: - Accessibility labels

    /// Centralized spoken labels must be present and non-trivial — an empty
    /// drop-zone label or hint would leave a VoiceOver user with no description.
    func testAccessibilityLabelsAreNonEmpty() {
        let labels = [
            AccessibilityLabels.dropZone,
            AccessibilityLabels.dropZoneHint,
        ]
        for label in labels {
            XCTAssertFalse(label.trimmingCharacters(in: .whitespaces).isEmpty, "Accessibility label must be non-empty")
        }
        // The hint should point keyboard users at the equivalent control.
        XCTAssertTrue(AccessibilityLabels.dropZoneHint.localizedCaseInsensitiveContains("add folders"))
    }

    func testAccessibleDesignStrengthensHighContrastSurfaces() {
        XCTAssertFalse(AccessibleDesign.isIncreasedContrast(.standard))
        XCTAssertTrue(AccessibleDesign.isIncreasedContrast(.increased))

        XCTAssertEqual(AccessibleDesign.hairlineWidth(contrast: .standard), 0.5)
        XCTAssertEqual(AccessibleDesign.hairlineWidth(contrast: .increased), 1)

        XCTAssertEqual(AccessibleDesign.tintOverlayOpacity(style: .standard, contrast: .increased), 0)
        XCTAssertEqual(AccessibleDesign.tintOverlayOpacity(style: .section, contrast: .increased), 0)
        XCTAssertLessThan(
            AccessibleDesign.tintOverlayOpacity(style: .inner, contrast: .standard),
            AccessibleDesign.tintOverlayOpacity(style: .inner, contrast: .increased)
        )
        XCTAssertLessThan(
            AccessibleDesign.tintOverlayOpacity(style: .hero, contrast: .standard),
            AccessibleDesign.tintOverlayOpacity(style: .hero, contrast: .increased)
        )
        XCTAssertLessThan(
            AccessibleDesign.neutralOverlayOpacity(contrast: .standard),
            AccessibleDesign.neutralOverlayOpacity(contrast: .increased)
        )
    }

    // MARK: - AccessibilityPathFormatter

    func testAccessibilityPathFormatterFormattedDescriptions() {
        XCTAssertEqual(AccessibilityPathFormatter.spokenDescription(for: ""), "Not set")
        XCTAssertEqual(AccessibilityPathFormatter.spokenDescription(for: "   "), "Not set")
        XCTAssertEqual(AccessibilityPathFormatter.spokenDescription(for: "/Users/nishithnand/Pictures/Travel"), "Travel folder")
        XCTAssertEqual(AccessibilityPathFormatter.spokenDescription(for: "/Users/nishithnand/Pictures/photo.jpg"), "photo.jpg")
        XCTAssertEqual(AccessibilityPathFormatter.spokenDescription(for: "/"), "Root folder")
    }

    func testAccessibilityPathFormatterFilenameFormatting() {
        XCTAssertEqual(AccessibilityPathFormatter.formatFilename("2007-03-21_001.jpg"), "2007 03 21 001")
        XCTAssertEqual(AccessibilityPathFormatter.formatFilename("my-vacation-photo_edited.png"), "my vacation photo edited")
        XCTAssertEqual(AccessibilityPathFormatter.formatFilename("simplefile"), "simplefile")
        XCTAssertEqual(AccessibilityPathFormatter.formatFilename(".hiddenfile"), ".hiddenfile")
    }
}
