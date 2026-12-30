#!/usr/bin/env bash
#
# Guards against shipping App-layer behavior changes with no test change.
#
# Why this exists: negative/regression tests in this repo cluster in the pure
# ChronoframeCore executors, because the coverage gate and the AGENTS-INVARIANT
# script both bite there. The App layer — SwiftUI views, view-models,
# coordinators, and the @MainActor stores — is where most user-visible bugs
# slip through, and fixes there have repeatedly landed with no accompanying
# test (e.g. a 7-source-file scrub with a single trivial test edit).
#
# The check is a heuristic nudge, not a proof: if the diff touches App-layer
# source, it must also touch a test that can reach that source:
#     ui/Sources/ChronoframeApp/          -> ui/Tests/ChronoframeAppTests/
#                                            or ui/Xcode/UITests/
#     ui/Sources/ChronoframeAppCore/Stores/ -> ui/Tests/ChronoframeAppCoreTests/
#                                            or ui/Tests/ChronoframeAppTests/
# A change in both needs both rules met. It cannot verify the test is
# *relevant* — code review still owns that — but it makes "fix with zero
# tests" a deliberate, visible choice instead of the default.
#
# script/test_app_layer_test_guard.sh covers these rules.
#
# Usage:
#     script/check_app_layer_changes_have_tests.sh [BASE_REF]
#
# BASE_REF defaults to origin/main (falling back to main). The diff examined
# is merge-base(BASE_REF, HEAD)..HEAD, i.e. everything this branch adds.
#
# Escape hatch: for a genuinely test-free change (pure copy, styling, asset,
# or comment edits), include the literal token [skip-app-test-check] in any
# commit message on the branch. Use it sparingly and say why.

set -euo pipefail

ROOT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
cd "$ROOT_DIR"

# App-layer source globs: the view/store/coordinator code that the coverage
# gate does not meaningfully reach. Core executors are intentionally excluded
# — they are covered by the coverage gate and the invariants script.
# A Core test cannot see a view, so each layer names the test folders that can.
VIEW_REGEX='^ui/Sources/ChronoframeApp/'
VIEW_TEST_REGEX='^ui/Tests/ChronoframeAppTests/|^ui/Xcode/UITests/'
STORE_REGEX='^ui/Sources/ChronoframeAppCore/Stores/'
STORE_TEST_REGEX='^ui/Tests/ChronoframeAppCoreTests/|^ui/Tests/ChronoframeAppTests/'
SKIP_TOKEN='[skip-app-test-check]'

# Resolve the base ref.
BASE_REF="${1:-}"
if [[ -z "$BASE_REF" ]]; then
    if git rev-parse --verify --quiet origin/main >/dev/null; then
        BASE_REF="origin/main"
    else
        BASE_REF="main"
    fi
fi

if ! git rev-parse --verify --quiet "$BASE_REF" >/dev/null; then
    echo "Base ref '$BASE_REF' not found; nothing to compare against." >&2
    echo "Pass an explicit base: $(basename "${BASH_SOURCE[0]}") <ref>" >&2
    exit 2
fi

MERGE_BASE="$(git merge-base "$BASE_REF" HEAD)"
DIFF_RANGE="${MERGE_BASE}..HEAD"

changed_files="$(git diff --name-only "$DIFF_RANGE")"

if [[ -z "$changed_files" ]]; then
    echo "✓ No commits on this branch beyond ${BASE_REF}; nothing to check."
    exit 0
fi

matching() {
    printf '%s\n' "$changed_files" | grep -E "$1" || true
}

view_changes="$(matching "$VIEW_REGEX")"
store_changes="$(matching "$STORE_REGEX")"

if [[ -z "$view_changes" && -z "$store_changes" ]]; then
    echo "✓ No App-layer source changes in ${DIFF_RANGE}; nothing to check."
    exit 0
fi

view_untested=""
store_untested=""
if [[ -n "$view_changes" && -z "$(matching "$VIEW_TEST_REGEX")" ]]; then
    view_untested="$view_changes"
fi
if [[ -n "$store_changes" && -z "$(matching "$STORE_TEST_REGEX")" ]]; then
    store_untested="$store_changes"
fi

if [[ -z "$view_untested" && -z "$store_untested" ]]; then
    n_app="$(printf '%s\n' "$view_changes" "$store_changes" | grep -c .)"
    n_test="$(matching "$VIEW_TEST_REGEX|$STORE_TEST_REGEX" | grep -c .)"
    echo "✓ ${n_app} App-layer source file(s) changed alongside ${n_test} test file(s)."
    exit 0
fi

# App-layer source changed with no matching test change. Honor the escape hatch.
commit_messages="$(git log --format='%B' "$DIFF_RANGE")"
# Not `printf | grep -q`: grep exits at the first match, and under pipefail the
# writer's SIGPIPE then reads as a missing token.
if grep -qF -- "$SKIP_TOKEN" <<<"$commit_messages"; then
    echo "⚠ App-layer source changed with no test change, but ${SKIP_TOKEN} is present — skipping."
    exit 0
fi

echo "✗ App-layer source changed in ${DIFF_RANGE} with no accompanying test change:" >&2
if [[ -n "$view_untested" ]]; then
    echo >&2
    printf '%s\n' "$view_untested" | sed 's/^/    /' >&2
    echo "  needs a change under ui/Tests/ChronoframeAppTests/ or ui/Xcode/UITests/" >&2
fi
if [[ -n "$store_untested" ]]; then
    echo >&2
    printf '%s\n' "$store_untested" | sed 's/^/    /' >&2
    echo "  needs a change under ui/Tests/ChronoframeAppCoreTests/ or ui/Tests/ChronoframeAppTests/" >&2
fi
echo >&2
echo "  Add or update a test for this change. The App layer (views, view-models," >&2
echo "  coordinators, stores) is where most bugs slip past the coverage gate." >&2
echo "  If this change genuinely has no testable behavior (pure copy, styling," >&2
echo "  asset, or comment edits), add ${SKIP_TOKEN} to a commit message and say why." >&2
exit 1
