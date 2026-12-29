#!/usr/bin/env bash
set -euo pipefail

ROOT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
COVERAGE_FLAG=""
# Extra flags every swift build and swift test invocation must share, or SwiftPM rebuilds.
BUILD_FLAGS=()
SUITE_PATTERN='^[[:alnum:]_]+\.[[:alnum:]_]+/'

if [[ "${1:-}" == "--coverage" ]]; then
    COVERAGE_FLAG="--enable-code-coverage"
elif [[ "${1:-}" == "--release-app" ]]; then
    # The App tests against optimized code, as the app ships. Release does not define
    # the fixtures condition (ui/Package.swift), so this passes it by hand.
    BUILD_FLAGS=(-c release -Xswiftc -enable-testing -Xswiftc -DCHRONOFRAME_UI_FIXTURES)
    export CHRONOFRAME_APP_TESTS_ONLY=1
    SUITE_PATTERN='^ChronoframeAppTests\.[[:alnum:]_]+/'
elif [[ $# -gt 0 ]]; then
    echo "Usage: $(basename "$0") [--coverage | --release-app]" >&2
    exit 2
fi

export HOME="$ROOT_DIR/.tmp/home"
# Foundation ignores HOME for its folder URLs and honors this, so tests stay out of the real home.
export CFFIXED_USER_HOME="$HOME"
export XDG_CACHE_HOME="$ROOT_DIR/.tmp/home/Library/Caches"
export CLANG_MODULE_CACHE_PATH="$ROOT_DIR/.tmp/modulecache"
export SWIFTPM_MODULECACHE_OVERRIDE="$ROOT_DIR/.tmp/modulecache"

cd "$ROOT_DIR"
mkdir -p "$XDG_CACHE_HOME" "$CLANG_MODULE_CACHE_PATH" .tmp "$HOME/Library/Application Support"

# Build once, up front, with the flags the suites run with. `swift test list` accepts
# `--enable-code-coverage` but builds without instrumentation, so letting it do the build
# made every coverage run compile the whole package a second time for the first shard.
swift build --build-tests ${COVERAGE_FLAG:+$COVERAGE_FLAG} ${BUILD_FLAGS[@]+"${BUILD_FLAGS[@]}"} --package-path ui --disable-sandbox

test_list=".tmp/swift-test-suites.txt"
swift test list --skip-build ${BUILD_FLAGS[@]+"${BUILD_FLAGS[@]}"} --package-path ui --disable-sandbox \
    | grep -E "$SUITE_PATTERN" \
    | cut -d/ -f1 \
    | sort -u > "$test_list"

if [[ ! -s "$test_list" ]]; then
    echo "SwiftPM did not discover any XCTest suites." >&2
    exit 1
fi

# The build above produced the bundles the suites load.
script/compile_test_string_catalogs.sh "$(swift build ${BUILD_FLAGS[@]+"${BUILD_FLAGS[@]}"} --package-path ui --disable-sandbox --show-bin-path)"

if [[ -n "$COVERAGE_FLAG" ]]; then
    coverage_profile_store=".tmp/swift-suite-profraw"
    rm -rf "$coverage_profile_store"
    mkdir -p "$coverage_profile_store"
    find ui/.build -type f -ipath '*/debug/codecov/*.profraw' -delete 2>/dev/null || true
fi

# Swift 6.0.3, which GitHub's macos-14-arm64 image selected, has an XCTest
# process that can stop advancing after several seconds in Chronoframe's full
# suite even though every test reached so far has passed. Small five-suite
# processes avoid that runtime bug without paying one SwiftPM startup per
# XCTestCase; discovery, execution, and (when requested) aggregate profraw
# coverage remain complete.
SHARD_INDEX=0
MAX_SUITES_PER_SHARD=5

run_shard() {
    shard_filter="$1"
    shard_suite_count="$2"
    SHARD_INDEX=$((SHARD_INDEX + 1))

    if [[ -n "$COVERAGE_FLAG" ]]; then
        find ui/.build -type f -ipath '*/debug/codecov/*.profraw' -delete 2>/dev/null || true
    fi

    echo "Running Swift test shard $SHARD_INDEX ($shard_suite_count suites)"
    swift test ${COVERAGE_FLAG:+$COVERAGE_FLAG} ${BUILD_FLAGS[@]+"${BUILD_FLAGS[@]}"} --package-path ui --disable-sandbox \
        --skip-build --filter "^(${shard_filter})/"

    if [[ -n "$COVERAGE_FLAG" ]]; then
        profile_count=0
        while IFS= read -r profile; do
            cp "$profile" "$coverage_profile_store/shard-${SHARD_INDEX}-$(basename "$profile")"
            profile_count=$((profile_count + 1))
        done < <(find ui/.build -type f -ipath '*/debug/codecov/*.profraw' -print)

        if (( profile_count == 0 )); then
            echo "No coverage profile was produced for shard $SHARD_INDEX." >&2
            exit 1
        fi
    fi
}

current_filter=""
current_suite_count=0
while IFS= read -r suite; do
    escaped_suite="${suite//./\\.}"
    if [[ -z "$current_filter" ]]; then
        current_filter="$escaped_suite"
    else
        current_filter="$current_filter|$escaped_suite"
    fi
    current_suite_count=$((current_suite_count + 1))

    if (( current_suite_count >= MAX_SUITES_PER_SHARD )); then
        run_shard "$current_filter" "$current_suite_count"
        current_filter=""
        current_suite_count=0
    fi
done < "$test_list"

if (( current_suite_count > 0 )); then
    run_shard "$current_filter" "$current_suite_count"
fi

if [[ -n "$COVERAGE_FLAG" ]]; then
    # Newest wins: a toolchain upgrade can leave a stale layout's tree behind.
    codecov_dir="$(
        find ui/.build -type d -ipath '*/debug/codecov' -exec stat -f '%m %N' {} + 2>/dev/null \
            | sort -rn | head -n 1 | cut -d' ' -f2-
    )"
    if [[ -z "$codecov_dir" ]]; then
        echo "SwiftPM coverage directory was not created." >&2
        exit 1
    fi
    find "$codecov_dir" -type f -name '*.profraw' -delete
    cp "$coverage_profile_store"/*.profraw "$codecov_dir/"
    find "$codecov_dir" -type f \( -name '*.profdata' -o -name '*.json' \) -delete
fi
