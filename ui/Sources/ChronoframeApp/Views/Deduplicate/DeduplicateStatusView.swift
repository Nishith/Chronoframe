#if canImport(ChronoframeAppCore)
import ChronoframeAppCore
#endif
import SwiftUI

/// Shared full-screen status surface used by every non-review state in
/// Deduplicate (scanning, empty, completed, reverting, reverted, failed).
/// Consolidates icon + tint pairings, layout spacing, and copy
/// pluralisation so the eight near-identical states cannot drift again.
struct DeduplicateStatusView<Primary: View, Secondary: View>: View {
    enum Style {
        case progress
        case success
        case restored
        case warning

        var systemImage: String? {
            switch self {
            case .progress: return nil
            case .success: return "checkmark.circle.fill"
            case .restored: return "arrow.uturn.backward.circle.fill"
            case .warning: return "exclamationmark.triangle.fill"
            }
        }

        var tint: SwiftUI.Color {
            switch self {
            case .progress: return DesignTokens.ColorSystem.accentAction
            case .success, .restored: return DesignTokens.ColorSystem.statusSuccess
            case .warning: return DesignTokens.ColorSystem.statusDanger
            }
        }
    }

    let style: Style
    /// `title`, `message`, `detail` and `warning` are already localized,
    /// ready-to-display text and are rendered verbatim: they can carry paths
    /// and error text, which must never be Markdown-parsed or looked up as
    /// catalog keys. Localize literals at the call site.
    let title: String
    let message: String?
    let warning: String?
    let detail: String?
    @ViewBuilder let primary: () -> Primary
    @ViewBuilder let secondary: () -> Secondary

    init(
        style: Style,
        title: String,
        message: String? = nil,
        warning: String? = nil,
        detail: String? = nil,
        @ViewBuilder primary: @escaping () -> Primary,
        @ViewBuilder secondary: @escaping () -> Secondary
    ) {
        self.style = style
        self.title = title
        self.message = message
        self.warning = warning
        self.detail = detail
        self.primary = primary
        self.secondary = secondary
    }

    var body: some View {
        VStack(spacing: DesignTokens.Spacing.md) {
            // Icon + status copy read as one VoiceOver announcement; the
            // decorative icon is ignored and the text fragments are composed so
            // the surface isn't four separate swipes plus an SF Symbol name.
            VStack(spacing: DesignTokens.Spacing.md) {
                icon

                VStack(spacing: 6) {
                    Text(verbatim: title)
                        .font(.headline)
                        .multilineTextAlignment(.center)
                    if let detail, !detail.isEmpty {
                        Text(verbatim: detail)
                            .font(.caption)
                            .foregroundStyle(DesignTokens.ColorSystem.inkPrimary)
                            .monospacedDigit()
                    }
                }

                if let message, !message.isEmpty {
                    Text(verbatim: message)
                        .multilineTextAlignment(.center)
                        .foregroundStyle(DesignTokens.ColorSystem.inkPrimary)
                        .padding(.horizontal)
                }

                if let warning, !warning.isEmpty {
                    Text(warning)
                        .font(.caption)
                        .multilineTextAlignment(.center)
                        .foregroundStyle(DesignTokens.ColorSystem.statusDanger)
                        .padding(.horizontal)
                }
            }
            .accessibilityElement(children: .ignore)
            .accessibilityLabel(DeduplicateAccessibilityText.statusLabel(
                title: title,
                detail: detail,
                message: message,
                warning: warning
            ))

            HStack(spacing: DesignTokens.Spacing.sm) {
                secondary()
                primary()
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .padding()
    }

    @ViewBuilder
    private var icon: some View {
        switch style {
        case .progress:
            ProgressView()
                .controlSize(.large)
        case .success, .restored, .warning:
            if let name = style.systemImage {
                ZStack {
                    Circle()
                        .fill(style.tint.opacity(0.12))
                        .frame(width: 76, height: 76)
                    Circle()
                        .strokeBorder(style.tint.opacity(0.22), lineWidth: 0.5)
                        .frame(width: 76, height: 76)
                    Image(systemName: name)
                        .font(.system(size: 44))
                        .foregroundStyle(style.tint)
                    if showsWaypointDot {
                        WaypointDot()
                            .offset(x: 24, y: 24)
                    }
                }
            }
        }
    }

    private var showsWaypointDot: Bool {
        switch style {
        case .success:
            return true
        case .progress, .restored, .warning:
            return false
        }
    }
}

struct WaypointDot: View {
    @State private var scale: CGFloat = 0.01
    @State private var isPulsing = false

    var body: some View {
        Circle()
            .fill(DesignTokens.ColorSystem.accentWaypoint)
            .frame(width: 7, height: 7)
            .scaleEffect(scale)
            .scaleEffect(isPulsing ? 1.25 : 1.0)
            .onAppear {
                scale = 1.0
                isPulsing = true
            }
            .motion(.spring(response: 0.35, dampingFraction: 0.6), value: scale)
            .motion(.easeInOut(duration: 1.2).repeatForever(autoreverses: true), value: isPulsing)
    }
}

extension DeduplicateStatusView where Secondary == EmptyView {
    init(
        style: Style,
        title: String,
        message: String? = nil,
        warning: String? = nil,
        detail: String? = nil,
        @ViewBuilder primary: @escaping () -> Primary
    ) {
        self.init(
            style: style,
            title: title,
            message: message,
            warning: warning,
            detail: detail,
            primary: primary,
            secondary: { EmptyView() }
        )
    }
}

extension DeduplicateStatusView where Primary == EmptyView, Secondary == EmptyView {
    init(
        style: Style,
        title: String,
        message: String? = nil,
        warning: String? = nil,
        detail: String? = nil
    ) {
        self.init(
            style: style,
            title: title,
            message: message,
            warning: warning,
            detail: detail,
            primary: { EmptyView() },
            secondary: { EmptyView() }
        )
    }
}
