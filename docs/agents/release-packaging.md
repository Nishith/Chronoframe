# Release And Packaging

Feature notes for coding agents, moved out of `AGENTS.md` so they load only when needed. The safety invariants in `AGENTS.md` still govern; where this note and an invariant disagree, the invariant wins.

## Release history

2.0 (511) and Chronoframe Unlock were approved and released on 2026-10-22 through the Mac App Store only (owner decision 2026-09-28); the US listing shows **Free** with the **$14.99 US** unlock (Family Sharing on). App Review rejected 2.0 (507) on 2026-10-19 under 2.1(b) because Chronoframe Unlock could not be found; the fix, Settings → License → Unlock Chronoframe… (PR #251), shipped through 510 and 511. The evidence is in `docs/app-review-*.md` and `docs/release-2.0-*-manual-session.md`; treat those as records, not instructions. Current release status and open release work live in the tracker milestones, not here.

Because 2.0 was Mac App Store only, the Developer ID, notarization and 1-TB benchmark gates in the June certification were out of scope for it (`docs/production-readiness-certification.md`).

## Packaging

- Mac App Store builds come from `ui/archive-mas.sh`, which produces a signed `.pkg`; upload it with `altool` or Transporter (Xcode Organizer does not list it, because of the custom archive path). `./ui/archive-mas.sh --local` only checks bundle structure. The release steps are in `docs/APP_STORE_RELEASE.md`.
- The build number is stamped from the Git commit count by `ui/Packaging/stamp_version.sh`; hand-edit only `MARKETING_VERSION`. For a manually assigned build number, set `CHRONOFRAME_BUILD_NUMBER` in the build environment. Check the actual archived and exported `Info.plist` before upload; Xcode command-line settings alone do not prove the final build number.
- `ui/archive.sh` is the Developer ID lane. It defaults to release mode and must fail without Developer ID identity, team ID, notarization credentials, and successful stapling. Use `--local` only for non-release ad hoc archives, never as releasable assets.
- `ChronoframePackagingTool` validates packaged app bundles: `swift run --package-path ui ChronoframePackagingTool ui/build/Chronoframe.app`.
- `ui/Tests/ChronoframePackagingTests/` uses injectable command runners so signing and Gatekeeper tests stay deterministic.
- Before a release, run `script/prerelease_disk_image_checks.sh` on a Mac: it organizes with the command-line tool onto throwaway `hdiutil` images (a nearly full APFS volume and a case-sensitive one) and needs no sudo. It is not in CI, where attaching and detaching images is racy.
- Codex's configured Run action calls `./script/build_and_run.sh`.
