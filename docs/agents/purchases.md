# Purchases And Access Policy

Feature notes for coding agents, moved out of `AGENTS.md` so they load only when needed. The safety invariants in `AGENTS.md` still govern; where this note and an invariant disagree, the invariant wins.

- `docs/free-trial-plan.md` is the access-policy source of truth. On October 16, 2026 the owner confirmed no existing customers and approved a direct free V2 launch: 500 organized files and 100 duplicates trashed cumulatively per Apple Account per Mac, $14.99 US non-consumable lifetime unlock with Family Sharing, unlimited scanning/preview/review/history, and ungated revert that refunds allowance. `ChronoframeUnlock.defaultPolicy()` disables live and cached legacy grants; there is no acquisition cutoff or seven-day paid rollout. Keep the historical migration policy opt-in for tests only. Read the plan before entitlement, trial-allowance, or pricing work.
- Never infer purchase or Restore results from UI fixtures, and never reset a user's allowance or purchase to prepare evidence.

## Unlock and refusals

License settings purchases and restores must dismiss pending operation refusals before the shared entitlement store publishes ownership. `UnlockSheet.onBeforeUnlock` handles both actions in the voluntary sheet; the License pane's direct restore follows the same rule. `AppState.retryAfterUnlock` requires a still-active refusal, so a queued callback after dismissal cannot start work. `SettingsUnlockSafetyTests` covers both windows' shared state and preserves normal operation-triggered retries.

## Accessibility audit seam

The accessibility audit exercises metered IAP presentation without StoreKit: selected debug `UITestScenario` cases inject a locked entitlement and partial ledger balance through `AppState`. Keep that seam deterministic; do not run the audit under `MAS_BUILD` or make CI depend on an App Store account. `LiveAppTransactionClient` uses `AppTransaction.appTransactionID` when compiled by Swift 6.1+ and retains the original-purchase-date fallback, which existed for the old Swift 6.0 CI toolchain. CI now builds with Swift 6.1.2, so the fallback may be removable; confirm before deleting it.
