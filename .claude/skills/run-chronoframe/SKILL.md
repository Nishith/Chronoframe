---
name: run-chronoframe
description: Build, launch and drive the Chronoframe macOS app to see a change working, take screenshots, or smoke-test a flow. Use when asked to run, start, open or screenshot the app, or to confirm a UI change in the real app rather than only in tests.
---

# Run Chronoframe

## Rules

- Only drive the app on test folders in a test window, with the owner nearby. Never point it at the owner's real photo library, destination, Photos library or NAS.
- Never make a real StoreKit purchase or Restore, and never reset a trial allowance.
- Report "launched" separately from "verified" (a screenshot or an observed state).

## Build and launch

```bash
script/build_and_run.sh            # stop any running copy, build ui/build/Chronoframe.app, open it
script/build_and_run.sh --verify   # same, then confirm the process is up
script/build_and_run.sh --logs     # stream the app's unified log after launch
cd ui && ./build.sh                # build only
open ui/build/Chronoframe.app      # launch the already-built app
```

## Test data

Generate a disposable sample library and use a second, empty folder as the destination:

```bash
swift run --package-path ui ChronoframeSampleLibraryTool generate .tmp/sample/Sample\ Library
mkdir -p ".tmp/sample/Sample Library Organized"
```

The tool refuses a non-empty folder. `docs/REVIEWER_SAMPLE_LIBRARY.md` explains what each folder demonstrates and walks through every feature with it.

## Deterministic screens (no real data needed)

A DEBUG build opens a fixed fixture state when launched with a scenario:

```bash
CHRONOFRAME_UI_TEST_SCENARIO=deduplicateReviewWide ui/build/Chronoframe.app/Contents/MacOS/Chronoframe
# or: open ui/build/Chronoframe.app --args --chronoframe-ui-test-scenario historyPopulated
```

Scenario names are the cases of `UITestScenario` in `ui/Sources/ChronoframeApp/App/UITesting/UITestScenario.swift` (for example `setupReady`, `runPreviewReview`, `runCopyComplete`, `healthDashboard`, `watchedSources`, `photosImport`, `historyPopulated`, `settingsLicense`, `guidedFirstRun`). Prefer a scenario over real folders when you only need to see a screen.

## Driving the window

Use computer use for the native window (Chronoframe is not a web page). Take a screenshot before and after each action. Quit the app when you finish (`pkill -x Chronoframe` only if you launched it).
