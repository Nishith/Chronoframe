#!/usr/bin/env python3
"""Print why a process crashed, from the report macOS writes for it.

Usage: script/print_crash_report.py PID [SECONDS_TO_WAIT]
"""
import json
import pathlib
import sys
import time

REPORTS = pathlib.Path.home() / "Library/Logs/DiagnosticReports"


def find_report(pid):
    """The newest report from the last ten minutes for this process, or None."""
    recent = time.time() - 600
    for path in sorted(REPORTS.glob("*.ips"), key=lambda p: p.stat().st_mtime, reverse=True):
        if path.stat().st_mtime < recent:
            return None
        try:
            # The first line is a short header; the report itself follows it.
            report = json.loads(path.read_text().split("\n", 1)[1])
        except (OSError, ValueError, IndexError):
            continue  # Not a report, or still being written.
        if report.get("pid") == pid:
            return path, report
    return None


def describe(report):
    for key in ("exception", "termination", "asi", "lastExceptionBacktrace"):
        if report.get(key):
            yield f"{key}: {json.dumps(report[key])[:2000]}"
    images = report.get("usedImages", [])
    for index, thread in enumerate(report.get("threads", [])):
        if not thread.get("triggered"):
            continue
        yield f"crashed thread {index} {thread.get('name', '')} {thread.get('queue', '')}".rstrip()
        for number, frame in enumerate(thread.get("frames", [])[:40]):
            position = frame.get("imageIndex", -1)
            image = images[position].get("name", "?") if 0 <= position < len(images) else "?"
            yield f"  {number} {image} {frame.get('symbol', '?')} + {frame.get('symbolLocation', frame.get('imageOffset', 0))}"


def main():
    pid = int(sys.argv[1])
    deadline = time.time() + float(sys.argv[2] if len(sys.argv) > 2 else 60)
    while True:
        found = find_report(pid)
        if found:
            print(f"crash report: {found[0].name}")
            print("\n".join(describe(found[1])))
            return 0
        if time.time() > deadline:
            print(f"no crash report for process {pid} in {REPORTS}")
            return 1
        time.sleep(2)


if __name__ == "__main__":
    sys.exit(main())
