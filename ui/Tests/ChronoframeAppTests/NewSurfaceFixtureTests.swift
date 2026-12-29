#if canImport(ChronoframeAppCore)
import ChronoframeAppCore
#endif
import AppKit
import Foundation
import SwiftUI
import XCTest
@testable import ChronoframeApp

#if CHRONOFRAME_UI_FIXTURES
/// The surfaces that had no fixture: the camera-clock sheet, a Deduplicate review with a
/// protected folder, "See Every File…" and Find a Photo. Each is laid out at the smallest window,
/// in a large one, and in German (chronoframe-planning#165, item 9).
@MainActor
final class NewSurfaceFixtureTests: XCTestCase {
    private enum Surface: CaseIterable {
        case cameraClockSheet, protectedReview, everyFileSheet, findAPhoto

        var scenario: UITestScenario {
            switch self {
            case .cameraClockSheet: return .cameraClockSheet
            case .protectedReview: return .deduplicateReviewProtected
            case .everyFileSheet: return .seeEveryFile
            case .findAPhoto: return .findAPhoto
            }
        }

        /// Something only the fixture's own records put on the screen.
        var content: String {
            switch self {
            case .cameraClockSheet: return "IMG_20260401_101010.jpg"
            case .protectedReview: return "Family Originals"
            case .everyFileSheet, .findAPhoto: return "IMG_20260401_101010.jpg"
            }
        }

        /// A screen beside the sidebar, or a sheet over the whole window.
        var isSheet: Bool {
            self == .cameraClockSheet || self == .everyFileSheet
        }
    }

    func testEachSurfaceFitsTheSmallestWindow() async throws {
        for surface in Surface.allCases {
            try await assertFits(surface, language: "en")
        }
    }

    func testEachGermanSurfaceFitsTheSmallestWindow() async throws {
        try requireCompiledGermanStrings()
        for surface in Surface.allCases {
            try await assertFits(surface, language: "de")
        }
    }

    func testEachSurfaceShowsItsContentInALargeWindow() async throws {
        for surface in Surface.allCases {
            let view = try await view(for: surface)
            let screen = HeadlessScreen(view, size: NSSize(width: 2560, height: 1440))
            defer { screen.close() }
            let texts = await screen.texts(saying: surface.content)
            XCTAssertTrue(texts.contains { $0.contains(surface.content) }, "\(surface): \(texts)")
        }
    }

    /// The review reads the folder list again when it appears, so the fixture's protected folder
    /// has to exist and be in the list the app state reads, not only in the scan.
    func testTheProtectedFixtureKeepsItsProtectionAfterTheListIsReadAgain() async throws {
        let appState = try await loaded(.protectedReview)
        let store = appState.deduplicateSessionStore

        appState.refreshDeduplicateFolderRules()

        let group = try XCTUnwrap(store.clusters.first { $0.kind == .burst })
        XCTAssertTrue(store.isKeptByProtection(path: group.members[0].path))
        XCTAssertFalse(store.isKeptByProtection(path: group.members[1].path))
        XCTAssertNil(store.protectionBlock)
    }

    /// The finished-copy fixtures come from a real copy, so their record says what happened.
    func testTheFinishedCopyFixtureIsARealCopy() async throws {
        let appState = try await loaded(.everyFileSheet)
        let metrics = try XCTUnwrap(appState.runSessionStore.summary?.metrics)
        XCTAssertEqual(metrics.discoveredCount, 4)
        XCTAssertEqual(metrics.alreadyInDestinationCount, 1)
        XCTAssertEqual(metrics.duplicateCount, 1)
        XCTAssertEqual(metrics.copiedCount, 3)
    }

    // MARK: - The surfaces

    private func loaded(_ surface: Surface) async throws -> AppState {
        let appState = UITestAppStateFactory.make(scenario: surface.scenario)
        let ready = await waitForCondition(timeoutNanoseconds: 15_000_000_000) {
            switch surface {
            case .cameraClockSheet:
                return appState.runSessionStore.status == .dryRunFinished && !appState.previewReviewStore.items.isEmpty
            case .protectedReview:
                return appState.deduplicateSessionStore.status == .readyToReview
            case .everyFileSheet:
                return appState.runSessionStore.status == .finished
                    && appState.runSessionStore.summary?.artifacts.outcomeRecordPath != nil
            case .findAPhoto:
                return !appState.mediaLookupStore.hits.isEmpty
            }
        }
        XCTAssertTrue(ready, "\(surface) never finished loading: \(appState.runSessionStore.lastErrorMessage ?? "")")
        return appState
    }

    private func view(for surface: Surface) async throws -> AnyView {
        let appState = try await loaded(surface)
        switch surface {
        case .cameraClockSheet:
            return AnyView(BatchClockSheet(
                items: appState.previewReviewStore.items,
                context: try XCTUnwrap(appState.batchClockContext),
                store: appState.previewReviewStore,
                openSourceScope: { await appState.batchClockSourceAccess() }
            ))
        case .protectedReview:
            return AnyView(RootSplitView.screen(for: appState.selection, appState: appState))
        case .everyFileSheet:
            return AnyView(RunOutcomeDetailSheet(
                appState: appState,
                recordPath: try XCTUnwrap(appState.runSessionStore.summary?.artifacts.outcomeRecordPath),
                accountingLine: nil,
                metrics: appState.runSessionStore.summary?.metrics
            ))
        case .findAPhoto:
            return AnyView(MediaLookupView(
                store: appState.mediaLookupStore,
                historyEntries: appState.historyStore.entries,
                historyDestinationRoot: appState.historyStore.destinationRoot,
                onOpenReceipt: { _ in }
            ))
        }
    }

    private func assertFits(_ surface: Surface, language: String) async throws {
        let view = try await view(for: surface)
        let minimum = NSHostingController(rootView: view.environment(\.locale, Locale(identifier: language)))
            .sizeThatFits(in: .zero)
        let width = surface.isSheet
            ? DesignTokens.Window.mainMinWidth
            : DesignTokens.Window.mainMinWidth - DesignTokens.Sidebar.maxWidth
        XCTAssertLessThanOrEqual(minimum.width, width, "\(surface), \(language): \(minimum)")
        XCTAssertLessThanOrEqual(minimum.height, DesignTokens.Window.mainMinHeight, "\(surface), \(language): \(minimum)")
    }
}
#endif
