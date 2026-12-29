import SwiftUI

/// How the two app button styles draw each state (chronoframe-planning#128). Pure, so the
/// disabled look is tested without a window.
///
/// A disabled button drops its accent fill for a faint neutral one and fades its label, and it
/// does not react to presses. With Increase Contrast the label and outline are drawn stronger.
struct MicroDelightButtonAppearance: Equatable {
    /// True for the role's solid colour; false for a tint of the primary ink.
    let fillsWithAccent: Bool
    let fillOpacity: Double
    /// True for white on the solid colour; false for the primary ink.
    let labelIsOnAccent: Bool
    let labelOpacity: Double
    /// Zero draws no outline.
    let borderOpacity: Double
    let scale: CGFloat

    static func prominent(
        isEnabled: Bool,
        isPressed: Bool,
        reduceMotion: Bool,
        contrast: ColorSchemeContrast
    ) -> MicroDelightButtonAppearance {
        guard isEnabled else { return disabled(fillOpacity: 0.08, contrast: contrast) }
        return MicroDelightButtonAppearance(
            fillsWithAccent: true,
            fillOpacity: isPressed ? 0.85 : 1,
            labelIsOnAccent: true,
            labelOpacity: 1,
            borderOpacity: 0,
            scale: pressedScale(isPressed: isPressed, reduceMotion: reduceMotion)
        )
    }

    static func bordered(
        isEnabled: Bool,
        isPressed: Bool,
        reduceMotion: Bool,
        contrast: ColorSchemeContrast
    ) -> MicroDelightButtonAppearance {
        guard isEnabled else { return disabled(fillOpacity: 0.03, contrast: contrast) }
        let increased = AccessibleDesign.isIncreasedContrast(contrast)
        return MicroDelightButtonAppearance(
            fillsWithAccent: false,
            fillOpacity: isPressed ? 0.15 : 0.05,
            labelIsOnAccent: false,
            labelOpacity: 1,
            borderOpacity: increased ? 0.45 : 0.12,
            scale: pressedScale(isPressed: isPressed, reduceMotion: reduceMotion)
        )
    }

    private static func disabled(fillOpacity: Double, contrast: ColorSchemeContrast) -> MicroDelightButtonAppearance {
        let increased = AccessibleDesign.isIncreasedContrast(contrast)
        return MicroDelightButtonAppearance(
            fillsWithAccent: false,
            fillOpacity: fillOpacity,
            labelIsOnAccent: false,
            labelOpacity: increased ? 0.75 : 0.55,
            borderOpacity: increased ? 0.3 : 0.1,
            scale: 1
        )
    }

    private static func pressedScale(isPressed: Bool, reduceMotion: Bool) -> CGFloat {
        isPressed && !reduceMotion ? 0.96 : 1
    }
}

struct ProminentMicroDelightButtonStyle: ButtonStyle {
    var role: ButtonRole? = nil

    func makeBody(configuration: Configuration) -> some View {
        MicroDelightButtonBody(
            configuration: configuration,
            accent: role == .destructive
                ? DesignTokens.ColorSystem.statusDanger
                : DesignTokens.ColorSystem.accentAction,
            isProminent: true
        )
    }
}

struct BorderedMicroDelightButtonStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        MicroDelightButtonBody(configuration: configuration, accent: .primary, isProminent: false)
    }
}

/// A view rather than the style itself, so the environment (above all `isEnabled`) is read and
/// followed reliably.
private struct MicroDelightButtonBody: View {
    @Environment(\.isEnabled) private var isEnabled
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.colorSchemeContrast) private var colorSchemeContrast

    let configuration: ButtonStyleConfiguration
    let accent: Color
    let isProminent: Bool

    var body: some View {
        let appearance = isProminent
            ? MicroDelightButtonAppearance.prominent(
                isEnabled: isEnabled,
                isPressed: configuration.isPressed,
                reduceMotion: reduceMotion,
                contrast: colorSchemeContrast
            )
            : MicroDelightButtonAppearance.bordered(
                isEnabled: isEnabled,
                isPressed: configuration.isPressed,
                reduceMotion: reduceMotion,
                contrast: colorSchemeContrast
            )
        let shape = RoundedRectangle(cornerRadius: 6, style: .continuous)

        configuration.label
            .font(.body.weight(isProminent ? .semibold : .medium))
            .padding(.horizontal, 16)
            .padding(.vertical, 8)
            .background(
                shape.fill((appearance.fillsWithAccent ? accent : Color.primary).opacity(appearance.fillOpacity))
            )
            .foregroundColor(appearance.labelIsOnAccent ? .white : Color.primary.opacity(appearance.labelOpacity))
            .overlay(shape.stroke(Color.primary.opacity(appearance.borderOpacity), lineWidth: 1))
            .scaleEffect(appearance.scale)
            .motion(.spring(response: 0.25, dampingFraction: 0.6), value: configuration.isPressed)
    }
}

extension ButtonStyle where Self == ProminentMicroDelightButtonStyle {
    static var prominentMicroDelight: ProminentMicroDelightButtonStyle {
        ProminentMicroDelightButtonStyle()
    }

    static func prominentMicroDelight(role: ButtonRole?) -> ProminentMicroDelightButtonStyle {
        ProminentMicroDelightButtonStyle(role: role)
    }
}

extension ButtonStyle where Self == BorderedMicroDelightButtonStyle {
    static var borderedMicroDelight: BorderedMicroDelightButtonStyle {
        BorderedMicroDelightButtonStyle()
    }
}
