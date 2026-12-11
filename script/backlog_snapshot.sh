#!/bin/bash
# Write a read-only snapshot of the planning tracker to .tmp/BACKLOG.md.
#
# Why this exists: pending work is tracked as issues in a separate private
# repository (Nishith/chronoframe-planning), not in files in this tree. An agent
# that loses its context, or a new session picking up a branch, still needs the
# backlog and the active issue's checklist within reach. This script generates
# that copy on demand. The copy lives under .tmp/, which is ignored, so it is
# never committed and cannot drift from the tracker the way hand-kept progress
# files did.
#
# Usage:
#   script/backlog_snapshot.sh          # backlog, plus the issue this branch names
#   script/backlog_snapshot.sh 12       # backlog, plus issue 12 in full
#
# The active issue is taken from the argument, or else from the first (oldest)
# commit on this branch that names "<owner>/chronoframe-planning#N" in full.
#
# It never fails a session: when the tracker cannot be reached it removes any old
# snapshot (a stale one would mislead), says why on stderr, and exits 0.
set -euo pipefail

repo_root="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
tracker="${CHRONOFRAME_TRACKER_REPO:-Nishith/chronoframe-planning}"
out="${CHRONOFRAME_BACKLOG_OUT:-$repo_root/.tmp/BACKLOG.md}"
base_ref="${CHRONOFRAME_BACKLOG_BASE:-origin/main}"
page_size="${CHRONOFRAME_BACKLOG_PAGE_SIZE:-100}"
active="${1:-}"

give_up() {
    rm -f "$out"
    echo "backlog_snapshot: $1" >&2
    echo "backlog_snapshot: no snapshot written. Status lives in https://github.com/$tracker/issues" >&2
    exit 0
}

if [[ -n "$active" && ! "$active" =~ ^[0-9]+$ ]]; then
    echo "backlog_snapshot: issue must be a number, got '$active'" >&2
    exit 2
fi

# The GitHub API serves at most 100 items a page. A non-number is rejected like
# a bad issue argument; a number outside 1..100 is clamped, because 0 would loop
# forever and anything above 100 would be read as a short page and stop early.
if [[ ! "$page_size" =~ ^[0-9]+$ ]]; then
    echo "backlog_snapshot: CHRONOFRAME_BACKLOG_PAGE_SIZE must be a number, got '$page_size'" >&2
    exit 2
fi
page_size=$((10#$page_size))
(( page_size < 1 )) && page_size=1
(( page_size > 100 )) && page_size=100

command -v gh >/dev/null 2>&1 || give_up "the gh CLI is not installed"

if [[ -z "$active" ]]; then
    # Match the full "owner/repo#N", escaped so the repo name is literal, and not
    # preceded or followed by a name character ("old-<repo>#4" must not match).
    tracker_re="$(printf '%s' "$tracker" | sed 's#[][\\.^$*+?(){}|/]#\\&#g')"
    if ! git -C "$repo_root" rev-parse --verify --quiet "$base_ref" >/dev/null; then
        base_ref="main"
    fi
    # --reverse: the first commit on the branch names the issue (see AGENTS.md).
    active="$(git -C "$repo_root" log --reverse --format=%B "$base_ref..HEAD" 2>/dev/null \
        | grep -ioE "(^|[^A-Za-z0-9_./-])${tracker_re}#[0-9]+([^A-Za-z0-9]|$)" \
        | head -n 1 | grep -oE '#[0-9]+' | tr -d '#' || true)"
fi

rows="$(mktemp)"
trap 'rm -f "$rows"' EXIT

# One row per open issue: sort key, milestone, number, title, labels. The sort
# key is the milestone's due date, or 9998 for a milestone with no due date, or
# 9999 for no milestone at all, so that order is: dated milestones by date, then
# undated ones, then "No milestone" last.
# Paged by hand; --paginate can stop after the first page in some sessions.
# The first line of each response is the size of the page as the API returned
# it. Whether to ask for another page is decided from that, not from the rows
# left after pull requests are filtered out: a full page that holds even one
# pull request would otherwise look short and end the listing early.
page=1
while :; do
    response="$(gh api "repos/$tracker/issues?state=open&per_page=$page_size&page=$page" --jq '
        (length | tostring),
        (.[] | select(.pull_request | not)
         | [(.milestone.due_on // (if .milestone then "9998" else "9999" end)), (.milestone.title // "No milestone"),
            (.number | tostring), .title, ([.labels[].name] | join(", "))]
         | @tsv)' 2>/dev/null)" || give_up "could not read $tracker (not signed in, or the repository is not attached to this session)"
    returned="${response%%$'\n'*}"
    [[ "$returned" =~ ^[0-9]+$ ]] || give_up "unexpected answer from $tracker while listing issues"
    if [[ "$response" == *$'\n'* ]]; then
        printf '%s\n' "${response#*$'\n'}" >>"$rows"
    fi
    [[ "$returned" -lt "$page_size" ]] && break
    page=$((page + 1))
done

# Sort by sort key, then milestone title, then issue number, so that milestones
# sharing a key (undated ones) stay together and each heading prints once.
render_rows() {
    sort -t "$(printf '\t')" -k1,1 -k2,2 -k3,3n | awk -F '\t' '
        $2 != current {
            current = $2
            due = ($1 >= "9998") ? "" : " (due " substr($1, 1, 10) ")"
            printf "\n### %s%s\n\n", current, due
        }
        { printf "- %s: %s%s\n", $3, $4, ($5 == "" ? "" : " [" $5 "]") }'
}

mkdir -p "$(dirname "$out")"
{
    echo "# Chronoframe backlog snapshot"
    echo
    echo "Generated $(date -u '+%Y-%m-%d %H:%M UTC') from https://github.com/$tracker/issues"
    echo
    echo "Do not edit or commit this file. Status lives in the tracker; re-run"
    echo "\`script/backlog_snapshot.sh\` to refresh."
    echo

    if [[ -n "$active" ]]; then
        # Captured, not streamed: on an HTTP error gh skips --jq and prints the
        # raw JSON error body, which must not end up in the snapshot.
        if issue_text="$(gh api "repos/$tracker/issues/$active" --jq '
            "## Active issue " + (.number | tostring) + ": " + .title + "\n\n"
            + "State: " + .state
            + " · Milestone: " + (.milestone.title // "none")
            + " · Labels: " + ([.labels[].name] | join(", ")) + "\n\n"
            + (.body // "(no description)") + "\n"' 2>/dev/null)"; then
            printf '%s\n' "$issue_text"
        else
            echo "## Active issue $active could not be read"
        fi
        echo
    else
        echo "No active issue: no commit on this branch names \`$tracker#N\`."
        echo
    fi

    echo "## Open issues by milestone"
    if [[ ! -s "$rows" ]]; then
        echo
        echo "None."
    else
        render_rows <"$rows"
    fi
} >"$out"

echo "backlog_snapshot: wrote $out ($(wc -l <"$rows" | tr -d ' ') open issues)"
