#if canImport(ChronoframeAppCore)
import ChronoframeAppCore
#endif
#if canImport(ChronoframeCore)
import ChronoframeCore
#endif
import AppKit
import Foundation
import SwiftUI
import XCTest
@testable import ChronoframeApp

/// Serves one canned outcome so a real `GuardianVerifyStore` can be driven without
/// touching a folder or Application Support.
private final class VerifyViewTestEngine: GuardianVerifyEngine, @unchecked Sendable {
    let outcome: GuardianVerifyOutcome
    let stored: GuardianVerifyStoredCheck?
    init(outcome: GuardianVerifyOutcome, stored: GuardianVerifyStoredCheck? = nil) {
        self.outcome = outcome
        self.stored = stored
    }

    func storedCheck(
        libraryURL: URL,
        libraryIdentity: GuardianLibraryIdentity,
        lastSucceededAt: Date?
    ) async throws -> GuardianVerifyStoredCheck? { stored }

    func verify(
        libraryURL: URL,
        libraryIdentity: GuardianLibraryIdentity,
        isCancelled: @escaping @Sendable () -> Bool
    ) async throws -> GuardianVerifyOutcome { outcome }

    func startTracking(
        libraryURL: URL,
        outcome: GuardianVerifyOutcome,
        libraryIdentity: GuardianLibraryIdentity
    ) async throws -> GuardianVerifyTrackingResult {
        GuardianVerifyTrackingResult(trackedFromReceipts: 0, trackedAsToday: 1, heldForReview: 0, trackedAt: Date())
    }

    func markExpected(
        relativePaths: Set<String>,
        outcome: GuardianVerifyOutcome,
        libraryIdentity: GuardianLibraryIdentity
    ) async throws {}
}

private final class VerifyViewTestSchedule: GuardianSchedulePersisting, @unchecked Sendable {
    func load(for identity: GuardianLibraryIdentity) -> GuardianScheduleState { GuardianScheduleState() }
    func save(_ state: GuardianScheduleState, for identity: GuardianLibraryIdentity) {}
}

@MainActor
final class VerifyViewTests: XCTestCase {
    private let identity = GuardianLibraryIdentity(libraryUUID: "verify-view-tests")
    private let root = FileManager.default.temporaryDirectory
        .appendingPathComponent("verify-view-tests-\(UUID().uuidString)", isDirectory: true)

    override func tearDown() {
        #if DEBUG
        GuardianVerifyCapability.isEnabledOverride = nil
        #endif
        super.tearDown()
    }

    // MARK: Fixtures

    private func finding(_ path: String, _ status: GuardianIntegrityStatus, trust: GuardianTrustState = .trusted) -> GuardianIntegrityFinding {
        GuardianIntegrityFinding(
            relativePath: path,
            status: status,
            trustState: trust,
            observedIdentity: status == .new ? FileIdentity(size: 1, digest: "d-\(path)") : nil,
            observedModificationTime: status == .new ? 1 : nil
        )
    }

    private func outcome(
        findings: [GuardianIntegrityFinding],
        partial: Bool = false,
        receiptMismatchCount: Int = 0
    ) -> GuardianVerifyOutcome {
        let report = GuardianIntegrityReport(
            generatedAt: Date(timeIntervalSince1970: 1_800_000_000),
            libraryRoot: root.path,
            findings: findings,
            partialScan: partial
        )
        let built = GuardianVerifyReportBuilder.build(report: report, manifest: [:], changeLog: GuardianVerifyChangeLog())
        return GuardianVerifyOutcome(
            report: report,
            summary: built.summary,
            rows: built.rows,
            baseline: GuardianVerifyBaseline.plan(report: report, manifest: [:]),
            receiptMatchCount: 0,
            receiptMismatchCount: receiptMismatchCount
        )
    }

    private var mixedOutcome: GuardianVerifyOutcome {
        outcome(findings: [
            finding("a.jpg", .corrupt, trust: .changedPendingReview),
            finding("b.jpg", .modified, trust: .changedPendingReview),
            finding("c.jpg", .missing, trust: .changedPendingReview),
            finding("d.jpg", .unreadable),
            finding("e.jpg", .dataless),
            finding("f.jpg", .new, trust: .unprotected),
            finding("g.jpg", .verified),
        ])
    }

    private func makeStore(_ outcome: GuardianVerifyOutcome) -> GuardianVerifyStore {
        let store = GuardianVerifyStore(
            engine: VerifyViewTestEngine(outcome: outcome),
            schedulePersistence: VerifyViewTestSchedule()
        )
        store.configure(libraryIdentity: identity, libraryURL: root)
        return store
    }

    // MARK: Acceptance

    func testFilterReducesRows() {
        let rows = mixedOutcome.rows
        XCTAssertEqual(rows.count, 6)

        XCTAssertEqual(VerifyView.Filter.all.apply(to: rows).count, 6)
        XCTAssertEqual(VerifyView.Filter.changed.apply(to: rows).map(\.relativePath), ["a.jpg", "b.jpg"])
        XCTAssertEqual(VerifyView.Filter.missing.apply(to: rows).map(\.relativePath), ["c.jpg"])
        XCTAssertEqual(VerifyView.Filter.couldNotCheck.apply(to: rows).map(\.relativePath), ["d.jpg", "e.jpg"])
        XCTAssertEqual(VerifyView.Filter.notTracked.apply(to: rows).map(\.relativePath), ["f.jpg"])

        XCTAssertEqual(VerifyView.Filter.allCases.map(\.title), ["All", "Changed", "Missing", "Couldn't check", "Not tracked"])
    }

    func testTrackingConfirmCountsOnlyFilesRecordedAsToday() {
        let base = outcome(findings: [
            finding("n1.jpg", .new, trust: .unprotected),
            finding("n2.jpg", .new, trust: .unprotected),
            finding("n3.jpg", .new, trust: .unprotected),
        ])
        XCTAssertEqual(VerifyView.recordedAsTodayCount(base), 3)
        let withMismatch = GuardianVerifyOutcome(
            report: base.report,
            summary: base.summary,
            rows: base.rows,
            baseline: base.baseline,
            receiptMatchCount: 0,
            receiptMismatchCount: 1
        )
        XCTAssertEqual(VerifyView.recordedAsTodayCount(withMismatch), 2, "a file that differs from its receipt is not recorded as it is today")
        XCTAssertEqual(VerifyView.recordedAsTodayCount(nil), 0)
    }

    func testTrackedLineCountsEveryTrackedFile() {
        let result = GuardianVerifyTrackingResult(
            trackedFromReceipts: 1,
            trackedAsToday: 2,
            heldForReview: 4,
            trackedAt: Date(timeIntervalSince1970: 1_800_000_000),
            alreadyTracked: 10_000,
            receiptMismatches: 1
        )
        XCTAssertEqual(result.totalTracked, 10_008, "files tracked before this action still count")
    }

    func testOnlyChangedAndMissingRowsAreSelectable() {
        let rows = mixedOutcome.rows
        XCTAssertEqual(VerifyView.selectablePaths(in: rows), ["a.jpg", "b.jpg", "c.jpg"])

        // A selection that reaches for any other row is cut back to the selectable ones.
        let proposed: Set<String> = ["a.jpg", "c.jpg", "d.jpg", "e.jpg", "f.jpg", "not-a-row.jpg"]
        XCTAssertEqual(VerifyView.sanitizedSelection(proposed, rows: rows), ["a.jpg", "c.jpg"])
        XCTAssertTrue(VerifyView.sanitizedSelection(["d.jpg", "f.jpg"], rows: rows).isEmpty)
    }

    func testNoMirrorOrRestoreControlExists() throws {
        let banned = try NSRegularExpression(
            pattern: "mirror|restore|repair|\\bfix",
            options: [.caseInsensitive]
        )
        XCTAssertFalse(VerifyView.controlTitles.isEmpty)
        for title in VerifyView.controlTitles {
            let range = NSRange(title.startIndex..., in: title)
            XCTAssertNil(banned.firstMatch(in: title, range: range), "Control \"\(title)\" names a forbidden action")
        }
        XCTAssertEqual(
            VerifyView.controlTitles,
            [
                "Choose Folder…", "Check Now", "Stop", "Start Tracking This Folder as It Is Today",
                "Mark as Expected…", "Export List…",
            ]
        )
        for identifier in AccessibilityIdentifiers.Verify.all {
            let range = NSRange(identifier.startIndex..., in: identifier)
            XCTAssertNil(banned.firstMatch(in: identifier, range: range), "Identifier \(identifier) names a forbidden action")
        }
    }

    func testStartTrackingShownOnlyWhenEligible() async {
        // No check yet.
        let fresh = makeStore(outcome(findings: []))
        XCTAssertFalse(VerifyView.offersStartTracking(canStartTracking: fresh.canStartTracking, phase: fresh.phase))

        // A complete check with an untracked file.
        let untracked = makeStore(outcome(findings: [finding("new.jpg", .new, trust: .unprotected)]))
        await untracked.verify()
        XCTAssertTrue(untracked.canStartTracking)
        XCTAssertTrue(VerifyView.offersStartTracking(canStartTracking: untracked.canStartTracking, phase: untracked.phase))
        XCTAssertFalse(VerifyView.offersStartTracking(canStartTracking: true, phase: .checking))
        XCTAssertFalse(VerifyView.offersStartTracking(canStartTracking: true, phase: .tracking))

        // Everything already tracked: nothing to offer.
        let tracked = makeStore(outcome(findings: [finding("a.jpg", .verified)]))
        await tracked.verify()
        XCTAssertFalse(VerifyView.offersStartTracking(canStartTracking: tracked.canStartTracking, phase: tracked.phase))

        // An incomplete check never offers it.
        let partial = makeStore(outcome(findings: [finding("new.jpg", .new, trust: .unprotected)], partial: true))
        await partial.verify()
        XCTAssertFalse(VerifyView.offersStartTracking(canStartTracking: partial.canStartTracking, phase: partial.phase))
    }

    /// C-08 A: the scope note is in the not-tracked block and under the summary line.
    func testScopeNoteShownBeforeAndAfterTracking() {
        let untracked = outcome(findings: [finding("new.jpg", .new, trust: .unprotected)])
        let before = VerifyView.stateBlock(hasFolder: true, phase: .idle, outcome: untracked, trackingResult: nil)
        XCTAssertEqual(before, .notTrackedYet)
        XCTAssertTrue(VerifyView.showsScopeNote(in: before))

        let tracked = outcome(findings: [finding("new.jpg", .verified)])
        let after = VerifyView.stateBlock(hasFolder: true, phase: .idle, outcome: tracked, trackingResult: nil)
        XCTAssertEqual(after, .summary)
        XCTAssertTrue(VerifyView.showsScopeNote(in: after))

        // Not in the blocks that have no folder, no check or no summary to sit under.
        let result = GuardianVerifyTrackingResult(trackedFromReceipts: 0, trackedAsToday: 1, heldForReview: 0, trackedAt: Date())
        for block in [VerifyView.StateBlock.noFolder, .empty, .checking, .working, .tracked(result)] {
            XCTAssertFalse(VerifyView.showsScopeNote(in: block))
        }
    }

    // MARK: After a relaunch (chronoframe-planning#136)

    func testStoredCheckShowsUntilThisSessionChecks() {
        let stored = GuardianVerifyStoredCheck(checkedAt: Date(timeIntervalSince1970: 1_800_000_000), changed: 2, missing: 1, awaitingReview: 0)
        func block(phase: GuardianVerifyStore.Phase, outcome: GuardianVerifyOutcome?) -> VerifyView.StateBlock {
            VerifyView.stateBlock(hasFolder: true, phase: phase, outcome: outcome, trackingResult: nil, lastCheck: stored)
        }
        XCTAssertEqual(block(phase: .idle, outcome: nil), .lastCheck(stored))
        XCTAssertEqual(block(phase: .checking, outcome: nil), .checking)
        XCTAssertEqual(block(phase: .idle, outcome: outcome(findings: [finding("a.jpg", .verified)])), .summary)

        XCTAssertEqual(VerifyCopy.storedCheckLines(stored), ["2 files changed", "1 file missing"])
        let clean = GuardianVerifyStoredCheck(checkedAt: stored.checkedAt, changed: 0, missing: 0, awaitingReview: 0)
        XCTAssertEqual(VerifyCopy.storedCheckLines(clean), ["No changed or missing files are waiting for your review."])
        let held = GuardianVerifyStoredCheck(checkedAt: stored.checkedAt, changed: 0, missing: 0, awaitingReview: 1)
        XCTAssertEqual(VerifyCopy.storedCheckLines(held), ["1 file is waiting for your review"])
    }

    func testTheNoteSaysWhatAnIncompleteCheckLeavesOut() {
        let date = Date(timeIntervalSince1970: 1_800_000_000)
        let complete = GuardianVerifyStoredCheck(checkedAt: date, changed: 0, missing: 0, awaitingReview: 0)
        XCTAssertEqual(
            VerifyCopy.storedCheckNote(for: complete),
            "Check Now to compare the files again and list any changes."
        )
        let partial = GuardianVerifyStoredCheck(
            checkedAt: date, changed: 0, missing: 0, awaitingReview: 0, isCompleteCheckDate: false
        )
        XCTAssertEqual(
            VerifyCopy.storedCheckNote(for: partial),
            "Files the last check couldn't read aren't listed. Check Now to compare the files again and list any changes."
        )
    }

    /// The screen itself asks for the stored check when it appears.
    func testTheScreenLoadsTheStoredCheckWhenItAppears() async {
        let stored = GuardianVerifyStoredCheck(checkedAt: Date(timeIntervalSince1970: 1_800_000_000), changed: 0, missing: 0, awaitingReview: 0)
        let store = GuardianVerifyStore(
            engine: VerifyViewTestEngine(outcome: outcome(findings: []), stored: stored),
            schedulePersistence: VerifyViewTestSchedule()
        )
        store.configure(libraryIdentity: identity, libraryURL: root)
        let appState = AppStateHarness().makeAppState(performInitialBootstrap: false)
        let window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 700, height: 700),
            styleMask: [.titled], backing: .buffered, defer: false
        )
        window.isReleasedWhenClosed = false
        window.contentView = NSHostingView(rootView: VerifyView(appState: appState, store: store))
        window.layoutIfNeeded()

        let loaded = await waitForCondition(timeoutNanoseconds: 3_000_000_000) { store.lastCheck != nil }

        XCTAssertTrue(loaded)
        XCTAssertEqual(store.lastCheck, stored)
        window.contentView = nil
    }

    // MARK: Layout

    /// Regression (chronoframe-planning#78): a wrapping line pinned with
    /// `fixedSize(horizontal: false, vertical: true)` is measured at zero width when the
    /// window works out its minimum size, so it reported thousands of points of height.
    /// The split view honoured that, pushed the sidebar and Verify outside the window, and
    /// a check of a folder with files showed only blank table rows. Every state that shows
    /// wrapping text must still fit the main window at its smallest.
    func testEveryResultStateFitsTheMainWindowAtItsSmallest() async {
        let untracked = (0..<32).map { finding("2024/06/IMG_\($0).jpg", .new, trust: .unprotected) }
        let appState = AppStateHarness().makeAppState(performInitialBootstrap: false)

        let checks: [(String, GuardianVerifyOutcome)] = [
            // Not tracked yet, with the copy-receipt mismatch line.
            ("not tracked yet", outcome(findings: untracked, receiptMismatchCount: 3)),
            // Changed and missing files bring the advice line.
            ("changed and missing", mixedOutcome),
            // An incomplete check brings the status message.
            ("incomplete check", outcome(findings: untracked, partial: true)),
        ]
        for (name, checked) in checks {
            let store = makeStore(checked)
            await store.verify()
            XCTAssertNotNil(store.outcome, name)
            assertFitsMainWindow(VerifyView(appState: appState, store: store), name)
        }

        // After a relaunch: the stored check, with no outcome.
        let relaunched = GuardianVerifyStore(
            engine: VerifyViewTestEngine(
                outcome: mixedOutcome,
                stored: GuardianVerifyStoredCheck(checkedAt: Date(), changed: 3, missing: 2, awaitingReview: 1)
            ),
            schedulePersistence: VerifyViewTestSchedule()
        )
        relaunched.configure(libraryIdentity: identity, libraryURL: root)
        await relaunched.loadLastCheck()
        XCTAssertNotNil(relaunched.lastCheck)
        assertFitsMainWindow(VerifyView(appState: appState, store: relaunched), "after a relaunch")

        // Right after tracking starts: the tracked line, with no outcome.
        let store = makeStore(outcome(findings: untracked))
        await store.verify()
        await store.startTracking()
        XCTAssertNotNil(store.trackingResult)
        XCTAssertNil(store.outcome)
        assertFitsMainWindow(VerifyView(appState: appState, store: store), "tracked")
    }

    /// In German the Start Tracking title doesn't fit beside the other buttons at the
    /// smallest window size, and it was cut off before its verb. The row takes two lines there.
    func testGermanActionRowWrapsInsteadOfCuttingOffATitle() async throws {
        try requireCompiledGermanStrings()
        let appState = AppStateHarness().makeAppState(performInitialBootstrap: false)
        let store = makeStore(outcome(findings: [finding("a.jpg", .new, trust: .unprotected)]))
        await store.verify()
        XCTAssertTrue(VerifyView.offersStartTracking(canStartTracking: store.canStartTracking, phase: store.phase))
        let view = VerifyView(appState: appState, store: store)
        func size(_ content: some View, width: CGFloat) -> CGSize {
            NSHostingController(rootView: content.environment(\.locale, Locale(identifier: "de")))
                .sizeThatFits(in: CGSize(width: width, height: 1_000))
        }

        // The smallest window beside the widest sidebar, less the screen's 24pt padding.
        let smallest = DesignTokens.Window.mainMinWidth - DesignTokens.Sidebar.maxWidth - 48
        let oneLine = size(view.actionRow, width: 2_000)
        let wrapped = size(view.actionRow, width: smallest)
        XCTAssertGreaterThan(wrapped.height, oneLine.height * 1.5, "one line \(oneLine), wrapped \(wrapped)")
        // The wider line at its full width, so nothing in it is cut off.
        let firstLine = size(view.checkActionsLine.fixedSize(), width: smallest)
        XCTAssertLessThanOrEqual(firstLine.width, smallest)
        // The German title was really measured, not the English one.
        let english = NSHostingController(
            rootView: view.checkActionsLine.fixedSize().environment(\.locale, Locale(identifier: "en"))
        ).sizeThatFits(in: CGSize(width: smallest, height: 1_000))
        XCTAssertNotEqual(firstLine.width, english.width)
    }

    // MARK: Findings columns (chronoframe-planning#123)

    /// The reason a file is listed wraps to two lines at most in both languages, even
    /// with the Status column at its narrowest, and the dates and their headers fit
    /// the date columns, so none of them is cut off.
    func testFindingsColumnsFitTheReasonsAndDatesInEnglishAndGerman() throws {
        let german = try germanAppBundle()
        let reasons = [
            VerifyCopy.detailCorrupt, VerifyCopy.detailModified, VerifyCopy.detailMissing,
            VerifyCopy.detailUnreadable, VerifyCopy.detailDataless,
            VerifyCopy.detailChangedDuringScan, VerifyCopy.detailNew,
        ]
        let cellInset: CGFloat = 16
        let status = VerifyFindingsColumn.status.width
        let label = NSFont.systemFont(ofSize: DesignTokens.Typography.TypeStyle.label.baseSize, weight: .medium)
        for reason in reasons {
            for text in [reason, german.localizedString(forKey: reason, value: nil, table: nil)] {
                XCTAssertLessThanOrEqual(lines(text, font: label, width: status.min - cellInset), 2, text)
            }
        }

        let body = NSFont.systemFont(ofSize: DesignTokens.Typography.TypeStyle.body.baseSize)
        let columns: [(VerifyFindingsColumn, String)] = [
            (.lastVerified, VerifyCopy.lastVerifiedColumn), (.changeFound, VerifyCopy.changeFoundColumn),
        ]
        // The longest abbreviated month in either language, on a two-digit day and hour.
        let date = Date(timeIntervalSince1970: 1_790_769_540)
        for (column, header) in columns {
            let room = column.width.ideal
            for locale in [Locale(identifier: "en_US"), Locale(identifier: "de_DE")] {
                for line in VerifyCopy.dateLines(date, locale: locale) {
                    XCTAssertEqual(lines(line, font: body, width: room), 1, line)
                }
            }
            for text in [header, german.localizedString(forKey: header, value: nil, table: nil)] {
                XCTAssertEqual(lines(text, font: body, width: room), 1, text)
            }
        }

        // A file path wraps onto a second line, so its name isn't lost.
        let path = "2023/01/08/2023-01-08_001.JPG"
        XCTAssertLessThanOrEqual(lines(path, font: body, width: VerifyFindingsColumn.file.width.ideal), 2)

        // The table doesn't shrink a column below its ideal width, so the ideals, with
        // the space AppKit adds around the columns, fit the narrowest window beside
        // the widest sidebar. Anything wider scrolls sideways.
        let table = DesignTokens.Window.mainMinWidth - DesignTokens.Sidebar.maxWidth - 48
        let spacing: CGFloat = 80
        XCTAssertLessThanOrEqual(VerifyFindingsColumn.allCases.map(\.width.ideal).reduce(0, +) + spacing, table)
    }

    /// The tooltip and VoiceOver get the whole status, which the cell may wrap.
    func testFindingsCellTextCarriesTheFullStatusAndDate() {
        XCTAssertEqual(
            VerifyCopy.statusText(kind: .changed, status: .corrupt),
            "Changed. Content changed, date unchanged"
        )
        XCTAssertEqual(VerifyCopy.statusText(kind: .missing, status: .missing), "Missing", "never said twice")
        XCTAssertEqual(VerifyCopy.dateLines(nil), ["Never"])
        XCTAssertEqual(VerifyCopy.dateLines(Date(timeIntervalSince1970: 1_800_000_000)).count, 2)
    }

    // MARK: Whole file names (chronoframe-planning#147)

    /// The name gets its own line, so it never wraps inside the extension; the folder
    /// goes underneath.
    func testFindingsFileCellPutsTheNameOnItsOwnLine() {
        let nested = VerifyCopy.fileLines("2024/06/2024-06-14_003.JPG")
        XCTAssertEqual(nested.name, "2024-06-14_003.JPG")
        XCTAssertEqual(nested.folder, "2024/06")

        let topLevel = VerifyCopy.fileLines("IMG_0001.HEIC")
        XCTAssertEqual(topLevel.name, "IMG_0001.HEIC")
        XCTAssertNil(topLevel.folder)
    }

    /// An organized library's names fit the File column even at its narrowest.
    func testFindingsFileColumnHoldsAnOrganizedFileNameOnOneLine() {
        let body = NSFont.systemFont(ofSize: DesignTokens.Typography.TypeStyle.body.baseSize)
        for name in ["2024-06-14_003.JPG", "2024-06-14_012.HEIC", "Unknown_001.HEIC"] {
            XCTAssertEqual(lines(name, font: body, width: VerifyFindingsColumn.file.width.ideal - 8), 1, name)
        }
    }

    /// A reason that only says the status again is left out of the cell, the tooltip
    /// and VoiceOver.
    func testFindingsStatusIsNeverSaidTwice() {
        XCTAssertNil(VerifyCopy.reason(kind: .missing, status: .missing))
        XCTAssertNil(VerifyCopy.reason(kind: .notTracked, status: .new))
        XCTAssertEqual(VerifyCopy.reason(kind: .changed, status: .corrupt), "Content changed, date unchanged")
        XCTAssertEqual(VerifyCopy.reason(kind: .couldNotCheck, status: .dataless), "Not downloaded from iCloud")
        XCTAssertEqual(VerifyCopy.statusText(kind: .notTracked, status: .new), "Not tracked")
    }

    /// The summary line and the table column say "last checked" the same way in German.
    func testGermanSaysLastCheckedOneWay() throws {
        let german = try germanAppBundle()
        let column = german.localizedString(forKey: VerifyCopy.lastVerifiedColumn, value: nil, table: nil)
        let summary = german.localizedString(forKey: VerifyCopy.lastCheckedTemplate, value: nil, table: nil)
        XCTAssertEqual(column, "Zuletzt geprüft")
        XCTAssertEqual(summary, "Zuletzt geprüft: %@")
    }

    private func lines(_ text: String, font: NSFont, width: CGFloat) -> Int {
        let line = NSLayoutManager().defaultLineHeight(for: font)
        let height = (text as NSString).boundingRect(
            with: NSSize(width: width, height: 1_000),
            options: [.usesLineFragmentOrigin, .usesFontLeading],
            attributes: [.font: font]
        ).height
        return Int((height / line).rounded())
    }

    private func assertFitsMainWindow(_ view: VerifyView, _ name: String, line: UInt = #line) {
        let minimum = NSHostingController(rootView: view).sizeThatFits(in: .zero)
        XCTAssertLessThanOrEqual(
            minimum.height, DesignTokens.Window.mainMinHeight,
            "\(name) minimum size \(minimum)", line: line
        )
    }

    // MARK: Fixture scenario

    #if CHRONOFRAME_UI_FIXTURES
    /// The `verifyFindings` UI-test scenario: Verify selected, after a check of a
    /// tracked folder that found one of every kind of row, on a neutral path.
    func testVerifyFindingsScenarioShowsEveryKindOfRow() async {
        let appState = UITestAppStateFactory.make(scenario: .verifyFindings)
        let store = appState.verifyStore
        XCTAssertEqual(appState.selection, .verify)
        let checked = await waitForCondition(timeoutNanoseconds: 2_000_000_000) { store.outcome != nil }
        XCTAssertTrue(checked)
        guard let outcome = store.outcome else { return }

        XCTAssertEqual(store.libraryURL?.path, "/Volumes/Archive/Chronoframe Library")
        XCTAssertEqual(store.phase, .idle)
        XCTAssertEqual(
            VerifyView.stateBlock(hasFolder: true, phase: store.phase, outcome: outcome, trackingResult: nil),
            .summary
        )
        let summary = outcome.summary
        XCTAssertEqual(
            [summary.unchanged, summary.changed, summary.missing, summary.couldNotCheck, summary.notTracked],
            [UITestVerifyFixture.unchangedCount, 2, 1, 2, 2]
        )
        XCTAssertEqual(Set(outcome.rows.map(\.kind)), [.changed, .missing, .couldNotCheck, .notTracked])
        // Changed and missing rows carry both dates; the rest were never flagged.
        for row in outcome.rows where row.kind == .changed || row.kind == .missing {
            XCTAssertEqual(row.lastVerifiedAt, UITestVerifyFixture.lastVerifiedAt, row.relativePath)
            XCTAssertEqual(row.foundAt, UITestVerifyFixture.firstFoundAt, row.relativePath)
        }
        XCTAssertTrue(VerifyView.offersStartTracking(canStartTracking: store.canStartTracking, phase: store.phase))
    }

    /// The table has no visible title, so VoiceOver needs a spoken one
    /// (chronoframe-planning#150).
    func testFindingsTableHasASpokenLabel() async throws {
        // SwiftUI fills in accessibility values only while an assistive app is asking,
        // and only for a window that is on screen (parked here outside every display).
        let assistive = NSAccessibility.Attribute(rawValue: "AXEnhancedUserInterface")
        NSApplication.shared.accessibilitySetValue(true as NSNumber, forAttribute: assistive)
        defer { NSApplication.shared.accessibilitySetValue(false as NSNumber, forAttribute: assistive) }

        let appState = UITestAppStateFactory.make(scenario: .verifyFindings)
        let window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 1024, height: 740),
            styleMask: [.titled], backing: .buffered, defer: false
        )
        window.isReleasedWhenClosed = false
        defer { window.close() }
        window.contentView = NSHostingView(rootView: VerifyView(appState: appState))
        window.orderFrontRegardless()
        window.setFrameOrigin(NSPoint(x: -5000, y: -5000))

        func table(in element: Any?, depth: Int = 0) -> NSTableView? {
            if let found = element as? NSTableView { return found }
            guard depth < 12, let element = element as? NSAccessibilityProtocol else { return nil }
            return (element.accessibilityChildren() ?? []).lazy.compactMap { table(in: $0, depth: depth + 1) }.first
        }
        var found: NSTableView?
        _ = await waitForCondition(timeoutNanoseconds: 5_000_000_000) {
            window.layoutIfNeeded()
            found = table(in: window.contentView)
            return found?.accessibilityIdentifier() == AccessibilityIdentifiers.Verify.findingsTable
        }
        let findings = found
        try XCTSkipUnless(
            findings?.accessibilityIdentifier() == AccessibilityIdentifiers.Verify.findingsTable,
            "SwiftUI publishes no accessibility values in this session"
        )
        XCTAssertEqual(findings?.accessibilityLabel(), AppLocalization.string(VerifyCopy.findingsTableLabel))
    }
    #endif

    // MARK: Supporting behavior

    func testTrackingLineShownOnlyWhileThereIsNoOutcome() async {
        let tracking = GuardianVerifyTrackingResult(trackedFromReceipts: 1, trackedAsToday: 2, heldForReview: 0, trackedAt: Date())
        let checked = outcome(findings: [finding("a.jpg", .verified)])

        XCTAssertEqual(
            VerifyView.stateBlock(hasFolder: false, phase: .noFolder, outcome: nil, trackingResult: nil),
            .noFolder
        )
        XCTAssertEqual(
            VerifyView.stateBlock(hasFolder: true, phase: .idle, outcome: nil, trackingResult: tracking),
            .tracked(tracking)
        )
        // After the next check the line is gone (D-GVF-125).
        XCTAssertEqual(
            VerifyView.stateBlock(hasFolder: true, phase: .idle, outcome: checked, trackingResult: tracking),
            .summary
        )
        XCTAssertEqual(
            VerifyView.stateBlock(hasFolder: true, phase: .checking, outcome: nil, trackingResult: nil),
            .checking
        )
        XCTAssertEqual(
            VerifyView.stateBlock(hasFolder: true, phase: .idle, outcome: nil, trackingResult: nil),
            .empty
        )
        XCTAssertEqual(
            VerifyView.stateBlock(
                hasFolder: true, phase: .idle,
                outcome: outcome(findings: [finding("n.jpg", .new, trust: .unprotected)]),
                trackingResult: nil
            ),
            .notTrackedYet
        )
    }

    func testSidebarShowsProgressOnlyWhileChecking() {
        XCTAssertTrue(SidebarView.showsVerifyProgress(phase: .checking))
        XCTAssertFalse(SidebarView.showsVerifyProgress(phase: .idle))
        XCTAssertFalse(SidebarView.showsVerifyProgress(phase: .tracking))
        XCTAssertFalse(SidebarView.showsVerifyProgress(phase: .noFolder))
    }
}
