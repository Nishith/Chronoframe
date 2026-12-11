#!/usr/bin/env bash
#
# Enforces part of the Verify safety invariant (AGENTS-INVARIANT 33): Verify is
# the scrub-only slice of Library Guardian, so mirror and restore must stay
# unreachable from it. This guard fails if any Verify source file names a
# mirror or restore type or method, or the hidden Guardian navigation destination.
#
# The list includes AppState+Verify.swift (every AppState method Verify calls
# through) and GuardianAppSupport.swift (the notifier Verify posts with).
#
# Whole-line comments are skipped, so documentation that merely names these
# tokens does not trip the guard; only real code counts.
#
# Usage:
#     script/check_verify_never_reaches_mirror_or_restore.sh

set -euo pipefail

ROOT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
cd "$ROOT_DIR"

shopt -s nullglob
files=(
    ui/Sources/ChronoframeCore/GuardianVerify*.swift
    ui/Sources/ChronoframeAppCore/Services/GuardianVerify*.swift
    ui/Sources/ChronoframeAppCore/Services/SwiftGuardianVerifyEngine.swift
    ui/Sources/ChronoframeAppCore/Stores/GuardianVerify*.swift
    ui/Sources/ChronoframeAppCore/Support/GuardianVerify*.swift
    ui/Sources/ChronoframeApp/Views/Verify/*.swift
    ui/Sources/ChronoframeApp/App/AppState+Verify.swift
    ui/Sources/ChronoframeApp/App/GuardianAppSupport.swift
)

if [[ ${#files[@]} -eq 0 ]]; then
    echo "✗ No Verify source files found; the guard has nothing to check." >&2
    exit 1
fi

pattern='GuardianMirror|GuardianRestore|runMirror|runRestore|planMirror|planRestore|prepareRestore|SidebarDestination\.guardian|\.guardian\b'
status=0
for file in "${files[@]}"; do
    [[ -f "$file" ]] || continue
    if matches=$(grep -nE "$pattern" "$file" | grep -vE '^[0-9]+:[[:space:]]*(//|\*|/\*)'); then
        while IFS= read -r line; do
            echo "✗ $file:$line — Verify must not reach mirror or restore (INV-33)." >&2
        done <<< "$matches"
        status=1
    fi
done

if [[ $status -eq 0 ]]; then
    echo "✓ Verify sources never reach mirror or restore (${#files[@]} files checked)."
fi
exit $status
