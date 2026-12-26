#!/usr/bin/env bash
# Prints "tested=true" when a pull request's CI already passed on exactly these files.
#
# Usage: ci_tree_already_tested.sh COMMIT_SHA   (needs `gh`, GH_TOKEN and GITHUB_REPOSITORY)
#
# Branch protection makes a pull request catch up with main before it merges, so the
# squash commit normally has the same git tree as the pull request's head. Same tree and
# a green CI run there means a run on main would repeat the same work. Anything else,
# including an API error, prints "tested=false" and CI runs in full.
set -uo pipefail

sha="${1:?usage: ci_tree_already_tested.sh COMMIT_SHA}"
repo="${GITHUB_REPOSITORY:?GITHUB_REPOSITORY is not set}"

not_tested() { echo "Running CI: $1" >&2; echo "tested=false"; exit 0; }

tree="$(gh api "repos/$repo/git/commits/$sha" --jq .tree.sha)" || not_tested "could not read $sha."
heads="$(gh api "repos/$repo/commits/$sha/pulls" \
    --jq ".[] | select(.merge_commit_sha == \"$sha\") | .head.sha")" || not_tested "could not list pull requests."
[[ -n "$heads" ]] || not_tested "no merged pull request produced $sha."

for head in $heads; do
    head_tree="$(gh api "repos/$repo/git/commits/$head" --jq .tree.sha)" || continue
    [[ "$head_tree" == "$tree" ]] || continue
    passed="$(gh api "repos/$repo/actions/workflows/ci.yml/runs?head_sha=$head&event=pull_request&status=success" \
        --jq .total_count)" || continue
    if [[ "$passed" =~ ^[1-9][0-9]*$ ]]; then
        echo "Skipping CI: pull request head $head has the same tree ($tree) and its CI passed." >&2
        echo "tested=true"
        exit 0
    fi
done
not_tested "no green pull request run on tree $tree."
