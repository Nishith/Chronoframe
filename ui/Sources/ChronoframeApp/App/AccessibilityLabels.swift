#if canImport(ChronoframeAppCore)
import ChronoframeAppCore
#endif
import Foundation

/// Centralized accessibility labels and hints for elements whose spoken
/// description is non-trivial or shared across surfaces.
///
/// Trivial, locally-obvious labels (a button whose title already reads well to
/// VoiceOver) stay inline. This enum is the home for descriptions that benefit
/// from a single definition — drop targets, custom controls, and any text that
/// pairs a control with its keyboard equivalent — so they can be reviewed and,
/// later, localized from one place.
enum AccessibilityLabels {

    // MARK: - Setup

    /// Label for the source drag-and-drop target.
    static let dropZone = String(localized: "Drop photos, videos, or folders to organize", bundle: .module)
    /// Hint that points VoiceOver/keyboard users at the equivalent button, since
    /// the drop target itself cannot be activated from the keyboard.
    static let dropZoneHint = String(localized: "Or use the Add Folders button to pick folders", bundle: .module)

    // MARK: - Sidebar

    /// Label for a sidebar destination button. It always names the destination;
    /// while its work runs, it says so in place of the subtitle, because the
    /// spinner itself is hidden from accessibility.
    static func sidebarDestination(
        _ destination: SidebarDestination,
        isWorking: Bool,
        bundle: Bundle = .module
    ) -> String {
        let title = AppLocalization.string(destination.title, bundle: bundle)
        guard !isWorking else {
            return AppLocalization.format("%@, working", title, bundle: bundle)
        }
        return "\(title), \(AppLocalization.string(destination.subtitle, bundle: bundle))"
    }
}
