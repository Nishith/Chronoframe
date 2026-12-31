import AppKit
import SwiftUI

extension View {
    /// Marks a control so a layout test can measure where it ended up and whether
    /// anything cuts it off. Does nothing in shipping builds.
    @ViewBuilder
    func layoutProbe(_ name: LayoutProbeName) -> some View {
        #if CHRONOFRAME_UI_FIXTURES
        background(LayoutProbeMarker(name: name))
        #else
        self
        #endif
    }
}

enum LayoutProbeName: String, CaseIterable {
    case deduplicateDetail
    case deduplicateClusterList
    case deduplicateFilter
    case deduplicateDecision
    case deduplicateProtectFolder
    case deduplicateCompare
    case deduplicateAcceptAndNext
    case deduplicateCommitFooter
    case deduplicateStartScan
    case deduplicateWarningBanner
    case deduplicateSelectedFile
    case deduplicateGroupCaption
    case previewReviewUseAlternativeDate
    case previewReviewKeepDate
}

#if CHRONOFRAME_UI_FIXTURES
/// An AppKit view behind the marked control, the same size as it, so a test can
/// read its frame through `NSSplitView` and `NSScrollView` boundaries.
final class LayoutProbeView: NSView {
    var name: LayoutProbeName?

    override func hitTest(_ point: NSPoint) -> NSView? { nil }
    override func isAccessibilityElement() -> Bool { false }
}

private struct LayoutProbeMarker: NSViewRepresentable {
    let name: LayoutProbeName

    func makeNSView(context: Context) -> LayoutProbeView {
        let view = LayoutProbeView()
        view.name = name
        return view
    }

    func updateNSView(_ view: LayoutProbeView, context: Context) {
        view.name = name
    }
}
#endif
