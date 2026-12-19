---
name: run-chronoframe
description: Build, launch and drive the Chronoframe macOS app to see a change working, take screenshots, or smoke-test a flow. Use when asked to run, start, open or screenshot the app, or to confirm a UI change in the real app rather than only in tests.
---

# Run Chronoframe

## Rules

- Only drive the app on test folders in a test window, with the owner nearby. Never point it at the owner's real photo library, destination, Photos library or NAS.
- Never make a real StoreKit purchase or Restore, and never reset a trial allowance.
- Report "launched" separately from "verified" (a screenshot or an observed state).

## 1. Check that no copy is running

```bash
pgrep -x Chronoframe   # prints nothing when no copy is running
```

If a copy is running and you did not launch it, stop and ask the owner. `script/build_and_run.sh` and `ui/build.sh` both kill every running Chronoframe, which can interrupt a copy or a Deduplicate removal.

## 2. Build, then launch a fixture

A DEBUG build opens a fixed state with no real data when launched with a scenario. Use this by default:

```bash
(cd ui && ./build.sh)
open -n --env CHRONOFRAME_UI_TEST_SCENARIO=deduplicateReviewWide ui/build/Chronoframe.app
```

Set the environment variable, not the `--chronoframe-ui-test-scenario` launch argument: the watched-source scan and the Verify schedule are switched off only by the variable.

Scenario names are the cases of `UITestScenario` in `ui/Sources/ChronoframeApp/App/UITesting/UITestScenario.swift` (for example `setupReady`, `runPreviewReview`, `runCopyComplete`, `healthDashboard`, `watchedSources`, `photosImport`, `historyPopulated`, `settingsLicense`, `guidedFirstRun`). A misspelled name opens the normal app with the owner's saved folders, so take a screenshot and confirm the fixture is on screen before you click anything.

## 3. Launch without a scenario (needs the owner's OK)

```bash
script/build_and_run.sh            # kill any running copy, build ui/build/Chronoframe.app, open it
script/build_and_run.sh --verify   # same, then confirm the process is up
script/build_and_run.sh --logs     # stream the app's unified log after launch
```

A plain launch restores the owner's saved folders, and starts watched-source scans and any Verify check that is due. Ask first, then point it only at test folders.

### Test data

Generate a disposable sample library and use a second, empty folder as the destination:

```bash
swift run --package-path ui ChronoframeSampleLibraryTool generate .tmp/sample/Sample\ Library
mkdir -p ".tmp/sample/Sample Library Organized"
```

The tool refuses a non-empty folder. `docs/REVIEWER_SAMPLE_LIBRARY.md` explains what each folder demonstrates and walks through every feature with it.

## Driving the window

Use computer use for the native window (Chronoframe is not a web page). Take a screenshot before and after each action. Quit the app when you finish (`pkill -x Chronoframe` only if you launched it).
