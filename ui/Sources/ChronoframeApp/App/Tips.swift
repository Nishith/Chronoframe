import SwiftUI
import TipKit

/// Discoverability tips surfaced via TipKit (macOS 14+).
///
/// Copy lives in `TipCopy` as plain strings so it can be asserted in unit tests
/// without rendering SwiftUI `Text`. The `Tip` conformances below are thin
/// wrappers that build their `Text`/`Image` from that copy.
enum TipCopy {
    enum TimelineScrubbing {
        static let title = "Scrub the timeline"
        static let message = "Drag across the run timeline to peek at the frames being copied at any point in the transfer."
        static let symbol = "hand.draw"
    }

    enum AcceptSafeSuggestions {
        static let title = "Accept identical copies in one step"
        static let message = "Identical copies are the same file saved more than once. Accepting them keeps one and marks the rest for the Trash. Chronoframe never selects uncertain matches for you."
        static let symbol = "checkmark.seal"
    }

    enum DeduplicateWorkspace {
        static let title = "Reclaim space from duplicates"
        static let message = "Scan your library for duplicate photos and videos, then review each group before anything moves to the Trash."
        static let symbol = "rectangle.on.rectangle.angled"
    }
}

/// Shown on the run timeline the first time a finished/active timeline appears.
struct TimelineScrubbingTip: Tip {
    var title: Text { Text(LocalizedStringKey(TipCopy.TimelineScrubbing.title), bundle: .module) }
    var message: Text? { Text(LocalizedStringKey(TipCopy.TimelineScrubbing.message), bundle: .module) }
    var image: Image? { Image(systemName: TipCopy.TimelineScrubbing.symbol) }
}

/// Shown next to the "accept safe / high-confidence" control in Deduplicate.
struct AcceptSafeSuggestionsTip: Tip {
    var title: Text { Text(LocalizedStringKey(TipCopy.AcceptSafeSuggestions.title), bundle: .module) }
    var message: Text? { Text(LocalizedStringKey(TipCopy.AcceptSafeSuggestions.message), bundle: .module) }
    var image: Image? { Image(systemName: TipCopy.AcceptSafeSuggestions.symbol) }
}

/// Shown on the Deduplicate workspace entry point.
struct DeduplicateWorkspaceTip: Tip {
    var title: Text { Text(LocalizedStringKey(TipCopy.DeduplicateWorkspace.title), bundle: .module) }
    var message: Text? { Text(LocalizedStringKey(TipCopy.DeduplicateWorkspace.message), bundle: .module) }
    var image: Image? { Image(systemName: TipCopy.DeduplicateWorkspace.symbol) }
}

enum TipConfiguration {
    /// Configures the TipKit datastore. No-ops on failure — a tip that can't be
    /// stored simply doesn't show; it must never block app launch. Skipped
    /// under UI-test scenarios so tip popovers can't intercept automation.
    static func configureIfNeeded(isUITest: Bool) {
        guard !isUITest else { return }
        try? Tips.configure([
            .displayFrequency(.immediate),
            .datastoreLocation(.applicationDefault),
        ])
    }
}
