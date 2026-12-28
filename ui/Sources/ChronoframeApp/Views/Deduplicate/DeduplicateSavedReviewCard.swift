#if canImport(ChronoframeCore)
import ChronoframeCore
#endif
import SwiftUI

/// Discarding a saved review takes two steps: the card's button only asks, and
/// the confirmation's button discards.
@MainActor
struct DeduplicateDiscardStep {
    let isAsking: Binding<Bool>
    let discard: () -> Void

    func cardButtonPressed() { isAsking.wrappedValue = true }
    func confirmed() { discard() }
}

/// Idle-screen card offering to bring back a review saved for the chosen folder.
struct DeduplicateSavedReviewCard: View {
    let snapshot: DeduplicateReviewSnapshot
    /// Starts a scan; the restore happens when the scan completes.
    let resume: () -> Void
    let discard: () -> Void
    @State private var isConfirmingDiscard = false

    private var discardStep: DeduplicateDiscardStep {
        DeduplicateDiscardStep(isAsking: $isConfirmingDiscard, discard: discard)
    }

    var body: some View {
        MeridianSurfaceCard(style: .inner, tint: DesignTokens.ColorSystem.accentAction) {
            VStack(alignment: .leading, spacing: 12) {
                HStack(alignment: .top, spacing: 10) {
                    Image(systemName: "rectangle.stack")
                        .foregroundStyle(DesignTokens.ColorSystem.accentAction)
                        .frame(width: 18)
                    VStack(alignment: .leading, spacing: 3) {
                        Text(LocalizedStringKey(DeduplicateReviewCopy.savedTitle), bundle: .module)
                            .font(.subheadline.weight(.semibold))
                        Text(verbatim: DeduplicateReviewCopy.savedBody(snapshot))
                            .font(.caption)
                            .foregroundStyle(DesignTokens.ColorSystem.inkPrimary)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }
                HStack(spacing: 8) {
                    Spacer(minLength: 0)
                    Button(role: .destructive) {
                        discardStep.cardButtonPressed()
                    } label: {
                        Text(LocalizedStringKey(DeduplicateReviewCopy.discardButtonTitle), bundle: .module)
                    }
                    .accessibilityIdentifier(AccessibilityIdentifiers.dedupeSavedReviewDiscard)
                    Button(action: resume) {
                        Text(LocalizedStringKey(DeduplicateReviewCopy.resumeButtonTitle), bundle: .module)
                    }
                    .buttonStyle(.borderedProminent)
                    .accessibilityIdentifier(AccessibilityIdentifiers.dedupeSavedReviewResume)
                }
            }
        }
        .confirmationDialog(
            DeduplicateReviewCopy.discardTitle(choices: snapshot.reviewedDecisionCount),
            isPresented: $isConfirmingDiscard,
            titleVisibility: .visible
        ) {
            Button(role: .destructive) {
                discardStep.confirmed()
            } label: {
                Text(LocalizedStringKey(DeduplicateReviewCopy.discardButtonTitle), bundle: .module)
            }
            Button(role: .cancel) {} label: {
                Text("Cancel", bundle: .module)
            }
        } message: {
            Text(LocalizedStringKey(DeduplicateReviewCopy.discardMessage), bundle: .module)
        }
    }
}
