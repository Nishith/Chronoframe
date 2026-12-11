# H-FAA-5 UI-test lane (agent-run 2026-12-06)

Run in a separate clone at `58f4f350`, the head commit PR #315 merged as `3bd8f632`. The shared checkout was not used because other plan sessions switch its branch.

```
xcodebuild -project ui/Chronoframe.xcodeproj -scheme Chronoframe -destination "platform=macOS" -derivedDataPath .tmp/ChronoframeDerivedData test
```

Exit 0. `** TEST SUCCEEDED **`. No runner restarts.

```
Executed 34 tests, with 0 failures (0 unexpected) in 403.541 (403.557) seconds
```

Named tests:

- `testAccessibilityAuditAcrossScenarios` passed (170.297 s)
- `testHistoryScenarioShowsArchiveSearchAndArtifactActions` passed (4.619 s)

Earlier attempts, not counted: 2026-12-05 in the shared checkout, 33 of 34 (the failing test's screenshot shows another window covering the app; that test passed when re-run alone); 2026-12-06 in the shared checkout after another session switched its branch (not tied to this code); 2026-12-06 in the clone, which stopped at "Timed out while enabling automation mode" until the owner approved the macOS prompt.
