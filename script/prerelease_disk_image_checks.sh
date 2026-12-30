#!/usr/bin/env bash
#
# Pre-release checks on real volumes, for the owner's Mac. Not a CI guard: attaching and
# detaching disk images is racy on hosted runners.
#
# Organizes a small generated source with the command-line tool into throwaway disk images:
#   1. A nearly full APFS volume: the tool says it is out of space and waits. Interrupted
#      there, it has installed only whole copies and left the source untouched; with room
#      made, a second run finishes and no temporary file remains.
#   2. A case-sensitive APFS source with names that differ only by case: nothing is
#      overwritten (INV-04) and the RAW keeps one partner's name (INV-37).
#   3. A source volume ejected during the copy: the run stops instead of skipping every
#      file left, although the folder it was mounted on is still there. With the volume
#      back, a second run copies the rest.
#
# Everything it creates is inside one temporary folder, images are detached on exit, and
# the tool runs with a home folder inside that folder. No sudo.
#
# Usage: script/prerelease_disk_image_checks.sh
# CHRONOFRAME_CLI=/path/to/ChronoframeCLI skips the build.
set -euo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
WORK="$(mktemp -d "${TMPDIR:-/tmp}/chronoframe-disk-images.XXXXXX")"
WORK="$(cd "$WORK" && pwd -P)"
MOUNTS=()
CLI_PID=""
FAILURES=0

cleanup() {
    local mount still_mounted=0
    if [[ -n "$CLI_PID" ]] && kill -0 "$CLI_PID" 2>/dev/null; then
        kill -KILL "$CLI_PID" 2>/dev/null || true
        wait "$CLI_PID" 2>/dev/null || true
    fi
    for mount in ${MOUNTS[@]+"${MOUNTS[@]}"}; do
        hdiutil detach "$mount" -quiet 2>/dev/null \
            || { sleep 3; hdiutil detach "$mount" -force -quiet 2>/dev/null; } \
            || { echo "Could not detach $mount; detach it by hand." >&2; still_mounted=1; }
    done
    # Never delete through a volume that is still mounted.
    if [[ "$still_mounted" == 0 ]]; then
        rm -rf "$WORK"
    fi
}
trap cleanup EXIT
trap 'exit 130' INT TERM

pass() { echo "  PASS: $1"; }
fail() { echo "  FAIL: $1"; FAILURES=$((FAILURES + 1)); }
check() { # check DESCRIPTION COMMAND...
    local description="$1"
    shift
    if "$@"; then pass "$description"; else fail "$description"; fi
}

# attach NAME SIZE FILESYSTEM: creates an image and mounts it at $WORK/NAME.
attach() {
    hdiutil create -quiet -size "$2" -type SPARSE -fs "$3" -volname "CF$1" "$WORK/$1.sparseimage"
    mkdir -p "$WORK/$1"
    hdiutil attach -quiet -nobrowse -mountpoint "$WORK/$1" "$WORK/$1.sparseimage"
    MOUNTS+=("$WORK/$1")
}

# One "hash  path" line per file, for before-and-after comparison.
manifest() {
    (cd "$1" && find . -type f -exec shasum -a 256 {} + | sort -k 2)
}

# Organized files only: not Chronoframe's records, nor copies not yet given their name.
organized_files() {
    find "$1" -type f ! -path '*/.*' ! -name '.*' ! -name '*.tmp'
}

hashes() {
    local file
    organized_files "$1" | while IFS= read -r file; do
        shasum -a 256 "$file" | cut -d' ' -f1
    done | sort
}

if [[ -n "${CHRONOFRAME_CLI:-}" ]]; then
    CLI="$CHRONOFRAME_CLI"
else
    echo "Building the command-line tool..."
    BUILD_ENV=(env HOME="$ROOT/.tmp/home" CLANG_MODULE_CACHE_PATH="$ROOT/.tmp/modulecache"
        SWIFTPM_MODULECACHE_OVERRIDE="$ROOT/.tmp/modulecache")
    mkdir -p "$ROOT/.tmp/home" "$ROOT/.tmp/modulecache"
    "${BUILD_ENV[@]}" swift build --package-path "$ROOT/ui" --disable-sandbox --product ChronoframeCLI
    CLI="$("${BUILD_ENV[@]}" swift build --package-path "$ROOT/ui" --disable-sandbox --show-bin-path)/ChronoframeCLI"
fi

mkdir -p "$WORK/home/Library/Application Support"
run_cli() {
    env HOME="$WORK/home" CFFIXED_USER_HOME="$WORK/home" "$CLI" "$@"
}

echo
echo "1. Nearly full APFS volume"
# 1 GiB, big enough for APFS to report space it won't allocate (chronoframe-planning#84).
attach nearfull 1g APFS
mkdir -p "$WORK/nearfull-source" "$WORK/nearfull/library"
total=20
for index in $(seq -w 1 "$total"); do
    head -c 5242880 /dev/urandom > "$WORK/nearfull-source/IMG_20240615_1000$index.jpg"
done
# Leave about 80 MB for 100 MB of files. The tool keeps 64 MB unused, so it pauses after
# a few; if it trusted the reported free space further, copies would fail instead.
free_kb="$(df -k "$WORK/nearfull" | awk 'NR == 2 { print $4 }')"
mkfile "$((free_kb - 80 * 1024))k" "$WORK/nearfull/filler"
manifest "$WORK/nearfull-source" > "$WORK/nearfull-source.before"

log="$WORK/nearfull.log"
# Unbuffered, so the warning reaches the log while the tool is still waiting.
env HOME="$WORK/home" CFFIXED_USER_HOME="$WORK/home" NSUnbufferedIO=YES \
    "$CLI" --source "$WORK/nearfull-source" --dest "$WORK/nearfull/library" --yes >"$log" 2>&1 &
CLI_PID=$!
# Short of space, the tool says so and waits for room rather than failing.
for ((waited = 0; waited < 120; waited++)); do
    grep -q "Insufficient disk space" "$log" && break
    kill -0 "$CLI_PID" 2>/dev/null || break
    sleep 1
done
check "reports that the destination is out of space" grep -q "Insufficient disk space on destination" "$log"
check "no copy failed while the volume filled" test -z "$(grep -E "ERROR|No space left|Copy failed" "$log" || true)"
if kill -0 "$CLI_PID" 2>/dev/null; then
    echo "  The tool is waiting for space; interrupting it."
    kill -INT "$CLI_PID"
fi
for ((waited = 0; waited < 30; waited++)); do
    kill -0 "$CLI_PID" 2>/dev/null || break
    sleep 1
done
status=0
if kill -0 "$CLI_PID" 2>/dev/null; then
    fail "stops when interrupted"
    kill -KILL "$CLI_PID"
fi
wait "$CLI_PID" || status=$?
CLI_PID=""
check "ends unsuccessfully (exit $status)" test "$status" -ne 0
sed 's/^/    | /' "$log"

installed="$(organized_files "$WORK/nearfull/library" | wc -l | tr -d ' ')"
echo "  Installed before the interrupt: $installed of $total. Files left in the destination:"
(cd "$WORK/nearfull/library" && find . -type f ! -name '.organize_*' | sort | sed 's/^/    | /')
check "did not copy everything" test "$installed" -lt "$total"
partial="$(comm -23 <(hashes "$WORK/nearfull/library") <(cut -d' ' -f1 "$WORK/nearfull-source.before" | sort))"
check "leaves no partial file: every installed file matches a source file" test -z "$partial"
check "leaves the source untouched" diff <(manifest "$WORK/nearfull-source") "$WORK/nearfull-source.before"

# An interrupt exits at once, like a crash, so temporary copies may remain until the next run.
rm -f "$WORK/nearfull/filler"
status=0
run_cli --source "$WORK/nearfull-source" --dest "$WORK/nearfull/library" --yes >"$log" 2>&1 || status=$?
check "with room made, a second run finishes (exit $status)" test "$status" -eq 0
if [[ "$status" != 0 ]]; then
    sed 's/^/    | /' "$log"
fi
check "every source file arrived intact" \
    test -z "$(comm -13 <(hashes "$WORK/nearfull/library") <(cut -d' ' -f1 "$WORK/nearfull-source.before" | sort))"
check "no temporary file remains" test -z "$(find "$WORK/nearfull/library" -name '*.tmp')"
check "leaves the source untouched after the second run" \
    diff <(manifest "$WORK/nearfull-source") "$WORK/nearfull-source.before"

echo
echo "2. Names that differ only by case"
attach casesensitive 100m "Case-sensitive APFS"
source_dir="$WORK/casesensitive/source/trip"
mkdir -p "$source_dir"
printf 'raw' > "$source_dir/IMG_20240615_103000.CR3"
printf 'jpeg upper' > "$source_dir/IMG_20240615_103000.JPG"
printf 'jpeg lower' > "$source_dir/IMG_20240615_103000.jpg"
check "the volume keeps both names" test "$(find "$source_dir" -type f | wc -l | tr -d ' ')" = 3
manifest "$WORK/casesensitive/source" > "$WORK/case-source.before"
cut -d' ' -f1 "$WORK/case-source.before" | sort > "$WORK/case-source.hashes"

# check_case_destination LABEL DESTINATION EXISTING_FILES
check_case_destination() {
    local label="$1" destination="$2" existing="$3" log="$WORK/case.log" status=0 files stems
    run_cli --source "$WORK/casesensitive/source" --dest "$destination" --yes >"$log" 2>&1 || status=$?
    check "$label: organizes (exit $status)" test "$status" -eq 0
    if [[ "$status" != 0 ]]; then
        sed 's/^/    | /' "$log"
    fi
    files="$(organized_files "$destination" | sed "s|^$destination/||" | sort)"
    printf '%s\n' "$files" | sed 's/^/    | /'
    check "$label: keeps every file" test "$(printf '%s\n' "$files" | grep -c .)" = "$((3 + existing))"
    check "$label: every source file arrived intact" \
        test -z "$(comm -13 <(hashes "$destination") "$WORK/case-source.hashes")"
    check "$label: no two names differ only by case" \
        test -z "$(printf '%s\n' "$files" | tr '[:upper:]' '[:lower:]' | sort | uniq -d)"
    stems="$(printf '%s\n' "$files" | grep -i -E '\.(cr3|jpg)$' | sed 's/\.[^.]*$//' | tr '[:upper:]' '[:lower:]' | sort | uniq -d | grep -c . || true)"
    check "$label: the RAW shares its name with one JPEG" test "$stems" = 1
}

mkdir -p "$WORK/casesensitive/library" "$WORK/plain-library"
check_case_destination "case-sensitive destination" "$WORK/casesensitive/library" 0

check_case_destination "case-insensitive destination" "$WORK/plain-library" 0

# A file already there whose name differs only by case from the first one planned.
mkdir -p "$WORK/occupied-library/2024/06/15"
printf 'already here' > "$WORK/occupied-library/2024/06/15/2024-06-15_001.jpg"
before="$(shasum -a 256 "$WORK/occupied-library/2024/06/15/2024-06-15_001.jpg" | cut -d' ' -f1)"
check_case_destination "occupied destination" "$WORK/occupied-library" 1
after="$(shasum -a 256 "$WORK/occupied-library/2024/06/15/2024-06-15_001.jpg" | cut -d' ' -f1)"
check "occupied destination: the existing file is unchanged" test "$before" = "$after"
check "leaves the source untouched" diff <(manifest "$WORK/casesensitive/source") "$WORK/case-source.before"

echo
echo "3. Source volume ejected during the copy"
attach ejected 1g APFS
mkdir -p "$WORK/ejected/source/trip" "$WORK/ejected-library"
total=60
for index in $(seq -w 1 "$total"); do
    folder="$WORK/ejected/source"
    [[ $((10#$index % 2)) == 0 ]] && folder="$WORK/ejected/source/trip"
    head -c 10485760 /dev/urandom > "$folder/IMG_20240615_1000$index.jpg"
done
manifest "$WORK/ejected/source" > "$WORK/ejected-source.before"
log="$WORK/ejected.log"
env HOME="$WORK/home" CFFIXED_USER_HOME="$WORK/home" NSUnbufferedIO=YES \
    "$CLI" --source "$WORK/ejected/source" --dest "$WORK/ejected-library" --yes >"$log" 2>&1 &
CLI_PID=$!
for ((waited = 0; waited < 2400; waited++)); do
    [[ "$(organized_files "$WORK/ejected-library" | wc -l)" -ge 3 ]] && break
    kill -0 "$CLI_PID" 2>/dev/null || break
    sleep 0.05
done
hdiutil detach "$WORK/ejected" -force -quiet
status=0
wait "$CLI_PID" || status=$?
CLI_PID=""
installed="$(organized_files "$WORK/ejected-library" | wc -l | tr -d ' ')"
echo "  Installed before the volume went: $installed of $total."
check "the volume went during the copy" test "$installed" -lt "$total"
check "ends unsuccessfully (exit $status)" test "$status" -ne 0
check "says the source can't be reached" grep -q "can't reach the source folder" "$log"
check "skips nothing" test -z "$(grep "skipping:" "$log" || true)"
partial="$(comm -23 <(hashes "$WORK/ejected-library") <(cut -d' ' -f1 "$WORK/ejected-source.before" | sort))"
check "leaves no partial file: every installed file matches a source file" test -z "$partial"

hdiutil attach -quiet -nobrowse -mountpoint "$WORK/ejected" "$WORK/ejected.sparseimage"
status=0
run_cli --source "$WORK/ejected/source" --dest "$WORK/ejected-library" --yes >"$log" 2>&1 || status=$?
check "with the volume back, a second run finishes (exit $status)" test "$status" -eq 0
if [[ "$status" != 0 ]]; then
    sed 's/^/    | /' "$log"
fi
check "every source file arrived intact" \
    test -z "$(comm -13 <(hashes "$WORK/ejected-library") <(cut -d' ' -f1 "$WORK/ejected-source.before" | sort))"
check "leaves the source untouched" diff <(manifest "$WORK/ejected/source") "$WORK/ejected-source.before"

echo
if [[ "$FAILURES" != 0 ]]; then
    echo "✗ $FAILURES disk-image check(s) failed."
    exit 1
fi
echo "✓ All disk-image checks passed."
