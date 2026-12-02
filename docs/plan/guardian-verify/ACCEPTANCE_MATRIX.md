# Verify my archive (B9) — acceptance matrix

One row per acceptance class. "Compiled" = `cf_swift.sh build` exit 0; "tested" = the class passes and its new tests were seen failing first; "verified" = observed in the running app with a screenshot path (G2 only).

| WP | Test class | Contract | Invariant tags | Compiled | Tested | Verified | Evidence |
|---|---|---|---|---|---|---|---|
| WP-01 | `ChronoframeCoreGuardianVerifyBaselineTests` | C-01, C-02 | 33 | pass | pass | n/a | 7d8b9138: test 0, build 0 |
| WP-02 | `ChronoframeCoreGuardianVerifyReportTests` | C-03, C-04 | — | pass | pass | n/a | 4e249d6d: test 0, build 0 |
| WP-03 | `SwiftGuardianVerifyEngineTests` | C-05 | 23, 33 | pass | pass | n/a | 16b7d5e7: test 0, build 0 |
| WP-04 | `GuardianVerifyStoreTests`, `PreferencesStoreTests` | C-06 | 33 | pass | pass | n/a | f1b35e74: test 0, build 0 |
| G1 | invariant script, guard script, suite, coverage | C-09, C-10 | 33 | pass | pass | n/a | d8cb67aa: invariants 0, guard 0 (1 on injected violation), suite 0, coverage 0 (96.32%) |
| WP-05 | `VerifyCopyTests`, `VerifyViewTests`, `VerifyAppStateTests`, `AccessibilityTests` | C-07, C-08 | — | pass | pass | blocked (B-1) | f1a12594: 5 classes 0, xcode 0 |
| WP-06 | localization build and check | C-08 | — | pass | pass | n/a | 17aba802: loc build 0, German check 0 |
| G2 | final gate | all | — | pass | pass | blocked (B-1) | (G2 commit): suite 0 (2925 passed, 0 failed), coverage 0 (96.28%), invariants 0, guards 0, xcode 0 |
