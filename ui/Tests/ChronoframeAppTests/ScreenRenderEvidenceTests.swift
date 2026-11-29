import AppKit
import SwiftUI
import XCTest
#if canImport(ChronoframeAppCore)
import ChronoframeAppCore
#endif
#if canImport(ChronoframeCore)
import ChronoframeCore
#endif
@testable import ChronoframeApp

/// Offscreen renders of screens from fixture states, for the orchestrator to look
/// at (D-FRX-22). They assert only that a file was written and are never a
/// pass/fail check on appearance. Without `.tmp/frx-evidence/.enabled` every test
/// skips, so CI skips. Output is not committed.
@MainActor
final class ScreenRenderEvidenceTests: XCTestCase {
    /// `<repo root>/.tmp/frx-evidence`, derived from this file's path:
    /// `<repo root>/ui/Tests/ChronoframeAppTests/ScreenRenderEvidenceTests.swift`.
    private var evidenceDirectory: String {
        URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .appendingPathComponent(".tmp/frx-evidence")
            .path
    }

    private func requireEvidenceMarker() throws {
        try XCTSkipUnless(FileManager.default.fileExists(atPath: evidenceDirectory + "/.enabled"))
    }

    private func render<V: View>(_ view: V, name: String, size: NSSize = NSSize(width: 1360, height: 920)) async throws {
        let hosting = NSHostingView(rootView: view
            .frame(width: size.width, height: size.height)
            .background(Color(nsColor: .windowBackgroundColor)))
        let window = NSWindow(contentRect: NSRect(origin: .zero, size: size), styleMask: [.borderless], backing: .buffered, defer: false)
        window.contentView = hosting
        hosting.layoutSubtreeIfNeeded()
        try await Task.sleep(nanoseconds: 1_500_000_000)
        let bitmap = try XCTUnwrap(hosting.bitmapImageRepForCachingDisplay(in: hosting.bounds))
        hosting.cacheDisplay(in: hosting.bounds, to: bitmap)
        let data = try XCTUnwrap(bitmap.representation(using: .png, properties: [:]))
        try data.write(to: URL(fileURLWithPath: evidenceDirectory).appendingPathComponent(name + ".png"))
    }

    private func assertWritten(_ name: String, file: StaticString = #filePath, line: UInt = #line) {
        let path = evidenceDirectory + "/" + name + ".png"
        XCTAssertTrue(FileManager.default.fileExists(atPath: path), "Expected \(path) to be written", file: file, line: line)
    }

    func testRenderPreviewOverAllowance() async throws {
        try requireEvidenceMarker()
        let appState = UITestAppStateFactory.make(scenario: .runPreviewOverAllowance)
        try await render(RootSplitView(appState: appState), name: "m1-preview-over-allowance")
        assertWritten("m1-preview-over-allowance")
    }

    func testRenderPreviewWithPhotosAndLayout() async throws {
        try requireEvidenceMarker()
        let appState = UITestAppStateFactory.make(scenario: .runPreviewOverAllowance)
        // Tall frame: the preview is a scroll view, and the selected month, the folder
        // picture and the Details disclosure sit below the first screen.
        try await render(
            RootSplitView(appState: appState),
            name: "m3-preview-photos-layout",
            size: NSSize(width: 1360, height: 2400)
        )
        assertWritten("m3-preview-photos-layout")
    }

    func testRenderCopyComplete() async throws {
        try requireEvidenceMarker()
        let appState = UITestAppStateFactory.make(scenario: .runCopyComplete)
        try await render(RootSplitView(appState: appState), name: "m1-copy-complete")
        assertWritten("m1-copy-complete")
    }

    func testRenderUnlockSheetOrganize() async throws {
        try requireEvidenceMarker()
        let store = await makeEntitlementStore()
        try await render(
            UnlockSheet(
                refusal: .allowanceSpent(TrialRefusal(meter: .organize, requested: 250, remaining: 0)),
                entitlementStore: store, onUnlocked: {}, onDismiss: {}
            ),
            name: "m1-unlock-organize", size: NSSize(width: 460, height: 560)
        )
        assertWritten("m1-unlock-organize")
    }

    func testRenderUnlockSheetDedupe() async throws {
        try requireEvidenceMarker()
        let store = await makeEntitlementStore()
        try await render(
            UnlockSheet(
                refusal: .allowanceSpent(TrialRefusal(meter: .dedupe, requested: 25, remaining: 0)),
                entitlementStore: store, onUnlocked: {}, onDismiss: {}
            ),
            name: "m1-unlock-dedupe", size: NSSize(width: 460, height: 560)
        )
        assertWritten("m1-unlock-dedupe")
    }

    func testRenderDeduplicateLanes() async throws {
        try requireEvidenceMarker()
        let appState = UITestAppStateFactory.make(scenario: .deduplicateReviewLanes)
        try await render(
            RootSplitView(appState: appState),
            name: "m2-deduplicate-lanes",
            size: NSSize(width: 1180, height: 820)
        )
        assertWritten("m2-deduplicate-lanes")
    }

    func testRenderGuidedSource() async throws {
        try requireEvidenceMarker()
        let appState = UITestAppStateFactory.make(scenario: .guidedFirstRun)
        // A constant binding: the render must never read or write the real `didOnboard` default.
        try await render(
            SetupView(appState: appState, didOnboard: .constant(false)),
            name: "m3-guided-source",
            size: NSSize(width: 1180, height: 820)
        )
        assertWritten("m3-guided-source")
    }

    func testRenderGuidedDestination() async throws {
        try requireEvidenceMarker()
        let appState = UITestAppStateFactory.make(scenario: .guidedFirstRun)
        // Temporary folders stand in for the person's: no panel opens and no real folder is read.
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("guided-render-\(UUID().uuidString)", isDirectory: true)
        let source = root.appendingPathComponent("Pictures", isDirectory: true)
        let destination = root.appendingPathComponent("Organized", isDirectory: true)
        try FileManager.default.createDirectory(at: source, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: destination, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        appState.setupStore.sourcePath = source.path
        appState.setupStore.destinationPath = destination.path

        let model = GuidedSetupModel(
            step: .destination,
            sourceKind: .folder,
            sourcePath: source.path,
            destinationPath: destination.path,
            isMeasuring: false,
            estimate: FolderSizeEstimate(fileCount: 18_452, totalBytes: 96_400_000_000, isComplete: true),
            destinationFreeBytes: 412_000_000_000
        )
        try await render(
            GuidedSetupView(appState: appState, didOnboard: .constant(false), fixedModel: model).darkroom(),
            name: "m3-guided-destination",
            size: NSSize(width: 1180, height: 820)
        )
        assertWritten("m3-guided-destination")
    }

    private func makeEntitlementStore() async -> EntitlementStore {
        let store = EntitlementStore(
            storeKit: EvidenceStore(),
            appTransactionClient: EvidenceTransaction(),
            defaults: .standard
        )
        await store.loadProduct()
        return store
    }
}

private struct EvidenceStore: StoreKitClient {
    func product(for productID: String) async -> StoreProductInfo? {
        StoreProductInfo(productID: productID, displayName: "Chronoframe Unlock", displayPrice: "$14.99")
    }
    func ownedProducts() async -> Result<[OwnedProduct], EntitlementLookupFailure> { .success([]) }
    func purchase(productID: String) async -> PurchaseOutcome { .userCancelled }
    func sync() async throws {}
    func transactionUpdates() -> AsyncStream<Void> { AsyncStream { $0.finish() } }
}

private struct EvidenceTransaction: AppTransactionClient {
    func appTransaction() async -> Result<AppTransactionInfo, EntitlementLookupFailure> { .failure(.unavailable) }
}
