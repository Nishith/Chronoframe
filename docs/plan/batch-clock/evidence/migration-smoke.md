# Migration smoke (G2 step 4)

2026-12-06, worktree `.claude/worktrees/batch-clock`, branch `feature/batch-clock`. Compiled and run, not a hardware row (H-BCL-3 still needs a copy of a real destination database).

A version-4 `.organize_cache.db` was built with raw SQL in a scratch directory (never a real library): `ReviewOverrides` without the two new columns, three rows (a dated override, an event-name-only override, a kept-date decision) and `Meta.schema_version = 4`. It was opened by the CLI dry run:

```
swift run --package-path ui --disable-sandbox ChronoframeCLI --source <scratch>/src --dest <scratch>/dest --dry-run
```

Exit 0 ("1 file ready to copy."). Output of `sqlite3`:

Before:
```
schema_version: 4
ReviewOverrides columns: identity, source_path, capture_date, event_name, updated_at, date_conflict_accepted
```

After:
```
schema_version: 5
ReviewOverrides columns: identity, source_path, capture_date, event_name, updated_at,
                         date_conflict_accepted, batch_id (TEXT), bucket_tz_offset (INTEGER)
tables: ReviewOverrideBatchItems, ReviewOverrideBatches
11_dated | 1700000000.0 |       | 0 | (batch_id NULL) | (bucket_tz_offset NULL)
12_event |              | Beach | 0 | NULL            | NULL
13_kept  |              |       | 1 | NULL            | NULL
```

Every existing override survived unchanged; both new columns are NULL for them, so they behave exactly as before.
