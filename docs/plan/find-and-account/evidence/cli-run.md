# CLI end-to-end run (2026-12-01)

This is a command-line run on temporary folders, not the app. It shows the record the engine writes; it does not show the sheet or Find a Photo.

Source: `IMG_1234.JPG`, `IMG_1234.xmp`, `IMG_2000.JPG`, `notes.txt`. Command (isolated HOME as in `cf_swift.sh`):

```
echo y | swift run --package-path ui --disable-sandbox ChronoframeCLI --source <tmp>/src --dest <tmp>/dst
```

Exit 0. Last lines: `Transfer complete: 3 copied, 0 failed.` / `Done. Copied 3 files.`

`.organize_logs/` then held `audit_receipt_20261201_122354_<RUNID>.json` and `run_outcome_20261201_122354_<RUNID>.json`.

Record: scope `full`, status `finished`, receipts joined 1.

| File | Role | Outcome | Destination | Owner set |
|---|---|---|---|---|
| IMG_1234.JPG | media | copiedVerified | <dst>/2025/09/29/2025-09-29_001.JPG | no |
| IMG_1234.xmp | companion | copiedVerified | <dst>/2025/09/29/2025-09-29_001.xmp | yes |
| IMG_2000.JPG | media | copiedVerified | <dst>/2025/09/29/2025-09-29_002.JPG | no |

Left out: notes.txt (unsupportedType); counts {"unsupportedType": 1}.
