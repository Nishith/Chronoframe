#!/usr/bin/env bash
# Prints "macos=false" when a pull request changes only files that no build or test reads.
#
# Usage: EVENT_NAME=pull_request ci_needs_macos.sh
#        (in a checkout of the pull request's merge commit, fetch-depth 2)
#
# ci.yml skips its macOS jobs on "false", and GitHub counts a skipped required check as
# passed, so "false" needs proof and everything else, including any error, is "true".
#
# A file can be skipped only if it is documentation, website or marketing material AND
# nothing that builds or tests the app names it or its folder. Some tests read documents
# (docs/FAQ.md, README.md); they are found by that second rule, not by a list kept here.
set -uo pipefail

# Where a build or a test would name a file it reads.
READERS=(ui tests
    script/swift_meaningful_coverage.sh
    script/run_swift_test_suites.sh
    script/compile_test_string_catalogs.sh)

needs_macos() {
    echo "Running the macOS jobs: $1" >&2
    echo "macos=true"
    exit 0
}

# True when a reader matches. git grep exits 1 for no match; anything higher is an error.
readers_match() {
    git grep -qi "$@" -- "${READERS[@]}"
    local status=$?
    (( status <= 1 )) || needs_macos "git grep failed."
    return "$status"
}

[[ "${EVENT_NAME:-}" == "pull_request" ]] || needs_macos "not a pull request."

# The merge commit's first parent is the base tip, so this is the pull request's net diff.
# --no-renames lists both ends of a move, so code moved into docs/ still counts as code.
git rev-parse --verify -q 'HEAD^2' >/dev/null || needs_macos "HEAD is not a merge commit."
changed="$(git -c core.quotePath=true diff --no-renames --name-only 'HEAD^1' HEAD)" \
    || needs_macos "could not list the changed files."
[[ -n "$changed" ]] || needs_macos "no changed files found."

# A link under ui/ could make any file a build input.
[[ -z "$(git ls-files -s | awk '$1 == "120000"')" ]] || needs_macos "the repository has symbolic links."

while IFS= read -r file; do
    case "$file" in
        docs/* | site/* | marketing/* | reports/* | research_notes/*)
            folder="${file%%/*}"
            # A quoted folder path ("docs", "../docs/plan/") means something may read all of it.
            readers_match -E -e "\"(\\.\\./)*${folder}(/[^\"./]+)*/?\"" \
                && needs_macos "a build or test file names the ${folder}/ folder."
            ;;
        */*) needs_macos "$file is outside the documentation folders." ;;
        *.md) ;;
        *) needs_macos "$file is not documentation." ;;
    esac
    readers_match -F -e "${file##*/}" && needs_macos "a build or test file mentions ${file##*/}."
done <<<"$changed"

echo "Skipping the macOS jobs: no build or test reads any changed file." >&2
echo "macos=false"
