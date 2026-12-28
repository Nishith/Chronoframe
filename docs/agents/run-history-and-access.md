# Runs, Sandbox Access And History

Feature notes for coding agents, moved out of `AGENTS.md` so they load only when needed. The safety invariants in `AGENTS.md` still govern; where this note and an invariant disagree, the invariant wins.

## Run cancellation

Run cancellation stays busy ("Stopping…") until the engine finishes and finalizes its receipt. Keep the stream consumer, security scope and destination lease alive; final counts/outcomes come from the execution result, including a successful completion already committed before the cancel click. Undo Reorganize runs directly through `ReorganizeExecutor.revert`, so `RunSessionStore` supplies its own per-operation cancellation flag and reports cancellation only when the executor stops before processing all items. Never publish a cancelled summary from the last progress sample or close import staging while workers are stopping.

Undo checks that the folder holding the copies can be reached before it takes the destination lock (`UndoDestinationUnreachableError`, for Organize, layout and Deduplicate undo). The receipt lives in that folder, so the executors' "couldn't be checked" counts never apply to an unplugged drive, and the lock would recreate a missing folder. An undo that removed nothing never reads as "Undo complete": `RunWorkspaceModel.undoProblem` drives the hero, summary, timeline and VoiceOver wording. `RunSessionStore.consume` and `RunLogStore` merge bursts of progress and of issues to one screen update per 100 ms, because each update redraws the Run screen; lines and counts are recorded at once.

## Sandbox and folder access

`ui/Packaging/Chronoframe.entitlements` enables the App Sandbox with user-selected read/write file access and security-scoped bookmarks for Developer ID distribution. Organize and dedupe rely on stored folder bookmarks; keep scoped access lifecycle changes synchronized across both flows so one mutating path is not sandbox-ready while another is not.

## Saved source folders that can't be reached

A saved source folder that can't be reached (unplugged drive, deleted, or in the Trash) is never left out quietly. `SetupCoordinator` keeps it in the saved list and publishes it as `SetupStore.unreachableSources`; Setup lists it with a remove button, and Setup preview and copy stay blocked (`blockingUnreachableSources`, `AppState.canStartSetupRun`, `RunCoordinator`) until it is back or removed. There is no "continue without it", and a profile (one folder) can't be saved while one is listed. A folder that is back but overlaps the destination stays listed the same way, described as that and reported once. Listed folders are looked at again at launch, before a preview or copy, before a folder is added or removed, when the app becomes active, when a volume mounts or unmounts, and after another destination is chosen if one was overlapping. The recheck asks the disk off the main actor (`SetupCoordinator.sourcePresenceProbe`) and applies the answer to the list as it is by then; launch still resolves on the main actor. A saved path whose bookmark couldn't be written is listed too. A selected profile and the Watched Sources and Photos imports read their own source, so the hidden list does not block them.

## History access

History owns a per-load destination security scope, including recovery and indexing. Destination bookmarks are also retained persistently by archive root under `history.destination.<base64 canonical path>` in `PreferencesStore`, independently of the current manual/profile/dedupe destination, so changing Setup during a captured run does not revoke later receipt access. Receipt detail sheets hold a scope while visible and verification holds a separate lease through completion. History refresh failures preserve the same archive's loaded snapshot; permission failures show **Reconnect your archive folder → Choose Folder…**, not empty-history claims. Reconnection must select the same canonical root, preserve Setup/profile selection, save refreshed access and reload automatically. A different root is rejected with an explanation; never silently retarget a recovery action.

Receipt sheets read and decode off the main actor while holding an independent worker security scope. Large receipts render through a bounded-height `LazyVStack`; never instantiate every receipt row eagerly. The DEBUG-only `CHRONOFRAME_UI_TEST_LARGE_RECEIPT=1` history fixture and `testLargeReceiptRendersBoundedRowsAndRemainsDismissible` exercise 10,000 app-owned fixture records without touching user media.
