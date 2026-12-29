#!/usr/bin/env bash
# Local SwiftPM / Xcode wrapper with the isolated HOME and module cache that CI
# and the agent instructions use. Agents call this instead of `/bin/zsh -lc "..."`
# so permission rules can allow one fixed script rather than any shell string.
set -euo pipefail
ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
export HOME="$ROOT/.tmp/home"
export XDG_CACHE_HOME="$ROOT/.tmp/home/Library/Caches"
export CLANG_MODULE_CACHE_PATH="$ROOT/.tmp/modulecache"
export SWIFTPM_MODULECACHE_OVERRIDE="$ROOT/.tmp/modulecache"
mkdir -p "$XDG_CACHE_HOME" "$CLANG_MODULE_CACHE_PATH"
cd "$ROOT"

usage="usage: swift_local.sh build | test [FILTER] | suite | release-tests | coverage | guards [BASE_REF] | xcode | cli ARGS..."

case "${1:-}" in
  build)    swift build --package-path ui --build-tests --disable-sandbox ;;
  test)
    # Foundation ignores HOME for its folder URLs (Application Support, Caches) and honors
    # CFFIXED_USER_HOME. Set for test runs only: `cli` and `xcode` keep the real home.
    export CFFIXED_USER_HOME="$HOME"
    mkdir -p "$HOME/Library/Application Support"
    if [[ -n "${2:-}" ]]; then
      swift test --package-path ui --disable-sandbox --filter "$2"
    else
      swift test --package-path ui --disable-sandbox
    fi ;;
  suite)    script/run_swift_test_suites.sh ;;
  release-tests) script/run_swift_test_suites.sh --release-app ;;
  coverage) script/swift_meaningful_coverage.sh ;;
  guards)
    status=0
    for g in check_agents_invariants_have_tests check_app_intents_never_purchase \
             check_authorizer_has_no_default check_detail_views_set_navigation_title \
             check_guardian_restore_verified check_mas_build_lane_exists \
             check_no_await_in_xctassert check_no_raw_animations check_photos_import_readonly \
             check_recovery_goes_through_helper check_release_has_no_ui_fixtures \
             check_storekit_config_matches_policy \
             check_test_dirs_are_targets check_uitest_membership \
             check_verify_never_reaches_mirror_or_restore; do
      if "script/$g.sh"; then echo "GUARD $g: 0"; else echo "GUARD $g: $?"; status=1; fi
    done
    # The app-layer guard takes a base ref; default main.
    if script/check_app_layer_changes_have_tests.sh "${2:-main}"; then
      echo "GUARD check_app_layer_changes_have_tests: 0"
    else
      echo "GUARD check_app_layer_changes_have_tests: $?"; status=1
    fi
    exit $status ;;
  xcode)
    xcodebuild -project ui/Chronoframe.xcodeproj -scheme Chronoframe -configuration Debug \
      -derivedDataPath .tmp/ChronoframeDerivedData -destination "generic/platform=macOS" \
      CODE_SIGNING_ALLOWED=NO build ;;
  cli)
    shift
    swift run --package-path ui --disable-sandbox ChronoframeCLI "$@" ;;
  *) echo "$usage" >&2; exit 2 ;;
esac
