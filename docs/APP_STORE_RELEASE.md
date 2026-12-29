# Mac App Store Release Checklist

This checklist is the release source of truth for the next Chronoframe Mac App Store candidate.

**Status (2026-11-21).** Used for V2, which shipped (2.0 (511), public 2026-10-22; US listing Free). The gate list, metadata summary and TestFlight matrix below remain the reusable checklist for future submissions; V2's own results are in [V2_LAUNCH_CHECKLIST.md](V2_LAUNCH_CHECKLIST.md) and the per-build ledgers.

## Release Gate

Chronoframe is ready to submit only when all items below are complete:

- The version 2.0 gates in the [June 2026 remaining work plan](https://github.com/Nishith/Chronoframe/blob/76c93ed7/docs/remaining-work-plan.md#version-20-release-scope-revised-2026-09-28) ("Version 2.0 Release Scope", since retired) are met, and the certification report's "Status for 2.0" table is honoured: Developer ID distribution is out of scope, the signed-sandbox matrix is replaced by the focused manual session, the 100,000-file / 1-TB run is deferred, and the owner has recorded the Go decision for the final candidate commit, build number and archive identity. Rows the report marks BLOCKED or PENDING for those out-of-scope gates are not relabelled PASS.
- `script/run_swift_test_suites.sh` passes with the local cache/home environment from `AGENTS.md`.
- `script/check_agents_invariants_have_tests.sh` and `script/swift_meaningful_coverage.sh` pass.
- `xcodebuild -project ui/Chronoframe.xcodeproj -scheme Chronoframe -configuration Debug -derivedDataPath .tmp/ChronoframeDerivedData -destination "generic/platform=macOS" CODE_SIGNING_ALLOWED=NO build` passes.
- The macOS UI/accessibility suite passes without regressing the stored baseline.
- `./ui/archive-mas.sh --local` passes bundle structure validation.
- A signed non-local `./ui/archive-mas.sh` archive exports successfully with Apple Distribution or 3rd Party Mac Developer Application signing.
- The exported build uploads to App Store Connect and processes successfully.
- Internal TestFlight passes the manual matrix below, including the free trial and unlock rows, and the focused manual session in the [retired work plan](https://github.com/Nishith/Chronoframe/blob/76c93ed7/docs/remaining-work-plan.md#focused-manual-session-signed-testflight-build).
- App Store metadata, screenshots, privacy policy URL, support URL, and pricing are complete in App Store Connect.
- The in-app purchase exists in App Store Connect with Family Sharing ON, and is attached to this version for submission.
- `ChronoframeUnlock.defaultPolicy()` disables both live and cached legacy unlocks. A new customer receives the allowance regardless of acquisition date; the verified non-consumable unlock removes limits. `MARKETING_VERSION` is `2.1`.

## App Store Connect Metadata

Recommended initial listing:

- Name: Chronoframe
- Subtitle: Safe photo organizer
- Category: Photo & Video
- App download price: **Free**. Lifetime unlock: **USD 14.99**. Coordinate the app price with V2 availability; manual version release does not itself hold a price change.
- In-app purchase: `com.nishith.chronoframe.unlock`, non-consumable, USD 14.99, **Family Sharing ON (irreversible)**. Submitted with version 2.0.
- Copyright: 2026 Nishith Nand
- Privacy policy URL: https://chronoframe.app/privacy.html (live, verified 2026-05-23).
- Support URL: https://chronoframe.app/support.html (live, verified 2026-05-23).
- Marketing URL: https://chronoframe.app/ (live, verified 2026-05-23).

Short description:

> Organize messy photo and video folders without changing the originals, then review and remove duplicates safely through Trash.

Keywords:

> photo organizer, duplicate photos, dedupe, media organizer, EXIF, photo cleanup, Mac photos, folder organizer, backup cleanup

Review notes — the full text lives in `docs/APP_STORE_METADATA.md` and is the version to paste; this is the summary:

> Chronoframe is a sandboxed macOS photo/video organizer. It only accesses folders selected by the reviewer through the standard macOS folder picker. Organize copies files into a chosen destination and does not modify originals. Deduplicate moves reviewer-approved files to the macOS Trash only; it does not hard delete. Approved mutation units may be temporarily renamed inside the selected folder for content verification and interruption recovery. The app runs on-device, does not upload photos, and does not include analytics, telemetry, advertising, or crash reporting services. Local cache, lock, journal, log, and receipt files are created in the selected destination to support preview, recovery, history, and undo.

**The notes must state the allowance in numbers.** Version 2.0 is the first submission with an in-app purchase, and "limited free tier" is the kind of vagueness that gets a build rejected for undisclosed limits. Say 500 files organized and 100 duplicates trashed, say they are cumulative and permanent, say they are scoped per Apple Account per Mac, and say which surfaces stay free and unlimited so a reviewer knows they can exercise the whole app without buying. The account scope matters to a reviewer specifically: the matrix has them switch Apple Accounts and see a fresh allowance, which contradicts the notes unless the notes said so.

## Screenshot Set

Create 6-8 Mac App Store screenshots from a clean, realistic sample library:

- Organize setup with source, destination, and layout selected.
- Organize preview showing files that will copy and any review-needed items.
- Transfer complete with receipt/history visibility.
- Deduplicate scan summary.
- Duplicate cluster review with keep/delete choices.
- Commit footer showing Trash-only behavior.
- Run History showing which runs can be undone.
- Privacy/help screen showing on-device processing.

Avoid screenshots with personal photos, real names, real file paths, pricing claims, or unsupported promises.

## Local StoreKit Testing

`ui/Chronoframe.storekit` models the one non-consumable unlock, and the shared
Chronoframe scheme references it, so a debug run from Xcode has a working store
without an App Store Connect round-trip. **Before trusting any local purchase result, verify the configuration is
actually loaded:** Product → Scheme → Edit Scheme → Run → Options →
StoreKit Configuration should name `Chronoframe.storekit`. If it is empty,
purchases fail as unavailable and every local result below is meaningless.
This check belongs here and nowhere else — a signed TestFlight or App Store
build takes its products from App Store Connect and ignores this file
completely.
`script/check_storekit_config_matches_policy.sh` keeps the file and that
reference honest in CI, but only Xcode can confirm it is actually loaded.

The file is a member of `Chronoframe.xcodeproj` with **no target membership** —
it is data, not a compiled source. Membership is not optional bookkeeping: the
StoreKit Configuration picker lists project members, so a `.storekit` that is
only named in the scheme cannot be selected there at all. If you ever re-add it,
use **File → Add Files to "Chronoframe"** and leave every target unchecked.

**Three environments, three different truths. Do not merge their results.**

| Environment | What it is good for | What it lies about |
|---|---|---|
| Xcode StoreKit configuration | Purchase, restore, refund, revocation, Ask to Buy — all on demand | App transactions are synthesized; the shipping policy never unlocks by acquisition date |
| Sandbox (App Store Connect tester) | Real Apple accounts, real receipt signing | **`originalAppVersion` is always `1.0`** |
| TestFlight | Closest to production | Slow to iterate; refunds and revocations are not on demand |

### Direct-free entitlement testing

App acquisition dates and original version numbers never grant access under the shipping policy. Test the free allowance with no owned unlock, and purchase/restore using the sandbox product. Verify that an old cached legacy grant from an earlier test build cannot unlock the app offline. Use isolated test defaults and ledgers; do not reset personal settings or usage data.

## TestFlight Matrix

Run these against the signed App Store build:

- Fresh install on a clean macOS account.
- Existing install upgrade from the latest GitHub release build, if applicable.
- Organize from an internal folder to an internal destination.
- Organize from an external drive to an internal destination.
- Organize from iCloud Drive with originals downloaded locally.
- Deny folder access, then retry with valid access.
- Quit during preview and transfer; relaunch and verify user-facing recovery.
- Force termination after each organize, deduplicate, and reorganize journal boundary; relaunch and verify idempotent recovery.
- Start competing app, CLI, and App Intent mutations against one destination; verify exactly one lease succeeds and every loser fails before touching media.
- Deduplicate exact duplicates, similar photos, RAW+JPEG pairs, and Live Photo pairs.
- Change a planned dedupe target, pair partner, and sidecar after scan; verify every stale unit is preserved.
- Confirm dedupe moves to Trash and Run History can restore supported receipts.
- Unplug or unmount a selected drive during pending recovery; verify **Needs Drive**, reconnect, and verify recovery remains idempotent.
- Scan a large library of at least 25,000 files.
- Verify no network connections are required for organize, dedupe, history, help, or settings.

### Free trial and unlock

Each line names the behaviour being checked, because several of these look like
bugs when they are working correctly. Run them against a **Mac App Store**
build: the Developer ID build is unrestricted by settled policy and meters
nothing, so it can only ever pass these vacuously.

- **The unlock is purchasable at all.** Before anything else, open the unlock
  sheet and confirm the product appears with a price from App Store Connect. A
  signed build ignores the local StoreKit configuration entirely, so a missing
  product here means an App Store Connect problem — not a scheme problem.
- **Fresh customer.** With no owned unlock, show 500 organized files and 100 duplicates available. Relaunch preserves consumption; undoing a run refunds the corresponding allowance.
- **Old test-build cache.** A cached legacy grant cannot unlock the shipping app, online or offline. An unavailable StoreKit check must be described as unconfirmed rather than a spent allowance.
- **Owned unlock offline.** A verified owned non-consumable still wins when app-transaction lookup is unavailable. Check the signed purchase/restore path separately from deterministic tests.
- **Product-load failure.** Refuse a run with the store unreachable. The sheet
  offers Try Again and Restore, shows **no price at all** rather than a guess,
  and the free test batch stays *pressable* — it needs no price, so a stalled
  lookup must not disable it.
- **Pending purchase (Ask to Buy).** Buy on a managed account and leave the
  request pending. Nothing unlocks, and nothing claims the purchase failed.
  Approve from the organizer's device: the app unlocks without a relaunch.
- **User cancellation.** Cancel the payment sheet. No charge, and no copy
  saying a charge was taken. The refused run is still un-run — it does not
  start on the way back.
- **Unverified transaction.** A transaction that fails signature verification
  leaves the customer locked, but the sheet leads with **Restore, never Buy**,
  and nothing anywhere calls it a spent trial. They may already own it.
- **Refund.** Have a purchase refunded through App Store Connect. The
  entitlement reverts, the allowance indicators reappear in the Run and
  Deduplicate workspaces, and Settings → License updates **without a
  relaunch** — the transaction observer drives it.
- **Family Sharing revocation.** The organizer removes sharing. Same
  expectation as a refund, arriving by a different route.
- **Apple Account change.** Sign out, sign in as a different account, and check
  the remaining allowance. Quota is per Apple Account per Mac, so the new
  account starts fresh and cannot inherit the previous one's spend.
- **Restore authentication failure.** Start Restore Purchases and cancel the
  authentication prompt. It reports plainly that the restore did not complete —
  it must **not** conclude the purchase does not exist.
- **Allowance survives reinstall.** Spend part of the allowance, delete the
  app, reinstall, and check the remaining count. The ledger lives at
  `~/Library/Application Support/Chronoframe/trial/ledger.db`, outside the app
  bundle, so deleting the app must not reset the meter.
- **A refused run leaves originals untouched.** Exceed the remaining allowance
  on a real card. Nothing is copied, no receipt is written, Run History gains
  no entry, and every source file is byte-identical afterwards. Confirm the
  message says the originals were untouched, and that it is true.
- **The free test batch copies exactly what it showed.** Refuse a large run,
  open the batch offer, note the file list, and run it. Only those files land.
  Then repeat, moving or editing one of the listed files between confirming and
  running: it is skipped, and the run says how many it could not copy rather
  than quietly copying fewer.

## Direct Free Launch

Owner decision, October 16, 2026: there are no existing users to migrate. V2 launches free with a $14.99 US non-consumable lifetime unlock and Family Sharing. No paid rollout, seven-day wait, acquisition cutoff or customer settings migration applies.

1. Build from the final tested source with date-based legacy unlocks disabled.
2. Complete signed TestFlight checks and record Go for the exact candidate.
3. Configure free app pricing and submit with the first IAP, retaining manual release. If a previous paid version is listed, set the free price explicitly: manual version release does not hold or change pricing, and for V2 the $14.99 download price was missed and corrected on 2026-10-22.
4. After approval, release and verify the public free listing, new-customer allowance, purchase and restore.
5. Publish the website and marketing only when the advertised offer is actually available. Any `site/**` push to `main` deploys immediately.

V2 status: steps 1 to 3 done (Go 2026-10-21, submitted 2026-10-21, free price set 2026-10-22); step 4 partly done (US listing verified Free 2026-11-21, public-store install and purchase/restore verification open); step 5 is tracked in [V2_LAUNCH_CHECKLIST.md](V2_LAUNCH_CHECKLIST.md).

## Launch Tasks

- Publish privacy policy, support, FAQ, and troubleshooting pages. (Done: privacy and support pages live at https://chronoframe.app/privacy.html and https://chronoframe.app/support.html, verified 2026-05-23.)
- Build a landing page around the safety promise: originals untouched, preview before changes, Trash-only dedupe, on-device processing. (Done: https://chronoframe.app/ live, verified 2026-05-23.)
- Record a 60-second demo video. (Done: `marketing/social-video/exports/`; upload still open, see the launch checklist.)
- Recruit 20-50 TestFlight users with messy real-world libraries before public launch.
- Prepare launch posts for Mac utility communities, photography groups, and personal archive workflows. (Drafted: `marketing/release-2.0/LAUNCH_COPY.md`, `marketing/macapps-launch-post-2026-11.md`; not posted.)
- Monitor App Store reviews and support email daily during launch week.
