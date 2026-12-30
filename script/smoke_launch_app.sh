#!/usr/bin/env bash
#
# Launches a built app and fails unless it is still running a while later.
# It runs with a temporary home folder and stops only the process it started.
# This opens a window: it is meant for a CI runner.
#
# Usage: script/smoke_launch_app.sh APP [SECONDS]
set -euo pipefail

if [[ $# -lt 1 || $# -gt 2 ]]; then
    echo "Usage: $(basename "$0") APP [SECONDS]" >&2
    exit 2
fi
script_dir="$(cd "$(dirname "$0")" && pwd)"
executable="$1/Contents/MacOS/Chronoframe"
seconds="${2:-15}"
if [[ ! -x "$executable" ]]; then
    echo "smoke_launch_app: no executable at $executable" >&2
    exit 2
fi

home="$(mktemp -d)"
log="$home/app.log"
mkdir -p "$home/Library/Application Support"
HOME="$home" CFFIXED_USER_HOME="$home" "$executable" -ApplePersistenceIgnoreState YES >"$log" 2>&1 &
pid=$!

for ((elapsed = 0; elapsed < seconds; elapsed++)); do
    if ! kill -0 "$pid" 2>/dev/null; then
        status=0
        wait "$pid" || status=$?
        echo "smoke_launch_app: the app exited after about ${elapsed}s with status $status" >&2
        tail -n 40 "$log" >&2
        # A trap says nothing on stderr; the reason is only in the crash report.
        python3 "$script_dir/print_crash_report.py" "$pid" >&2 || true
        rm -r -f "$home"
        exit 1
    fi
    sleep 1
done

kill "$pid" 2>/dev/null || true
wait "$pid" 2>/dev/null || true
rm -r -f "$home"
echo "smoke_launch_app: still running after ${seconds}s"
