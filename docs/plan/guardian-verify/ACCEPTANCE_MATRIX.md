# Verify my archive (B9) — acceptance matrix

One row per acceptance class. "Compiled" = `cf_swift.sh build` exit 0; "tested" = the class passes and its new tests were seen failing first; "verified" = observed in the running app with a screenshot path (G2 only).

| WP | Test class | Contract | Invariant tags | Compiled | Tested | Verified | Evidence |
|---|---|---|---|---|---|---|---|
| WP-01 | `ChronoframeCoreGuardianVerifyBaselineTests` | C-01, C-02 | 33 | todo | todo | n/a | |
| WP-02 | `ChronoframeCoreGuardianVerifyReportTests` | C-03, C-04 | — | todo | todo | n/a | |
| WP-03 | `SwiftGuardianVerifyEngineTests` | C-05 | 23, 33 | todo | todo | n/a | |
| WP-04 | `GuardianVerifyStoreTests`, `PreferencesStoreTests` | C-06 | 33 | todo | todo | n/a | |
| G1 | invariant script, guard script, suite, coverage | C-09, C-10 | 33 | todo | todo | n/a | |
| WP-05 | `VerifyCopyTests`, `VerifyViewTests`, `VerifyAppStateTests`, `AccessibilityTests` | C-07, C-08 | — | todo | todo | todo | |
| WP-06 | localization build and check | C-08 | — | todo | todo | n/a | |
| G2 | final gate | all | — | todo | todo | todo | |
