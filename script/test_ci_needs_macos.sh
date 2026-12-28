#!/usr/bin/env bash
# Checks script/ci_needs_macos.sh against throwaway repositories.
set -euo pipefail

detector="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)/ci_needs_macos.sh"
work="$(mktemp -d)"
trap 'find "$work" -delete' EXIT
failures=0

git_quiet() { git -c user.name=ci -c user.email=ci@localhost -c core.hooksPath=/dev/null "$@" >/dev/null 2>&1; }
put() { mkdir -p "$(dirname "$1")"; echo "${2:-changed}" >"$1"; }

# new_repo NAME: a base commit where one test reads docs/FAQ.md and another reads marketing/.
new_repo() {
    mkdir "$work/$1"
    cd "$work/$1"
    git_quiet init -b main
    put ui/Sources/App.swift "code"
    put ui/Tests/DocTests.swift 'read("docs/FAQ.md")'
    put ui/Tests/FolderTests.swift 'root.appendingPathComponent("marketing")'
    put docs/GUIDE.md "guide"
    git_quiet add --all
    git_quiet commit -m base
    git_quiet checkout -b change
}

# Commit the working tree on the branch and check it out merged, as GitHub does.
merge_change() {
    git_quiet add --all
    git_quiet commit -m change
    git_quiet checkout main
    git_quiet merge --no-ff -m merge change
}

expect() {
    local want="$1" name="$2" event="${3:-pull_request}" got
    got="$(EVENT_NAME="$event" "$detector" 2>/dev/null)"
    if [[ "$got" == "macos=$want" ]]; then
        echo "ok   $name"
    else
        echo "FAIL $name: wanted macos=$want, got '$got'" >&2
        failures=$((failures + 1))
    fi
}

# case_of WANT NAME FILE...: a pull request that writes those files.
case_of() {
    local want="$1" name="$2" file
    shift 2
    new_repo "${name// /-}"
    for file in "$@"; do put "$file"; done
    merge_change
    expect "$want" "$name"
}

case_of false "a guide" docs/GUIDE.md
case_of false "website and root notes" site/index.html NOTES.md reports/plan.md
case_of true "source" ui/Sources/App.swift
case_of true "a guide with source" docs/GUIDE.md ui/Sources/App.swift
case_of true "a document a test reads" docs/FAQ.md
case_of true "a document a test reads in another case" docs/faq.md
case_of true "a folder a test reads" marketing/copy.txt
case_of true "a workflow" .github/workflows/ci.yml
case_of true "a script" script/tool.sh
case_of true "a test fixture" tests/fixtures/a.json
case_of true "a root file that is not markdown" profiles.yaml
case_of true "a nested file outside the documentation folders" ui/README-new.md
case_of true "a name git has to quote" "docs/Übersicht.md"

new_repo move
git_quiet mv ui/Sources/App.swift docs/App.swift
merge_change
expect true "source moved into docs"

new_repo link
ln -s ../../docs/GUIDE.md ui/Sources/guide
put docs/GUIDE.md
merge_change
expect true "a repository with a symbolic link"

new_repo push
put docs/GUIDE.md
merge_change
expect true "a push" push
git_quiet checkout change
expect true "a commit that is not a merge"

if (( failures > 0 )); then
    echo "$failures case(s) failed." >&2
    exit 1
fi
