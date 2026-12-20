# CLAUDE.md

@AGENTS.md

`AGENTS.md` (imported above) is the project guide for every agent: safety invariants, architecture, commands, CI, work tracking and what needs the owner's OK. Keep shared guidance there. This file holds only what is specific to Claude Code.

## Session start

Run `script/backlog_snapshot.sh` at the start of a session and after compaction, then read `.tmp/BACKLOG.md`. In a cloud session, attach `Nishith/chronoframe-planning` first.

## Tools in this repo

- **Shell wrapper.** Use `script/swift_local.sh` for builds, tests, guards and the CLI. The project permissions allow its build, test and guard subcommands and each `script/check_*.sh` guard by name; add a new guard to `.claude/settings.json` too. `script/swift_local.sh cli` asks first, because it can copy into or revert a real library. Arbitrary `/bin/zsh -lc "..."` strings are not allowed, because they would bypass the deny list. The lists prevent accidents; they are not a security boundary.
- **Subagents** (`.claude/agents/`, generated from `docs/plan/next-half/claude-config/agents/`): `cf-implementer` (Sonnet) builds one work package of a `docs/plan/<plan>` folder, tests first; `cf-reviewer` (Sonnet) reviews it read-only; `cf-data-entry` (Haiku) updates plan ledgers from facts you supply. Each brief names `PLAN_DIR` and the WP. Edit the copies under `docs/plan/next-half/claude-config/agents/` and re-copy, so the two stay identical.
- **Project skills** (`.claude/skills/`): `run-chronoframe` (build, launch and drive the app safely), `add-invariant` (new or changed safety invariant), `localization-check` (German catalog check), `release-archive` (Mac App Store archive and upload preparation).

## Worktrees

Other sessions may switch the shared checkout. For parallel work, use your own worktree under `.claude/worktrees/`, and run `git worktree remove` on it before you finish (Antigravity also opens this repo).
