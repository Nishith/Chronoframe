#if canImport(ChronoframeCore)
import ChronoframeCore
#endif
#if canImport(AppKit)
import AppKit
#endif
import Foundation
import XCTest
@testable import ChronoframeApp

@MainActor
final class GuidedSetupModelTests: XCTestCase {
    private func size(_ bytes: Int64) -> String {
        ByteCountFormatter.string(fromByteCount: bytes, countStyle: .file)
    }

    private func untouched() -> GuidedSetupGateInputs {
        GuidedSetupGateInputs(
            isEligible: true,
            didOnboard: false,
            sourcePath: "",
            sourceItemCount: 0,
            destinationPath: "",
            hasHistory: false,
            hasProfiles: false
        )
    }

    private func destinationModel(
        kind: GuidedSourceKind = .folder,
        destinationPath: String = "",
        isMeasuring: Bool = false,
        estimate: FolderSizeEstimate? = nil,
        free: Int64? = nil
    ) -> GuidedSetupModel {
        GuidedSetupModel(
            step: .destination,
            sourceKind: kind,
            sourcePath: kind == .folder ? "/Photos" : "",
            destinationPath: destinationPath,
            isMeasuring: isMeasuring,
            estimate: estimate,
            destinationFreeBytes: free
        )
    }

    // MARK: Gate

    func testGateShowsOnlyForUntouchedEligibleState() {
        XCTAssertTrue(GuidedSetupGate.shouldShow(untouched()))

        var ineligible = untouched()
        ineligible.isEligible = false
        XCTAssertFalse(GuidedSetupGate.shouldShow(ineligible))
    }

    func testGateHiddenAfterOnboardOrAnyConfiguredPath() {
        var onboarded = untouched()
        onboarded.didOnboard = true
        XCTAssertFalse(GuidedSetupGate.shouldShow(onboarded))

        var withSource = untouched()
        withSource.sourcePath = "/Photos"
        XCTAssertFalse(GuidedSetupGate.shouldShow(withSource))

        var withItems = untouched()
        withItems.sourceItemCount = 2
        XCTAssertFalse(GuidedSetupGate.shouldShow(withItems))

        var withDestination = untouched()
        withDestination.destinationPath = "/Archive"
        XCTAssertFalse(GuidedSetupGate.shouldShow(withDestination))
    }

    func testGateHiddenWithHistoryOrProfiles() {
        var history = untouched()
        history.hasHistory = true
        XCTAssertFalse(GuidedSetupGate.shouldShow(history))

        var profiles = untouched()
        profiles.hasProfiles = true
        XCTAssertFalse(GuidedSetupGate.shouldShow(profiles))
    }

    // MARK: Copy

    func testSourceStepCopy() {
        let model = GuidedSetupModel(step: .source)
        XCTAssertEqual(model.title, "Where are most of your photos?")
        XCTAssertEqual(
            model.body,
            "Pick one place to start. You can add more later. Chronoframe only reads this place: nothing in it is moved, renamed or deleted."
        )
        XCTAssertNil(model.measureLine)
        XCTAssertNil(model.spaceLine)
        XCTAssertFalse(model.spaceIsWarning)
        XCTAssertFalse(model.canContinue)
    }

    func testDestinationStepCopyForFolderAndApplePhotos() {
        let folder = destinationModel(kind: .folder)
        XCTAssertEqual(folder.title, "Where should the organized copy go?")
        XCTAssertEqual(
            folder.body,
            "Chronoframe builds a new, organized copy there. Your originals stay exactly where they are."
        )
        XCTAssertEqual(folder.primaryTitle, "Look at My Photos")

        let photos = destinationModel(kind: .applePhotos)
        XCTAssertEqual(photos.title, "Where should the organized copy go?")
        XCTAssertEqual(
            photos.body,
            "Chronoframe copies your photos out of Apple Photos into this folder. Your Photos library is never changed."
        )
        XCTAssertEqual(photos.primaryTitle, "Choose Photos to Copy")
        XCTAssertNil(photos.measureLine)
    }

    func testMeasureLineStates() {
        XCTAssertEqual(destinationModel(isMeasuring: true).measureLine, "Measuring your folder…")

        let complete = FolderSizeEstimate(fileCount: 12_345, totalBytes: 48_000_000_000, isComplete: true)
        XCTAssertEqual(
            destinationModel(estimate: complete).measureLine,
            "Your folder holds about \(size(48_000_000_000)) in \(12_345.formatted()) files."
        )

        let single = FolderSizeEstimate(fileCount: 1, totalBytes: 2_000_000, isComplete: true)
        XCTAssertEqual(
            destinationModel(estimate: single).measureLine,
            "Your folder holds about \(size(2_000_000)) in 1 file."
        )

        let partial = FolderSizeEstimate(fileCount: 40, totalBytes: 5_000_000_000, isComplete: false)
        XCTAssertEqual(
            destinationModel(estimate: partial).measureLine,
            "Your folder holds at least \(size(5_000_000_000))."
        )

        XCTAssertEqual(
            destinationModel(estimate: nil).measureLine,
            "Chronoframe could not measure this folder. Space is checked again before copying."
        )

        // Measuring wins over a stale estimate.
        XCTAssertEqual(destinationModel(isMeasuring: true, estimate: complete).measureLine, "Measuring your folder…")
    }

    func testSpaceLineWarnsButNeverBlocks() {
        let estimate = FolderSizeEstimate(fileCount: 900, totalBytes: 80_000_000_000, isComplete: true)
        let tight = destinationModel(destinationPath: "/Archive", estimate: estimate, free: 20_000_000_000)
        XCTAssertEqual(
            tight.spaceLine,
            "\(size(20_000_000_000)) free here, and your folder holds about \(size(80_000_000_000)). It may not all fit. Pick a bigger drive, or continue: the copy pauses safely if space runs out."
        )
        XCTAssertTrue(tight.spaceIsWarning)
        // A shortfall warns; it never stops the person continuing.
        XCTAssertTrue(tight.canContinue)

        let unknown = destinationModel(destinationPath: "/Archive", estimate: estimate, free: nil)
        XCTAssertEqual(unknown.spaceLine, "Free space on this drive is unknown.")
        XCTAssertFalse(unknown.spaceIsWarning)
        XCTAssertTrue(unknown.canContinue)

        XCTAssertNil(destinationModel(destinationPath: "", estimate: estimate, free: 1).spaceLine)
    }

    /// An incomplete estimate is a lower bound, so the shortfall warning says
    /// "at least", matching the measure line above it.
    func testSpaceLineWarningSaysAtLeastForAnIncompleteEstimate() {
        let partial = FolderSizeEstimate(fileCount: 40, totalBytes: 80_000_000_000, isComplete: false)
        let tight = destinationModel(destinationPath: "/Archive", estimate: partial, free: 20_000_000_000)
        XCTAssertEqual(
            tight.spaceLine,
            "\(size(20_000_000_000)) free here, and your folder holds at least \(size(80_000_000_000)). It may not all fit. Pick a bigger drive, or continue: the copy pauses safely if space runs out."
        )
        XCTAssertTrue(tight.spaceIsWarning)
        XCTAssertTrue(tight.canContinue)
    }

    func testSpaceLineSaysEstimate() {
        let estimate = FolderSizeEstimate(fileCount: 900, totalBytes: 10_000_000_000, isComplete: true)
        let roomy = destinationModel(destinationPath: "/Archive", estimate: estimate, free: 500_000_000_000)
        XCTAssertEqual(
            roomy.spaceLine,
            "\(size(500_000_000_000)) free here. That is enough for about \(size(10_000_000_000)) (estimate, checked again when the copy starts)."
        )
        XCTAssertFalse(roomy.spaceIsWarning)

        // No estimate, or Apple Photos: free space only.
        let unmeasured = destinationModel(destinationPath: "/Archive", estimate: nil, free: 500_000_000_000)
        XCTAssertEqual(unmeasured.spaceLine, "\(size(500_000_000_000)) free here.")
        let photos = destinationModel(kind: .applePhotos, destinationPath: "/Archive", estimate: estimate, free: 500_000_000_000)
        XCTAssertEqual(photos.spaceLine, "\(size(500_000_000_000)) free here.")
        XCTAssertFalse(photos.spaceIsWarning)

        // While measuring, a stale estimate is not used.
        let measuring = destinationModel(destinationPath: "/Archive", isMeasuring: true, estimate: estimate, free: 1)
        XCTAssertEqual(measuring.spaceLine, "\(size(1)) free here.")
        XCTAssertFalse(measuring.spaceIsWarning)
    }

    // MARK: Free space belongs to one destination

    func testFreeSpaceFigureIsDroppedWhenTheDestinationChanges() {
        var model = destinationModel(destinationPath: "/Archive A")
        model.recordDestinationFreeBytes(20_000_000_000, for: "/Archive A")
        XCTAssertEqual(model.spaceLine, "\(size(20_000_000_000)) free here.")

        // The person picks another folder: until it is measured the old figure must not be shown.
        model.destinationPath = "/Archive B"
        XCTAssertNil(model.destinationFreeBytes)
        XCTAssertEqual(model.spaceLine, "Free space on this drive is unknown.")

        model.recordDestinationFreeBytes(500_000_000_000, for: "/Archive B")
        XCTAssertEqual(model.destinationFreeBytes, 500_000_000_000)
        XCTAssertEqual(model.spaceLine, "\(size(500_000_000_000)) free here.")
    }

    func testFreeSpaceFigureNeverWarnsAgainstTheWrongDrive() {
        let estimate = FolderSizeEstimate(fileCount: 900, totalBytes: 80_000_000_000, isComplete: true)
        var model = destinationModel(destinationPath: "/Small", estimate: estimate)
        model.recordDestinationFreeBytes(1_000_000_000, for: "/Small")
        XCTAssertTrue(model.spaceIsWarning)

        model.destinationPath = "/Big"
        XCTAssertFalse(model.spaceIsWarning)
    }

    func testClearingFreeSpaceForgetsTheFigure() {
        var model = destinationModel(destinationPath: "/Archive", free: 5_000_000_000)
        XCTAssertEqual(model.destinationFreeBytes, 5_000_000_000)
        model.clearDestinationFreeBytes()
        XCTAssertNil(model.destinationFreeBytes)
    }

    // MARK: A source added outside the guided screen

    func testASourceAddedFromTheMenuOnTheFirstQuestionEndsGuidedSetup() {
        XCTAssertTrue(GuidedSetupModel.sourceAddedElsewhereEndsGuidedSetup(
            step: .source, isChoosingSource: false, sourcePath: "/Photos", acknowledgedSourcePath: ""
        ))
    }

    /// A drop on the second question sets `didOnboard` (SetupView's onDrop), so a source added from
    /// the menu there ends guided setup too.
    func testASourceAddedFromTheMenuOnTheSecondQuestionEndsGuidedSetup() {
        // The screen moved on with /Photos; the menu then added /Other.
        XCTAssertTrue(GuidedSetupModel.sourceAddedElsewhereEndsGuidedSetup(
            step: .destination, isChoosingSource: false, sourcePath: "/Other", acknowledgedSourcePath: "/Photos"
        ))
        // The screen moved on with Apple Photos (no folder); the menu then added a folder.
        XCTAssertTrue(GuidedSetupModel.sourceAddedElsewhereEndsGuidedSetup(
            step: .destination, isChoosingSource: false, sourcePath: "/Photos", acknowledgedSourcePath: ""
        ))
    }

    func testGuidedSetupKeepsGoingForItsOwnChoiceOrNoSource() {
        // The screen's own picker is advancing the step itself.
        XCTAssertFalse(GuidedSetupModel.sourceAddedElsewhereEndsGuidedSetup(
            step: .source, isChoosingSource: true, sourcePath: "/Photos", acknowledgedSourcePath: ""
        ))
        // On the second question the source the screen itself chose is not an outside change, even if
        // the store's update is seen after the step has moved on.
        XCTAssertFalse(GuidedSetupModel.sourceAddedElsewhereEndsGuidedSetup(
            step: .destination, isChoosingSource: false, sourcePath: "/Photos", acknowledgedSourcePath: "/Photos"
        ))
        // A source being cleared is not an answer either.
        XCTAssertFalse(GuidedSetupModel.sourceAddedElsewhereEndsGuidedSetup(
            step: .source, isChoosingSource: false, sourcePath: "", acknowledgedSourcePath: ""
        ))
        XCTAssertFalse(GuidedSetupModel.sourceAddedElsewhereEndsGuidedSetup(
            step: .destination, isChoosingSource: false, sourcePath: "", acknowledgedSourcePath: "/Photos"
        ))
    }

    // MARK: Places and continuing

    func testStartingDirectoryForEachPlace() {
        let home = URL(fileURLWithPath: "/Users/someone", isDirectory: true)
        XCTAssertEqual(GuidedSetupModel.startingDirectory(for: .pictures, home: home)?.path, "/Users/someone/Pictures")
        XCTAssertEqual(GuidedSetupModel.startingDirectory(for: .desktop, home: home)?.path, "/Users/someone/Desktop")
        XCTAssertEqual(GuidedSetupModel.startingDirectory(for: .downloads, home: home)?.path, "/Users/someone/Downloads")
        XCTAssertEqual(GuidedSetupModel.startingDirectory(for: .externalDrive, home: home)?.path, "/Volumes")
        XCTAssertNil(GuidedSetupModel.startingDirectory(for: .other, home: home))
        XCTAssertEqual(GuidedSourcePlace.allCases.map(\.rawValue), ["pictures", "desktop", "downloads", "externalDrive", "other"])
    }

    func testCanContinueNeedsDestination() {
        XCTAssertFalse(destinationModel(destinationPath: "").canContinue)
        XCTAssertTrue(destinationModel(destinationPath: "/Archive").canContinue)
        XCTAssertTrue(destinationModel(kind: .applePhotos, destinationPath: "/Archive").canContinue)
        XCTAssertFalse(GuidedSetupModel(step: .source, destinationPath: "/Archive").canContinue)
    }
}

final class GuidedSourcePlaceSymbolTests: XCTestCase {
    /// chronoframe-planning#71: every place carries a distinct, real SF Symbol so the
    /// choices read as choices, not as disabled grey bars.
    func testEveryPlaceHasADistinctSystemSymbol() {
        let names = GuidedSourcePlace.allCases.map(GuidedSourcePlace.symbolName(for:))
        XCTAssertEqual(Set(names).count, GuidedSourcePlace.allCases.count)
        #if canImport(AppKit)
        for name in names {
            XCTAssertNotNil(NSImage(systemSymbolName: name, accessibilityDescription: nil), name)
        }
        #endif
    }
}
