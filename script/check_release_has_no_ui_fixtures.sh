#!/usr/bin/env bash
#
# Fails if a shipping build can contain the UI-test fixtures.
#
# The fixture app states, the launch hook and the layout probes compile only
# under CHRONOFRAME_UI_FIXTURES. Debug builds define it; the optimized test run
# passes it itself. No Release configuration, archive script or workflow may.
#
# Usage:
#     script/check_release_has_no_ui_fixtures.sh            # settings and scripts
#     script/check_release_has_no_ui_fixtures.sh APP        # also the built app
set -euo pipefail

FLAG="CHRONOFRAME_UI_FIXTURES"
# Long enough that the compiler stores each as text, and only UI-test hooks use them.
MARKERS=(
    "chronoframe-ui-test-scenario"
    "CHRONOFRAME_UI_TEST_SCENARIO"
    "CHRONOFRAME_UI_TEST_DISABLE_NOTIFICATIONS"
)
repo_root="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
project="$repo_root/ui/Chronoframe.xcodeproj/project.pbxproj"
status=0

fail() {
    echo "check_release_has_no_ui_fixtures: $1" >&2
    status=1
}

# SwiftPM: the only definition is the Debug-only one.
while IFS= read -r line; do
    case "$line" in
        *'.define("'"$FLAG"'", .when(configuration: .debug))'*) ;;
        *) fail "ui/Package.swift defines $FLAG outside Debug: $line" ;;
    esac
done < <(grep -E "(define\(\"|-D ?)$FLAG" "$repo_root/ui/Package.swift" || true)

# Xcode: no Release configuration names it.
while IFS= read -r configuration; do
    fail "a $configuration build configuration in project.pbxproj defines $FLAG"
done < <(awk -v flag="$FLAG" '
    /isa = XCBuildConfiguration;/ { inside = 1; found = 0; next }
    inside && index($0, flag) { found = 1 }
    inside && /^[[:space:]]*name = / {
        name = $3; sub(/;$/, "", name); gsub(/"/, "", name)
        if (found && name != "Debug") print name
        inside = 0
    }
' "$project")

# Scripts, settings files and workflows that build the app. None needs the flag.
while IFS= read -r file; do
    fail "${file#"$repo_root/"} mentions $FLAG"
done < <(grep -rlF "$FLAG" "$repo_root"/ui/*.sh "$repo_root/.github/workflows" \
    $(find "$repo_root/ui" -path "$repo_root/ui/.build" -prune -o -type f \( -name '*.xcconfig' -o -name '*.xcscheme' \) -print) \
    2>/dev/null || true)

if [[ $# -gt 0 ]]; then
    executable="$1/Contents/MacOS/Chronoframe"
    if [[ ! -f "$executable" ]]; then
        fail "no executable at $executable"
    else
        for marker in "${MARKERS[@]}"; do
            if grep -qaF "$marker" "$executable"; then
                fail "the built app contains UI-test hook ($marker): $1"
            fi
        done
    fi
fi

if [[ "$status" != 0 ]]; then
    echo "  The fixtures are for Debug builds and script/swift_local.sh release-tests only." >&2
    exit 1
fi
echo "check_release_has_no_ui_fixtures: OK"
