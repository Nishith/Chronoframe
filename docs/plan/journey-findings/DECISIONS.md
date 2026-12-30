# Journey findings: decisions

Decisions behind the fixes for the findings of the 2.1 journey and scale tests (`Nishith/chronoframe-planning#170`). Status is in that issue, not here.

## Owner decisions (2026-12-29, asked once, answered in chat)

- **D-JF-01 A followed folder is announced once (approved).** A saved folder that was renamed or moved is still followed. When its new place is saved, the app shows the message Deduplicate's recent folders already used ("“X” was moved or renamed and is now at Y. Chronoframe is using it there."). This covers the Organize source and destination, the Deduplicate folder, Verify and Watched Folders.
- **D-JF-02 Unreadable source files count only in a row (approved).** Five unreadable source files in a row stop a copy (INV-11). They never count toward the 20 total failures, so scattered bad files don't stop a large copy. Each is listed as a problem.

## Judgement calls (made while implementing)

- **D-JF-101 A source file that is gone does not count.** The owner's decision is about files that can't be read, which point at a failing drive. A file deleted since the preview doesn't, so it stays a plain skip, as the `execution_missing_source_abort` golden output has recorded since May 2026.
- **D-JF-102 A saved profile's folder is announced too.** It goes through the same code as the Organize folders.
- **D-JF-103 A folder that moved somewhere it can't be used keeps its own message.** A source now inside the destination says that it overlaps, not that it is in use there.
- **D-JF-104 A layout change or undo that moved nothing says so.** It reads "Nothing was moved", never as a finished change, and layout runs show no copy tiles.
- **D-JF-105 Undoing a layout change removes only folders it emptied.** Removal uses `unlinkat(AT_REMOVEDIR)`, which fails on a folder that holds anything, hidden files included.
- **D-JF-106 Verify follows the chosen folder when it is a link, and nothing below it.** INV-15 still holds inside the folder.
- **D-JF-107 A Photos staging folder whose queue is busy is looked at three more times (0.5, 2 and 5 seconds).** Only a definite "not referenced" removes it. After that the next launch decides, as before. `OrganizerDatabase` keeps no busy timeout on read-only opens, because other callers rely on a fast answer.
- **D-JF-108 The stale-preview sentence names no cause.** Dates, event names and the layout all make a preview stale, so it says "You made changes since this preview."
- **D-JF-109 The five-in-a-row stop covers files that become unreadable after the preview.** A file that can't be read while planning never becomes a copy job, so any number of them leaves the rest of the copy to finish. They are already listed by name before the copy starts. The behavior is unchanged; INV-11, the engine spec and Troubleshooting now say so (review of Nishith/Chronoframe#382).
