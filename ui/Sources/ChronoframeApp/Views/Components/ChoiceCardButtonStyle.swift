import SwiftUI

/// A full-width choice on the page: a card with an outline, so it reads as
/// something to click rather than a disabled grey bar (chronoframe-planning#71).
struct ChoiceCardButtonStyle: ButtonStyle {
    nonisolated static let hoverTint = 0.06
    nonisolated static let pressedTint = 0.14

    func makeBody(configuration: Configuration) -> some View {
        Card(configuration: configuration)
    }

    private struct Card: View {
        let configuration: Configuration
        @State private var isHovering = false
        @Environment(\.isEnabled) private var isEnabled
        @Environment(\.colorSchemeContrast) private var contrast

        private var tint: Double {
            guard isEnabled else { return 0 }
            if configuration.isPressed { return ChoiceCardButtonStyle.pressedTint }
            return isHovering ? ChoiceCardButtonStyle.hoverTint : 0
        }

        var body: some View {
            let shape = RoundedRectangle(cornerRadius: DesignTokens.Corner.card, style: .continuous)
            configuration.label
                .scaledFont(.body, weight: .medium)
                .foregroundStyle(DesignTokens.ColorSystem.inkPrimary)
                .padding(.horizontal, 14)
                .padding(.vertical, 11)
                .background {
                    shape.fill(DesignTokens.ColorSystem.panel)
                        .overlay { shape.fill(DesignTokens.ColorSystem.accentAction.opacity(tint)) }
                }
                .overlay {
                    shape.strokeBorder(
                        isEnabled && isHovering ? DesignTokens.ColorSystem.accentAction : DesignTokens.ColorSystem.inkMuted,
                        lineWidth: AccessibleDesign.isIncreasedContrast(contrast) ? 2 : 1
                    )
                    .allowsHitTesting(false)
                }
                .contentShape([.interaction, .focusEffect], shape)
                .opacity(isEnabled ? 1 : 0.5)
                .onHover { isHovering = $0 }
                .motion(.easeInOut(duration: Motion.Duration.fast), value: tint)
        }
    }
}
