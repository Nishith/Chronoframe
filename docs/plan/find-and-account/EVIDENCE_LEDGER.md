# Find and account — evidence ledger (owner rows)

Status: built on `feature/find-and-account` (2026-12-01). No row is run. Only Nishith marks a row.

| Row | What to run | Pass when | Status | Evidence |
|---|---|---|---|---|
| H-FAA-1 | Organize a 10,000-file source to an external drive; on the Summary card choose "See Every File…"; then copy the same folder again ("Already up to date") and choose "See Every File…" | Sheet opens in under 2 s; "Copied" rows equal the receipt viewer's row count minus sidecars; no "Not confirmed" row and no "differ by" note after a clean copy; the accounted-for line above is unchanged. After the second copy: every file reads "Already There", and Find a Photo lists a file once as copied and once as already in your library. | todo-hardware | screenshot |
| H-FAA-2 | History → Find a Photo → type a known original name; then eject the drive and search again; then rename the destination folder, open History on it and search again | Mounted: the row shows the destination path, "Copied on <date>" and "Present". Ejected: "Unavailable", never "Missing"; Reveal in Finder is disabled. After the rename: the row shows the new path and "Present". | todo-hardware | 2 screenshots |
| H-FAA-3 | With the drive ejected, Undo that copy from History | Title "Undo not finished"; message says the copies could not be checked and nothing was removed; after remount every copy is still present | todo-hardware | screenshot + `ls` |
| H-FAA-4 | VoiceOver through the sheet and the Find a Photo list, English and German | Outcome, role and presence are read for each row; no clipped German label | todo-hardware | note |
| H-FAA-5 | UI-test lane: `xcodebuild -project ui/Chronoframe.xcodeproj -scheme Chronoframe -destination "platform=macOS" test` | Exit 0, including `testAccessibilityAuditAcrossScenarios` and `testHistoryScenarioShowsArchiveSearchAndArtifactActions` | todo-hardware | command output |
| H-FAA-6 | Import 20 items from Apple Photos, at least one edited and one with an `.aae`; then open the sheet and search one name | Edited version and sidecar are listed under their photo; rows say "From Apple Photos"; `run_outcome_*.json` in `.organize_logs` has `photosAssetIdentifier` on those items | todo-hardware | screenshot + `grep -c photosAssetIdentifier` |
