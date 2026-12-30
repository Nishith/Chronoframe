#!/usr/bin/env bash
#
# Tests for check_app_layer_changes_have_tests.sh. Each case commits a set of
# files in a throwaway Git repository and runs a copy of the guard there.
#
# Usage: script/test_app_layer_test_guard.sh

set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
GUARD="$SCRIPT_DIR/check_app_layer_changes_have_tests.sh"
WORK="$(mktemp -d)"
trap 'rm -r -f "$WORK"' EXIT

REPO="$WORK/repo"
mkdir -p "$REPO/script"
cp "$GUARD" "$REPO/script/"
export GIT_CONFIG_GLOBAL=/dev/null GIT_CONFIG_NOSYSTEM=1
export GIT_AUTHOR_NAME=guard-test GIT_AUTHOR_EMAIL=guard-test@example.invalid
export GIT_COMMITTER_NAME=guard-test GIT_COMMITTER_EMAIL=guard-test@example.invalid
git -C "$REPO" init --quiet -b main
git -C "$REPO" add script
git -C "$REPO" commit --quiet -m base

VIEW=ui/Sources/ChronoframeApp/Views/Screen.swift
STORE=ui/Sources/ChronoframeAppCore/Stores/Store.swift
SERVICE=ui/Sources/ChronoframeAppCore/Services/Service.swift
CORE=ui/Sources/ChronoframeCore/Engine.swift
APP_TEST=ui/Tests/ChronoframeAppTests/ScreenTests.swift
UI_TEST=ui/Xcode/UITests/ScreenUITests.swift
APPCORE_TEST=ui/Tests/ChronoframeAppCoreTests/StoreTests.swift
CLI_TEST=ui/Tests/ChronoframeCLIKitTests/CLITests.swift

failures=0
cases=0

# run_case NAME EXPECTED_STATUS COMMIT_MESSAGE FILE...
run_case() {
    local name="$1" expected="$2" message="$3" status=0 file output
    shift 3
    cases=$((cases + 1))
    git -C "$REPO" switch --quiet -c "case-$cases" main
    for file in "$@"; do
        mkdir -p "$REPO/$(dirname "$file")"
        echo "$name" > "$REPO/$file"
        git -C "$REPO" add "$file"
    done
    git -C "$REPO" commit --quiet --allow-empty -m "$message"
    output="$("$REPO/script/check_app_layer_changes_have_tests.sh" main 2>&1)" || status=$?
    git -C "$REPO" switch --quiet main
    if [[ "$status" != "$expected" ]]; then
        echo "FAIL: $name: expected exit $expected, got $status" >&2
        printf '%s\n' "$output" | sed 's/^/    /' >&2
        failures=$((failures + 1))
    fi
}

run_case "no app-layer change"                  0 change "$CORE"
run_case "a service is not app-layer"           0 change "$SERVICE"
run_case "view alone"                           1 change "$VIEW"
run_case "view with an App test"                0 change "$VIEW" "$APP_TEST"
run_case "view with a UI test"                  0 change "$VIEW" "$UI_TEST"
run_case "view with only an AppCore test"       1 change "$VIEW" "$APPCORE_TEST"
run_case "view with only a CLI test"            1 change "$VIEW" "$CLI_TEST"
run_case "store alone"                          1 change "$STORE"
run_case "store with an AppCore test"           0 change "$STORE" "$APPCORE_TEST"
run_case "store with an App test"               0 change "$STORE" "$APP_TEST"
run_case "store with only a UI test"            1 change "$STORE" "$UI_TEST"
run_case "store with only a CLI test"           1 change "$STORE" "$CLI_TEST"
run_case "view and store, AppCore test only"    1 change "$VIEW" "$STORE" "$APPCORE_TEST"
run_case "view and store, UI test only"         1 change "$VIEW" "$STORE" "$UI_TEST"
run_case "view and store, App test"             0 change "$VIEW" "$STORE" "$APP_TEST"
run_case "view and store, one test for each"    0 change "$VIEW" "$STORE" "$UI_TEST" "$APPCORE_TEST"
run_case "skip token"                           0 "copy only [skip-app-test-check]" "$VIEW"
# More text after the token than a pipe holds (64 KB), and under Linux's 128 KB
# limit on one argument: the guard must not stop at the match and lose it.
long_tail="$(printf 'a long history of commit messages after it\n%.0s' {1..2300})"
run_case "skip token before a long history"     0 "copy only [skip-app-test-check]"$'\n\n'"$long_tail" "$VIEW"
run_case "long history without the token"       1 "copy only"$'\n\n'"$long_tail" "$VIEW"

status=0
"$REPO/script/check_app_layer_changes_have_tests.sh" no-such-ref >/dev/null 2>&1 || status=$?
cases=$((cases + 1))
if [[ "$status" != 2 ]]; then
    echo "FAIL: unknown base ref: expected exit 2, got $status" >&2
    failures=$((failures + 1))
fi

if [[ "$failures" != 0 ]]; then
    echo "✗ $failures of $cases app-layer guard cases failed." >&2
    exit 1
fi
echo "✓ All $cases app-layer guard cases passed."
