import SwiftUI
#if canImport(ChronoframeAppCore)
import ChronoframeAppCore
#endif
#if canImport(ChronoframeCore)
import ChronoframeCore
#endif

/// Offered from License settings or when a run was refused.
///
/// Deliberately thin. Everything that decides what to show lives in
/// `UnlockSheetModel`, which is a pure function and is unit-tested; this view
/// renders it and forwards taps. The rules worth getting right — never showing
/// a hardcoded price, never inviting a second purchase from someone whose
/// existing one merely could not be confirmed — are enforced there.
///
/// Meridian: native controls, no gradients, no text explaining what a button
/// obviously does.
struct UnlockSheet: View {
    /// Nil for a voluntary purchase: no refused operation or automatic retry.
    var refusal: TrialAuthorizationRefusal? = nil
    /// The person opened this sheet themselves; no run was refused.
    var wasRequested = false
    @ObservedObject var entitlementStore: EntitlementStore
    /// A smaller run the remaining allowance covers, when one was offered (T15).
    var offeredBatch: FreeTestBatch?
    /// Runs synchronously before purchase/restore can publish shared ownership.
    /// License settings uses this to cancel a refusal in another window.
    var onBeforeUnlock: () -> Void = {}
    /// Called once the entitlement resolves to unlocked. Settings closes without
    /// running work; an operation caller re-runs its own preflight and planning.
    let onUnlocked: () -> Void
    /// Run the batch shown above the buttons. The caller re-runs preflight and
    /// planning, then copies only the files this sheet listed.
    var onRunFreeTestBatch: () -> Void = {}
    /// The free removal of whole duplicate groups, when a dedupe refusal has one (FRX C-13).
    var offeredDedupeBatch: FreeDedupeBatch?
    /// Closes the sheet and asks the review screen to confirm the removal; moves nothing itself.
    var onRunFreeDedupeBatch: () -> Void = {}
    let onDismiss: () -> Void

    /// Local, because `loadProduct()` publishes only its result. "Still
    /// loading" and "load failed" both leave `product` nil, and they call for
    /// different UI: a spinner versus a Retry button.
    @State private var isLoadingProduct = true

    private var model: UnlockSheetModel {
        UnlockSheetModel.make(
            refusal: refusal,
            wasRequested: wasRequested,
            product: entitlementStore.product,
            isLoadingProduct: isLoadingProduct,
            isPurchasing: entitlementStore.isPurchasing,
            isRestoring: entitlementStore.isRestoring,
            offeredBatch: offeredBatch,
            offeredDedupeBatch: offeredDedupeBatch.map { (fileCount: $0.plan.count, deferredCount: $0.deferredFileCount) }
        )
    }

    /// Rendered above the buttons rather than beside them, because it comes
    /// with the file list it is promising.
    private var batchAction: UnlockSheetAction? {
        model.actions.first { if case .runFreeTestBatch = $0 { return true } else { return false } }
    }

    private var dedupeBatchAction: UnlockSheetAction? {
        model.actions.first { if case .runFreeDedupeBatch = $0 { return true } else { return false } }
    }

    private var buttonRowActions: [UnlockSheetAction] {
        model.actions.filter {
            switch $0 {
            case .runFreeTestBatch, .runFreeDedupeBatch: return false
            default: return true
            }
        }
    }

    /// Whether Return presses this action. Decided by the model so that only
    /// the action the sheet leads with ever carries the default shortcut.
    private func isDefault(_ action: UnlockSheetAction) -> Bool {
        model.defaultAction == action
    }

    /// The one-line purchase terms the model chose for this refusal, if any.
    var termsLine: String? { model.purchaseTermsLine }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text(model.title)
                .font(.headline)

            Text(model.message)
                .fixedSize(horizontal: false, vertical: true)

            if let termsLine {
                Text(termsLine)
                    .font(.callout)
                    .foregroundStyle(DesignTokens.ColorSystem.inkSecondary)
                    .fixedSize(horizontal: false, vertical: true)
                    .accessibilityIdentifier("unlockSheet.termsLine")
            }

            if let statusMessage = entitlementStore.statusMessage {
                Text(statusMessage)
                    .font(.callout)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                    .accessibilityIdentifier("unlockSheet.status")
            }

            if model.isBusy {
                ProgressView()
                    .controlSize(.small)
            }

            if let batchAction, let detail = model.batchDetail, let batch = offeredBatch {
                Divider()
                freeTestBatchOffer(action: batchAction, detail: detail, batch: batch)
            } else if let dedupeBatchAction, let detail = model.batchDetail {
                Divider()
                freeDedupeBatchOffer(action: dedupeBatchAction, detail: detail)
            }

            Divider()

            VStack(alignment: .trailing, spacing: 10) {
                // Give the localized product name and price their own line.
                // Sharing the 380pt content width with Restore and Not Now
                // compressed the purchase label until its price disappeared.
                ForEach(Array(buttonRowActions.enumerated()), id: \.offset) { _, action in
                    if case .buy = action {
                        button(for: action)
                    }
                }
                HStack(spacing: 10) {
                    Spacer()
                    ForEach(Array(buttonRowActions.enumerated()), id: \.offset) { _, action in
                        if case .buy = action {} else {
                            button(for: action)
                        }
                    }
                }
            }
        }
        .padding(20)
        .frame(width: 420)
        .accessibilityElement(children: .contain)
        .accessibilityLabel(model.title)
        .accessibilityIdentifier("unlockSheet")
        .onAppear {
            // A message from an earlier attempt describes an attempt this
            // presentation has not made. Showing it before the customer
            // touches anything reads as a fresh failure.
            entitlementStore.dismissStatusMessage()
        }
        .task {
            await reloadProduct()
        }
        .onChange(of: entitlementStore.state) { _, state in
            // Purchase and restore both notify the caller of verified access.
            if state.isUnlocked {
                onUnlocked()
            }
        }
    }

    @ViewBuilder
    private func button(for action: UnlockSheetAction) -> some View {
        switch action {
        case let .buy(displayName, displayPrice):
            Button {
                Task { await purchase() }
            } label: {
                Text("\(displayName) · \(displayPrice)")
                    .fixedSize(horizontal: false, vertical: true)
            }
            .keyboardShortcut(isDefault(action) ? .defaultAction : nil)
            .disabled(model.isBusy)
            .accessibilityIdentifier("unlockSheet.buy")

        case .retryProductLoad:
            Button("Try Again") {
                Task { await reloadProduct() }
            }
            .disabled(model.isBusy)
            .accessibilityIdentifier("unlockSheet.retry")

        case .restore:
            Button("Restore Purchases") {
                Task { await restorePurchases() }
            }
            .disabled(model.isBusy)
            .accessibilityIdentifier("unlockSheet.restore")

        case .runFreeTestBatch:
            // Rendered by `freeTestBatchOffer`, which shows the files first.
            EmptyView()

        case .runFreeDedupeBatch:
            // Rendered by `freeDedupeBatchOffer`, above the buttons.
            EmptyView()

        case .dismiss:
            Button("Not Now", role: .cancel) {
                onDismiss()
            }
            .disabled(model.isBusy)
            .accessibilityIdentifier("unlockSheet.dismiss")
        }
    }

    /// The offer, and the exact plan it would run.
    ///
    /// The list is the point: settled policy is that a reduced plan is shown in
    /// full and confirmed before anything is copied, never silently truncated.
    /// Pressing the button below is that confirmation, so the files it covers
    /// have to be visible from here.
    @ViewBuilder
    private func freeTestBatchOffer(
        action: UnlockSheetAction,
        detail: String,
        batch: FreeTestBatch
    ) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(detail)
                .foregroundStyle(DesignTokens.ColorSystem.inkPrimary)
                .fixedSize(horizontal: false, vertical: true)

            DisclosureGroup(PluralPhrases.showTheseFiles(batch.includedCount)) {
                ScrollView {
                    VStack(alignment: .leading, spacing: 2) {
                        ForEach(batch.included, id: \.sourcePath) { transfer in
                            Text(transfer.sourcePath)
                                .font(.system(.caption, design: .monospaced))
                                .foregroundStyle(DesignTokens.ColorSystem.inkPrimary)
                                .lineLimit(1)
                                .truncationMode(.middle)
                                .frame(maxWidth: .infinity, alignment: .leading)
                        }
                    }
                    .padding(.top, 4)
                }
                .frame(maxHeight: 160)
            }
            .accessibilityIdentifier("unlockSheet.batchFiles")

            if case let .runFreeTestBatch(fileCount, _) = action {
                Button(PluralPhrases.copyTheseFiles(fileCount)) {
                    onRunFreeTestBatch()
                }
                .keyboardShortcut(isDefault(action) ? .defaultAction : nil)
                .disabled(!model.isBatchEnabled)
                .accessibilityIdentifier("unlockSheet.runBatch")
            }
        }
    }

    /// The free removal. The groups are listed on the review screen, and its usual
    /// confirmation comes before anything is moved; pressing this only goes there.
    @ViewBuilder
    private func freeDedupeBatchOffer(action: UnlockSheetAction, detail: String) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(detail)
                .foregroundStyle(DesignTokens.ColorSystem.inkPrimary)
                .fixedSize(horizontal: false, vertical: true)

            if case let .runFreeDedupeBatch(fileCount, _) = action {
                Button(DeduplicateFooterCopy.freeBatchCommitTitle(fileCount: fileCount)) {
                    onRunFreeDedupeBatch()
                }
                .keyboardShortcut(isDefault(action) ? .defaultAction : nil)
                .disabled(!model.isBatchEnabled)
                .accessibilityIdentifier("unlockSheet.runDedupeBatch")
            }
        }
    }

    func purchase() async {
        onBeforeUnlock()
        await entitlementStore.purchase()
    }

    func restorePurchases() async {
        onBeforeUnlock()
        await entitlementStore.restore()
    }

    private func reloadProduct() async {
        isLoadingProduct = true
        await entitlementStore.loadProduct()
        isLoadingProduct = false
    }
}
