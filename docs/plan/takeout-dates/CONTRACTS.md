# Google Takeout dates — contracts

Status: **plan approved 2026-12-06**; nothing built. Prefix `TKO`. Card B10 in `docs/plan/next-half/README.md`. Read `docs/plan/next-half/AGENT_RULES.md` first.

Line numbers come from `feature/find-and-account` at 58f4f350, which is the head of PR #315 (open on 2026-12-06). This plan's base is `main` after #315 merges (D-TKO-01), so WP-00 re-verifies every quoted declaration with `grep` before any WP starts and corrects a moved line in the plan commit. UI names: tabs are Choose Folders, Preview & Copy, History, Watched Folders, Health; the copy button is "Start Copying"; user-facing words are "copy", "preview", "undo", "receipt", never "run", "revert" or "artifact" (`docs/plan/clear-path/CONTRACTS.md` C-01).

**Goal.** A user who extracts a Google Takeout into a folder and organizes it gets, for photos whose Takeout `.json` file records a different capture date than the one Chronoframe found, that date **offered** in the existing conflicting-date review, never applied on its own; and the matched `.json` is copied beside its photo as a companion (B8 rule), verified, receipted and undone with it. Nothing else about Organize changes.

**Hard wording rule (owner, 2026-11-30 and 2026-12-06).** No screen, string, doc, release note or test name written for this plan says or implies that anything is safe to delete, remove, close or cancel in Google, or that the Takeout folder is a complete or backed-up copy of a Google Photos library. Chronoframe never looks at a Google account and never says what is or is not still in Google Photos. C-10 holds the exact copy and a banned-phrase test.

## Facts this design rests on (verified 2026-12-06 at 58f4f350)

- **Companions (#299).** Only `.xmp` and `.aae`: `MediaLibraryRules.companionExtensions` (`MediaDateResolver.swift:16`), `isCompanionFile(path:)` (`:40`). Discovery routes them through an optional `visitCompanionPath` in `walk` (`MediaDiscovery.swift:151–193`, branch `:182–184`) and `enumerateManifest` (`:374–433`, branch `:425–433`); every other file that is not media becomes an `unsupportedType` exclusion. `discoverMediaAndCompanions` (`:72`) is the only entry that passes a companion visitor, and only `DryRunPlanner.plan` (`:156`, discovery at `:176–190`) and `planAsync` (`:556`, `:576`) call it.
- **Companion planning.** `CompanionResolver.resolve(companionPaths:mediaPaths:)` (`CompanionResolver.swift`, `resolve`), `companionCandidatePaths` (`DryRunPlanner.swift:958`), `planCompanions` (`:989`), `CompanionResolver.plan` (owner's final destination plus the companion's extension; `nameForm` returns nil for any name it does not know, and the candidate is then **skipped silently**). Planner call sites: `plan` `:510–530`, `planAsync` `:910–930`. A companion is a normal `PlannedTransfer`, copy job and receipt entry; `companionOwners` maps companion source to owner source. `plan` and `planAsync` are two copies of the same logic; every planner change is made in both and covered by a parity test (`ChronoframeCoreDryRunPlannerParityTests`).
- **Date resolution.** `FileDateResolver.resolveResolvedDate` (`MediaDateResolver.swift:367`, core `:394`). Order: photo metadata, video metadata, filename (medium), filesystem creation then modification (low). The conflict review `addingDateReview` (`:475`) runs only after a *metadata* date; it flags `.conflictingDates` when the metadata date is the documented 2000-01-01 default, is more than a day in the future, or differs from the filename date by **more than one day** (`:501`), and it fills one `alternativeDate` slot (the filename date). A date that came from the filename or the filesystem is never reviewed today.
- **Review model.** `DateResolutionSource` (`PreviewReviewModels.swift:3`), `ResolvedMediaDate` (`:55`), `DateReviewAlternative {date, source}` (`:119`), `PreviewReviewIssueKind` (`:198`), `PreviewReviewItem.alternativeDate` (`:235`). `reviewIssues(for:status:)` (`DryRunPlanner.swift:1031`) gives `.unknownDate` when there is no date, `.lowConfidenceDate` for filesystem dates, plus the resolver's `dateReviewIssue`. `resolveSourceDate` (`:138`) returns the resolver's date, or the Photos hint when a Photos import supplies hints (Takeout never applies there).
- **Review UI.** `PreviewReviewPanel.swift:187–199` renders the alternative line only when `resolvedDate` is non-nil; `:313–328` renders the button `Use <source title> Date` for any `alternativeDate`; it calls `PreviewReviewStore.saveOverride` (`PreviewReviewStore.swift:151`), which stores an ordinary `ReviewOverride` with the chosen `captureDate`, clears `unknownDate`, `lowConfidenceDate` and `conflictingDates`, and registers undo. A chosen date buckets by its **UTC day** and is shown in UTC (`PreviewReviewDateText.swift:25–36`).
- **Find and account roles.** Four places label a file a companion by extension alone: `RunOutcomeRecord.swift:336` and `:382`, `MediaLookupIndex.swift:267`, `SwiftOrganizerEngine.swift:1501`. A copied `.json` would be labelled a photo there unless C-07 changes them.
- **Other surfaces that use `isCompanionFile`.** `MediaDiscovery` (above) and `ReorganizeExecutor.parseFileBucket` (`:588`). Dedupe knows only `.xmp` and `.aae` sidecars (INV-14). Owner decision D-TKO-05c: these are not changed.
- **Google's file names are not documented by Google.** The card says "the truncated-name variant Google documents"; no Google page describes it. What is known comes from community tools that read real exports (the Immich import discussion #21392, TakePair, GooglePhotosTakeoutHelper Neo, several gists), and they disagree on exact limits (about 46 characters for the shortened media name; the `.supplemental-metadata` suffix is itself cut short on long names). The matcher therefore hard-codes **no length limit**; it confirms a shortened name by the file name recorded inside the `.json` (C-01). The docs call the shortened forms "observed", never "documented". Owner row H-TKO-1 checks the forms against a real export.
- **Sidecar content.** A Takeout photo `.json` is a top-level object with a string `title` (the original file name) and an object `photoTakenTime` whose `timestamp` is a string of Unix seconds (UTC) beside a `formatted` text. Album folders hold a `metadata.json` that is not a photo sidecar. Only `photoTakenTime.timestamp` and `title` are read (card).
- **Test support that exists.** `Fixtures/IMG_20240101_010101.png`, `NASFixtureBuilder.swift`, `CompanionTransferTests` (real `TransferExecutor` and `RevertExecutor` in temp folders), `ChronoframeCoreMediaDateTests` (a metadata-reader double injected into `FileDateResolver(metadataReader:)`).

## C-01 Matching a sidecar to one photo — `ui/Sources/ChronoframeCore/TakeoutSidecarResolver.swift` (WP-01, new, Core, pure except through the injected reader)

All name comparison is case-insensitive over the NFC form (`precomposedStringWithCanonicalMapping`, then `lowercased()`), in the **same directory** only (D-TKO-08). Let `M` be a photo or video's full file name with extension and `B` a candidate's name with its trailing `.json` (case-insensitive) removed. Only files whose extension is `.json` are candidates.

```swift
public enum TakeoutSidecarForm: String, Codable, Sendable {
    case fullName            // B == M                                   name.ext.json
    case supplementalName    // B == M + ".supplemental-metadata"        name.ext.supplemental-metadata.json
    case shortenedName       // observed truncation, confirmed by title  (below)
}

public struct TakeoutSidecarMatch: Equatable, Sendable {
    public let jsonPath: String
    public let mediaPath: String
    public let form: TakeoutSidecarForm
    /// Text appended to the owner's destination file name (D-TKO-15):
    /// ".supplemental-metadata.json" for supplementalName, and for shortenedName
    /// when B is longer than M (the cut fell inside the suffix); ".json" for
    /// fullName, and for shortenedName when B is not longer than M (a cut name
    /// cannot be told from a legacy one, so it takes the plain form).
    public let destinationSuffix: String
    public let photoTaken: Date?            // nil when the date was rejected (C-02)
}

public struct TakeoutResolution: Equatable, Sendable {
    public var matches: [TakeoutSidecarMatch]             // sorted by jsonPath
    public var ambiguous: [UnresolvedCompanion]           // reason .multipleOwners, sorted
    public var unmatched: [String]                        // candidate .json paths with no photo, sorted
    public var datesByMedia: [String: Date]               // see "Dates" below
    public var disagreeingMedia: Set<String>
    public var rejectedDateCount: Int
}

public enum TakeoutSidecarResolver {
    public static func resolve(
        candidatePaths: [String],
        mediaPaths: [String],
        reader: any TakeoutSidecarReading,
        scanDate: Date,
        isCancelled: @Sendable () -> Bool
    ) throws -> TakeoutResolution
}
```

**Rules, in order, per candidate `.json`:**

1. **Index.** Per directory, a dictionary from normalized `M` to the photo paths with that name (more than one only on a case-sensitive volume). Built once; no pass over a folder per candidate.
2. **Full name.** If `B` equals a normalized `M` in the directory, form `fullName`. If `B` equals `M + ".supplemental-metadata"`, form `supplementalName`. Both look the photo up by name; no file is read to decide the pairing.
3. **Shortened name (observed, labelled).** Otherwise read the candidate (C-02). If it is Google-shaped and has a non-empty `title`, look the photo up by `title` in the same directory index. The candidate matches only if the title names **exactly one** photo `M` **and** `B` is a non-empty strict prefix of `M + ".supplemental-metadata"` (this covers a legacy name cut short and a supplemental suffix cut short, whatever the limit). Form `shortenedName`. A candidate whose title names no photo here, or whose `B` is not such a prefix, is unmatched. This is why `Photo.jpg(1).json` does not match (`B` is not a prefix) and why a `.json` cannot attach to `Photo-edited.jpg` (its title names `Photo.jpg`).
4. **Title check on exact forms.** For `fullName` and `supplementalName`, a present, non-empty `title` that differs from `M` (normalized) disqualifies the match (unmatched, fail closed); an absent `title` does not (D-TKO-07).
5. **Google-shaped.** A candidate must be a top-level object with a string `title` or an object `photoTakenTime` (C-02). A `.json` that is not Google-shaped is never matched, even by an exact name, and stays an `unsupportedType` exclusion.
6. **One photo per sidecar, any number of sidecars per photo.** A candidate that names two or more photos (a case-sensitive volume holding `A.jpg` and `a.jpg`) is **ambiguous**: it is returned in `ambiguous` and never copied. A photo may have several sidecars (`name.ext.json` plus `name.ext.supplemental-metadata.json`); all are matches.
7. **Everything else is `unmatched`.** No guessing, no nearest name, no prefix match without a title.

**Dates.** `datesByMedia[M]` is set only when **every** match for that photo has a non-nil `photoTaken` and all of them are equal to the second. A photo whose sidecars disagree goes in `disagreeingMedia` and gets no date; a rejected date increments `rejectedDateCount`. The sidecars are still matches and still copy (C-07).

**Cost.** Exact forms are dictionary lookups. Only candidates that are not exact matches are read for the shortened-name rule, and the reader caps size before reading (C-02). A test pairs 20,000 photos with 20,000 sidecars.

## C-02 Reading a sidecar — `ui/Sources/ChronoframeCore/TakeoutSidecarReader.swift` (WP-01, new, Core)

```swift
public enum TakeoutSidecarRejection: String, Sendable {
    case notRegularFile, tooLarge, unreadable, notJSON, notGoogleShaped
}
public struct TakeoutSidecarInfo: Equatable, Sendable {
    public let title: String?
    public let photoTaken: Date?         // nil when absent or rejected
    public let dateRejected: Bool        // a timestamp was present but unusable
}
public protocol TakeoutSidecarReading: Sendable {
    func read(path: String, scanDate: Date) -> Result<TakeoutSidecarInfo, TakeoutSidecarRejection>
}
public struct FileTakeoutSidecarReader: TakeoutSidecarReading { public init() }
```

- Opens with `open(path, O_RDONLY | O_NOFOLLOW | O_NONBLOCK | O_CLOEXEC)`; `fstat` on that descriptor must say a regular file (`S_ISREG`) else `notRegularFile`; size above **1,048,576 bytes** is `tooLarge` and nothing is read. Reads the descriptor, never the path again. Source stays read-only (INV-01); no write, no xattr, no touch of access time beyond the read.
- Parses with `JSONSerialization`; anything other than a top-level object is `notJSON`. Google-shaped: a string `title` or an object `photoTakenTime` (else `notGoogleShaped`).
- `photoTakenTime.timestamp`: a string matching `^-?[0-9]{1,12}$`, or an integral JSON number. Anything else is `dateRejected`. `0` is rejected (a placeholder, not 1970). The date is rejected when `DateClassification.isUnknown` (year before 1900) or later than `scanDate + 86,400 s`. No other field is read, including `creationTime`, `geoData`, people, albums or descriptions.
- Never throws, never returns an error string; a failure is a `TakeoutSidecarRejection` and the file is simply unmatched.
- `title` is returned as read; comparison happens in the resolver (C-01).

## C-03 Discovery hands the planner the candidates — `MediaDiscovery.swift`, `MediaDateResolver.swift` (WP-02a)

1. `MediaLibraryRules` gains `isTakeoutSidecarCandidate(path:)` (extension `.json`, any case) and `isCopiedCompanionFile(path:)` = `isCompanionFile(path:) || isTakeoutSidecarCandidate(path:)`. `companionExtensions`, `isCompanionFile` and `allExtensions` are **unchanged** (D-TKO-20): Reorganize, Dedupe, Guardian and Health keep seeing exactly `.xmp` and `.aae`.
2. New entry `MediaDiscovery.discoverMediaCompanionsAndTakeoutCandidates(at:isCancelled:onDirectoryIssue:onExcluded:) -> (media: [String], companions: [String], takeoutCandidates: [String])`. It is `discoverMediaAndCompanions` plus a third visitor that receives every non-hidden, non-skip-rule `.json` file that is not dataless and not a link or package, in both `walk` and `enumerateManifest`, **instead of** reporting it as `unsupportedType`. Hidden, skip-rule, dataless, symlink and package handling is the existing code path and is not duplicated. `discoverMediaAndCompanions`, `discoverMediaFiles` and `enumerateMediaFiles` keep their signatures and behavior byte for byte.
3. The planner reports each candidate that ends up unmatched or ambiguous as an `unsupportedType` exclusion (C-04), so the Copy Summary's "left out" list and counts (FAA C-02) are unchanged in kind. A source with no Takeout sidecars produces the same exclusions as before, the same set (order may differ).

## C-04 Planner integration — `DryRunPlanner.swift` (WP-02b; `plan` and `planAsync`, identical logic)

1. **When.** Only when `sourceDateHints` is empty (a Photos import never uses Takeout) the planner calls the new discovery entry; with hints it calls `discoverMediaAndCompanions` exactly as today.
2. **Resolve once, after discovery and before date resolution.** `TakeoutSidecarResolver.resolve(candidatePaths:mediaPaths:reader:scanDate:isCancelled:)` with `FileTakeoutSidecarReader()` and `scanDateProvider()`. The planner stores the `TakeoutResolution` for the run. It checks `isCancelled` between files.
3. **Exclusions.** Every path in `unmatched` and every `ambiguous` source path is recorded with `exclusionCollector.record(RunExcludedItem(path:, reason: .unsupportedType))` after resolution. No new `RunExclusionReason`.
4. **Dates.** `resolveSourceDate` gains a `takeoutDate: Date?` parameter, passed from `resolution.datesByMedia[path]`; after the existing resolution it returns `TakeoutDateReview.applying(takeoutDate:to:scanDate:)` (C-05). `reviewIssues(for:status:)` is unchanged.
5. **Companions.** Matched sidecars enter companion planning as C-07 says. Ambiguous sidecars are appended to `unresolvedCompanions` with reason `.multipleOwners`, so the existing "sidecar files not copied" line counts them.
6. **Summary for tests and the CLI.** `DryRunPlanningResult` gains `takeout: TakeoutPlanSummary` (in memory, not persisted, not shown in the UI): `matchedSidecars`, `datesOffered`, `rejectedDates`, `disagreeing`, `ambiguous`, `unmatched`. Default is all zeros so every existing initializer call compiles.
7. **Nothing else in planning changes.** No hashing change, no cache change, no change to buckets, sequence numbers, collision names or the free batch. `TransferExecutor`, `RevertExecutor`, `OrganizerDatabase`, `DestinationOperationLock` and `MutationRecoveryCoordinator` are not edited.

## C-05 When a Takeout date is offered — `ui/Sources/ChronoframeCore/TakeoutDateReview.swift` (WP-02b, new, Core) and `PreviewReviewModels.swift`

`DateResolutionSource` gains `case takeoutMetadata` (raw value `"takeoutMetadata"`), title `"Google Takeout"`. It is only ever the source of a `DateReviewAlternative`; the resolver never returns it as the chosen date. A review row persisted with it is read by this build; an older build cannot read such a row (downgrade is not supported).

```swift
public enum TakeoutDateReview {
    public static func applying(takeoutDate: Date?, to resolved: ResolvedMediaDate, scanDate: Date) -> ResolvedMediaDate
}
```

- `takeoutDate == nil`: returns `resolved` unchanged, bit for bit.
- `resolved.date == nil` (**no usable date**, owner-approved widening D-TKO-05b): returns `resolved` with `alternativeDate = DateReviewAlternative(date: takeoutDate, source: .takeoutMetadata)`. `dateReviewIssue` stays nil; the row keeps `.unknownDate`.
- `resolved.date != nil`: compare calendar days the way `addingDateReview` does (the resolved date shifted by its own `bucketTimeZoneOffsetSeconds`, the Takeout date as a UTC wall-clock, start of day, absolute difference in days). Difference **greater than 1**: set `dateReviewIssue = .conflictingDates` and `alternativeDate = Takeout`, replacing any filename alternative (D-TKO-12). Difference 0 or 1: return `resolved` unchanged, including any filename-conflict flag and alternative the existing code set.
- It never changes `date`, `source`, `confidence`, `bucketTimeZoneOffsetSeconds` or any destination input. **A destination path never depends on a Takeout date until the user chooses it** (INV-TKO-A).
- Choosing it is the existing "Use Google Takeout Date" button: an ordinary `ReviewOverride` through `PreviewReviewStore.saveOverride`, buckets by UTC day, undoable. No new override field and no new table (D-TKO-23).

## C-06 Not in this plan

Edited copies (`-edited`), numbered duplicates (`Photo(1).jpg` with `Photo.jpg(1).json`), album JSON, Live Photo video partners, a "use for all" action, time-zone choice, writing dates back to any file, Dedupe or Reorganize handling of copied `.json`, and any Google sign-in. They are proposals P-TKO-1 to P-TKO-6 in `DECISIONS.md`, and fixtures TF-06, TF-07 and TF-08 assert that none of them is attempted.

## C-07 Copying the matched sidecar — `CompanionResolver.swift`, `DryRunPlanner.swift`, four find-and-account sites (WP-03)

Design rule (B8): **a sidecar is an ordinary copy job** planned from its photo's final destination, so verification, receipt, free-space estimates, resume and hash-checked undo are the existing paths.

1. `CompanionResolver.Resolution` gains `takeoutSuffixByCompanion: [String: String]` (default empty; `Equatable`). A new `CompanionResolver.merging(_ resolution: Resolution, takeout: TakeoutResolution) -> Resolution` adds each match to `ownersByCompanion[json] = media`, records its `destinationSuffix`, and appends `takeout.ambiguous` to `unresolved`. `resolve(companionPaths:mediaPaths:)` is unchanged.
2. `CompanionResolver.plan` uses `takeoutSuffixByCompanion[companion]` when present: destination = the owner's final destination directory + the owner's **full** destination file name + `destinationSuffix` (for example `2019/06/2019-06-03_001.jpg.json`). It stays beside the owner and follows the owner's collision name, duplicate directory and edited-variant relink. No other form changes. The existing rules still apply: a destination that exists or equals another planned destination (case-insensitive) is not copied and is listed `nameTaken`; an unreadable file is listed `unreadable`; a sidecar whose owner is skipped, already present or outside a free batch goes with it.
3. `DryRunPlanner.plan` and `planAsync` call `CompanionResolver.merging(...)` between `CompanionResolver.resolve` (`:510`, `:910`) and `companionCandidatePaths`. The sidecar bytes are copied **unchanged**, hashed like any file, and never parsed again after planning.
4. `MediaLibraryRules.isCopiedCompanionFile(path:)` replaces `isCompanionFile(path:)` at exactly `RunOutcomeRecord.swift:336` and `:382`, `MediaLookupIndex.swift:267` and `SwiftOrganizerEngine.swift:1501`, so a copied sidecar is a `companion` in the Copy Summary, in Find a Photo and in the sidecar count. Those call sites are in Organize-receipt and Organize-job contexts, where a `.json` can only be a matched sidecar.
5. Counts: sidecars count as sidecar files in the preview headline and the Copy Summary ("N photos and videos, M sidecar files"); no new count line. Unmatched `.json` appear only in "left out".
6. Undo removes a sidecar only through its own receipt entry and only when its hash still matches (INV-08).
7. Dedupe, Reorganize, Guardian and Health are not changed (D-TKO-05c). Documented limit: if the photo is later trashed by Deduplicate or moved by Reorganize, its copied `.json` stays where it was.

## C-08 Preview screen — `PreviewReviewPanel.swift`, `PreviewReviewDateText.swift` (WP-04)

1. `PreviewReviewDateText` gains `alternativeSummary(for item: PreviewReviewItem, locale: Locale = .current) -> (text: String, accessibility: String)?` so the line is testable. With a chosen date: the current line, unchanged. With **no** chosen date (`resolvedDate == nil`) and an alternative: text `<source title>: <date>`; accessibility `No date found. Alternative date <source title>, <date>.`
2. `PreviewReviewPanel` renders the line from that function in place of the inline `if let alternative…, let selected…` block (`:187–199`), so the unknown-date case shows. The button block (`:313–328`) is unchanged; it already reads `Use <source title> Date` and ends up "Use Google Takeout Date".
3. The existing "Conflicting dates" and "Unknown date" filters and counts include these rows. No new filter, chip, banner or setting.
4. Takeout dates display in UTC with the same format as every other non-override date; the docs say the folder day is the UTC day (D-TKO-11).

## C-09 New invariant — text for the owner, number assigned at merge (D-TKO-04)

Written as `INV-TKO-A`. Tests carry `// AGENTS-INVARIANT: TKO-A` during the build; `script/check_agents_invariants_have_tests.sh` ignores a non-numeric tag, so it keeps passing. At merge the owner assigns `N`, replaces the tag in the tests (command in `EVIDENCE_LEDGER.md`) and appends this bullet after the last invariant in `AGENTS.md`:

```markdown
- **INV-TKO-A:** A date read from a Google Takeout sidecar is only ever an offered alternative in the preview review. It never selects a date folder, destination name or sort order, and never reaches a copy job, a receipt or any file's metadata unless the user chooses it on that item, which saves an ordinary review override. Planning a source with and without its Takeout sidecars produces identical destination paths for every item the user has not chosen. A Takeout sidecar is opened read-only without following links, only as a regular file of at most 1 MiB, and is attached to a photo only when exactly one photo in the same folder qualifies by name and, where the name is shortened, by the file name the sidecar records; anything ambiguous or unmatched is left out, never guessed. A matched sidecar is copied unchanged as an ordinary companion job, with the same lock, receipt, verification and hash-checked undo as its photo.
```

Tests that carry the tag (also tagged with the existing numbers they touch: 1, 4, 8, 15): `testPlanningWithAndWithoutSidecarsGivesIdenticalDestinations`, `testTakeoutDateIsOnlyAnAlternativeUntilChosen`, `testReaderRefusesSymlinkAndOversizedFile`, `testAmbiguousSidecarIsNeverGuessedOrCopied`, `testSidecarCopyIsByteIdenticalAndUndoRemovesOnlyWhenHashMatches`.

## C-10 Copy, wording and the banned-phrase test (WP-04, WP-05)

Exact strings (English; German in `strings/app.json`, "du" voice, wording from `docs/plan/german-localization/VERIFICATION.md`):

| Where | Text |
|---|---|
| Source title of the alternative | `Google Takeout` |
| Button (existing template `Use %@ Date`) | `Use Google Takeout Date` |
| Row line, date chosen | existing: `<chosen source>: <date> · Google Takeout: <date>` |
| Row line, no date | `Google Takeout: <date>` |

No other on-screen string is added. Docs (WP-05) put every new sentence between `<!-- takeout:begin -->` and `<!-- takeout:end -->` so the test can find them. They say, in plain words: what a Takeout `.json` is; that the date is a suggestion and nothing changes until the user chooses it; that the `.json` is copied beside its photo and undone with it; that every Takeout zip must be extracted into one folder so each photo and its `.json` sit together; that photos with numbered duplicate names and edited copies get no Takeout date in this version; that the folder day is the UTC day; and, once, in the FAQ: "Chronoframe only reads the folder you give it. It does not sign in to Google and does not compare the folder with what is in Google Photos."

`TakeoutWordingTests` (AppCore tests) scans the Takeout-marked doc regions, every `Localizable.xcstrings` key and value containing "Takeout" (English and German), and every string in `strings/app.json`, and fails on any of these case-insensitive patterns:

- `safe(ly)? to (delete|remove|erase|discard|cancel|close|stop)`
- `(delete|remove|erase|clear out|get rid of).{0,60}(google|takeout)` and `(google|takeout).{0,60}(delete|remove|erase|get rid of)`
- `free(s|d|ing)? up` , `back(ed)?[ -]?up` , `nothing (is )?(lost|missing)` , `everything (from|in) (your )?google` , `complete (copy|archive|export|library)`
- German: `sicher.{0,20}(löschen|entfernen|kündigen)` and `(google|takeout).{0,60}(löschen|entfernen)` and `(löschen|entfernen).{0,60}(google|takeout)`

## C-11 Fixtures — `ui/Tests/ChronoframeAppCoreTests/TakeoutFixtureBuilder.swift` (WP-01, test support)

A builder that writes each fixture under a fresh `FileManager.default.temporaryDirectory/TKO-<uuid>/Takeout/Google Photos/…` and removes only that folder in `tearDown`. Media files are small distinct byte strings with a media extension (discovery is by extension); dates come from a `MediaMetadataDateReading` double keyed by file name (`ChronoframeCoreMediaDateTests` pattern), not from EXIF, so results are deterministic; file-system dates are set explicitly with `FileManager.setAttributes` to an export-day date. A `sidecar(for:takenAt:title:)` helper writes a Google-shaped object with `title`, `photoTakenTime.timestamp` (string of Unix seconds) and a `formatted` text, plus `creationTime` and `geoData` so tests prove they are ignored. The builder constants `observedLegacyLimit = 46` and `observedSupplementalLimit = 51` exist **only** to generate shortened names for fixtures; the matcher never reads them. Folder names are `Photos from 2019`, `Photos from 2020` and an album folder `Trip to Lisbon`.

| ID | Tree (media; sidecars) | Expected |
|---|---|---|
| TF-01 plain | `IMG_20190603_153000.jpg`; `IMG_20190603_153000.jpg.json` (taken 2019-06-03 15:30 UTC), metadata date 2019-06-03 | `fullName` match; dates agree, no review; sidecar copied as `<dest>.json` |
| TF-02 supplemental | `DSC_0042.jpg`; `DSC_0042.jpg.supplemental-metadata.json` (2018-07-21), no metadata date, file-system date 2024-11-02 | `supplementalName`; Takeout differs by more than a day: `.conflictingDates`, alternative `takeoutMetadata`; destination suffix `.supplemental-metadata.json` |
| TF-03 legacy-shortened | media `20190712_091500_Holiday_in_the_mountains_with_family_and_friends.jpg`; sidecar named `String(name.prefix(46)) + ".json"` with `title` = full name | `shortenedName`, suffix `.json`, date offered |
| TF-04 supplemental-shortened | a 40-character media name (the builder pads the stem to length 40 including `.jpg`); sidecar `String((name + ".supplemental-metadata").prefix(51)) + ".json"`, so the cut falls inside the suffix; title = full name | `shortenedName`, B longer than M, suffix `.supplemental-metadata.json` |
| TF-04b supplemental-cut-short-name | the 68-character media name from TF-03; sidecar `String((name + ".supplemental-metadata").prefix(51)) + ".json"`, so the cut falls inside the name; title = full name | `shortenedName`, B shorter than M, suffix `.json` (indistinguishable from TF-03) |
| TF-05 shared-prefix | two long media sharing their first 46 characters (`…_part_one.jpg`, `…_part_two.jpg`); one shortened sidecar whose title names part one; a second shortened sidecar whose title names a file not in the folder; a third with no `title` | part one matched; part two unmatched; sidecar two and three unmatched, listed as left out; no photo gets a wrong date |
| TF-06 edited-copies | `IMG_1.jpg`, `IMG_1-edited.jpg`, `IMG_1.jpg.json`; and `IMG_3-edited.jpg` with `IMG_3.jpg.json` but **no** `IMG_3.jpg` | `IMG_1.jpg` matched; `IMG_1-edited.jpg` gets no sidecar and no Takeout date and still lands beside `IMG_1.jpg` (D-EPR-125); `IMG_3.jpg.json` unmatched; `IMG_3-edited.jpg` gets no date |
| TF-07 numbered-duplicates | `Photo.jpg`, `Photo(1).jpg`; `Photo.jpg.json`, `Photo.jpg(1).json` (title `Photo.jpg`) | `Photo.jpg` matched; `Photo(1).jpg` unmatched, no date; `Photo.jpg(1).json` unmatched and left out |
| TF-08 album-and-noise | album folder `metadata.json` (`title` = album name); Takeout-level `print-subscriptions.json`, `shared_album_comments.json`, `user-generated-memory-titles.json`; one ordinary pair | only the pair is matched; every other `.json` is left out; no per-file warning in the preview |
| TF-09 hostile-files | `IMG_5.jpg.json` a symlink to a file outside the source; `IMG_6.jpg.json` 2 MiB; `IMG_7.jpg.json` cut off mid-JSON; `IMG_8.jpg.json` timestamp `"0"`; `IMG_10.jpg.json` timestamp in the year after the scan date; `IMG_11.jpg.json` with `title` but no `photoTakenTime`; `IMG_14.jpg.json` containing a JSON array | symlink never read (also skipped by traversal); too large, invalid, not Google-shaped and array: unmatched; zero, future: **matched and copied, no date offered**, counted in `rejectedDateCount`; `IMG_11`: matched (Google-shaped by `title`), no date |
| TF-10 both-forms | `IMG_12.jpg` with `IMG_12.jpg.json` and `IMG_12.jpg.supplemental-metadata.json` agreeing; `IMG_13.jpg` with the same pair disagreeing by a day or more | `IMG_12`: both copied, one date; `IMG_13`: both copied, `disagreeingMedia`, no date offered |
| TF-11 case-and-unicode | `IMG_15.JPG` with `img_15.jpg.JSON`; NFD `Café.jpg` with NFC `Café.jpg.json` | both matched |
| TF-12 split-folders | photo in `Photos from 2019`, its `.json` in `Photos from 2020` | unmatched (same-folder rule) |
| TF-13 video | `MVI_1.mp4` with `MVI_1.mp4.json` | matched; date offered through the same path |
| TF-14 existing-conflict | metadata date `2000-01-01 00:00:00`, filename `IMG_20190603_…jpg`, sidecar 2019-06-03 | `.conflictingDates`; the alternative is `takeoutMetadata` (replaces the filename candidate) |
| TF-15 no-date | no metadata date, no parsable file name, file-system dates unreadable (double returns nil), sidecar present | `.unknownDate` only; alternative `takeoutMetadata`; nothing else changes |
| TF-16 day-boundary | metadata 2019-06-03 23:30 UTC, sidecar 2019-06-04 00:10 UTC; and a second photo at a two-day gap | first: no review (difference is 1 day); second: `.conflictingDates` |
| TF-17 collision | two photos in different folders that Organize names identically, each with a sidecar | each sidecar follows its own photo's collision name; none overwrites |
| TF-18 existing-destination | destination already holds `2019-06-03_001.jpg.json` | the new sidecar is not copied, listed `nameTaken`; the photo copies |
| TF-19 scale | 20,000 photos with 20,000 `fullName` sidecars across 40 folders | resolver finishes; generous 10 s cap in the test, no per-pair rescan |
| TF-20 no-sidecars | TF-01 and TF-02 trees without any `.json` | identical destination paths to the same trees with sidecars (INV-TKO-A) |
| TF-21 photos-hints | a Photos-import snapshot with hints and `.json` beside the staged files | no Takeout step runs; discovery exactly as before |

## C-12 Documentation and strings (WP-05)

`docs/FAQ.md`, `docs/TROUBLESHOOTING.md`, `docs/SAFETY_AND_RECOVERY.md`, `docs/TECHNICAL.md` (matching rules with the "observed, not documented by Google" label, the 1 MiB cap, the UTC day, the limits in C-07.7) and `README.md` "What You Can Do" (one row: "Use the capture dates in a Google Takeout"). Every new sentence sits inside the `takeout:begin`/`takeout:end` markers (C-10). Strings: `docs/plan/takeout-dates/strings/app.json` (new), an array of `{"key","de"}` read by `docs/plan/first-run-experience/bin/add_translated_keys.py`; expected content is one key, `Google Takeout`, plus any literal WP-04 adds. No new Core string. No human German reviewer exists (project memory 2026-11-22); the existing model-review and `check_german_localization.py` gates apply.
