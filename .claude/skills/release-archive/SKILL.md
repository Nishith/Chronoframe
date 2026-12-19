---
name: release-archive
description: Prepare a Chronoframe Mac App Store release candidate (run the release gates, set the version, build the signed archive and package, and stage the upload for the owner). Use when asked to cut, archive, package, or prepare a release or TestFlight build.
---

# Prepare a Mac App Store release candidate

You prepare; the owner uploads. Uploading to App Store Connect or TestFlight, submitting for review, and changing the listing, price or in-app purchase all need the owner's explicit OK, each time.

The full checklist is `docs/APP_STORE_RELEASE.md`; this skill is the order of work. Release history and packaging notes are in `docs/agents/release-packaging.md`. Current release status is in the tracker milestone, not in the repository.

1. **Confirm scope.** Read the release milestone in `Nishith/chronoframe-planning` (`script/backlog_snapshot.sh`). Everything in the build must be merged to `main`; build from a clean checkout of the agreed commit.
2. **Version.** Set only `MARKETING_VERSION`. The build number is stamped from the Git commit count by `ui/Packaging/stamp_version.sh`; set `CHRONOFRAME_BUILD_NUMBER` only when the owner assigns a number.
3. **Gates** (all must pass; record command and exit code):
   ```bash
   script/swift_local.sh suite
   script/swift_local.sh coverage
   script/swift_local.sh guards origin/main
   script/swift_local.sh xcode
   ./ui/archive-mas.sh --local
   ```
   Plus the localization check (skill `localization-check`) and the Xcode UI and accessibility tests from `AGENTS.md`.
4. **Signed archive.** `./ui/archive-mas.sh` (needs the owner's signing identity in the keychain). It exports the `.pkg`, unpacks it, validates the app inside with `ChronoframePackagingTool --app-store`, and prints that app's version, the `.pkg` path and the `altool` upload command. It fails if it finds no app to validate; a pass shows `Bundle validation: PASS`.
5. **Check what you built.** Compare the version and build number the script printed (read from the `Info.plist` of the app inside the `.pkg`) with the agreed ones; Xcode settings alone do not prove them.
6. **Hand off.** Give the owner the `.pkg` path, version and build number, the gate results, and the upload command. Do not run the upload. Xcode Organizer will not list this archive because of the custom archive path; use `altool` or Transporter.
7. After upload, the TestFlight matrix and purchase rows in `docs/APP_STORE_RELEASE.md` are `owner-check`: prepare them, never tick them.
