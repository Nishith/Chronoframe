#!/usr/bin/env bash
set -euo pipefail

# Usage: swift_meaningful_coverage.sh [THRESHOLD]
#        swift_meaningful_coverage.sh --export-only FILE   run the suites, write coverage, no gate
#        swift_meaningful_coverage.sh --gate-only FILE     gate a file written by --export-only
#
# CI splits the two halves so one test run feeds both the "SwiftPM tests" and the
# "Meaningful Swift coverage" checks. The gate half needs no Swift toolchain.
ROOT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
MODE="all"
COVERAGE_FILE=""
case "${1:-}" in
    --export-only|--gate-only)
        MODE="${1#--}"
        COVERAGE_FILE="${2:?$1 needs a file}"
        shift 2 ;;
esac
THRESHOLD="${1:-95}"

export HOME="$ROOT_DIR/.tmp/home"
# Foundation ignores HOME for its folder URLs and honors this, so tests stay out of the real home.
export CFFIXED_USER_HOME="$HOME"
export XDG_CACHE_HOME="$ROOT_DIR/.tmp/home/Library/Caches"
export CLANG_MODULE_CACHE_PATH="$ROOT_DIR/.tmp/modulecache"
export SWIFTPM_MODULECACHE_OVERRIDE="$ROOT_DIR/.tmp/modulecache"

cd "$ROOT_DIR"
mkdir -p "$XDG_CACHE_HOME" "$CLANG_MODULE_CACHE_PATH"

if [[ "$MODE" != "gate-only" ]]; then
script/run_swift_test_suites.sh --coverage
rm -f ui/default.profraw

# `-ipath`: the older SwiftPM build layout (CI's Swift 6.0.3) writes to
# `.build/<triple>/debug/`, the newer one (Swift 6.4+) to
# `.build/out/Products/Debug/`.
# If a toolchain upgrade left a stale layout's tree behind, use the one the
# test run just wrote (newest), and look for test bundles only beside it.
CODECOV_DIR="$(
    find ui/.build -type d -ipath '*/debug/codecov' -exec stat -f '%m %N' {} + 2>/dev/null \
        | sort -rn | head -n 1 | cut -d' ' -f2-
)"
TEST_BINARY=""
if [[ -n "$CODECOV_DIR" ]]; then
    PRODUCTS_DIR="$(dirname "$CODECOV_DIR")"
    TEST_BINARY="$(
        find "$PRODUCTS_DIR" -maxdepth 4 -type f \
            -path '*/ChronoframeUIPackageTests.xctest/Contents/MacOS/ChronoframeUIPackageTests' \
            -print -quit
    )"
fi
# The newer layout builds one test bundle per test target instead of a single
# package bundle; hand llvm-cov every bundle so all instrumented code is seen.
EXTRA_OBJECTS=()
if [[ -z "$TEST_BINARY" && -n "$CODECOV_DIR" ]]; then
    while IFS= read -r binary; do
        if [[ -z "$TEST_BINARY" ]]; then
            TEST_BINARY="$binary"
        else
            EXTRA_OBJECTS+=(-object "$binary")
        fi
    done < <(find "$PRODUCTS_DIR" -maxdepth 4 -type f -path '*.xctest/Contents/MacOS/*' | sort)
fi

if [[ -z "$CODECOV_DIR" || -z "$TEST_BINARY" ]]; then
    echo "SwiftPM coverage artifacts were not created." >&2
    exit 1
fi

PROFDATA_PATH="$CODECOV_DIR/default.profdata"
CODECOV_PATH="$CODECOV_DIR/ChronoframeUI.json"
xcrun llvm-profdata merge -sparse "$CODECOV_DIR"/*.profraw -o "$PROFDATA_PATH"
xcrun llvm-cov export "$TEST_BINARY" ${EXTRA_OBJECTS[@]+"${EXTRA_OBJECTS[@]}"} \
    -instr-profile="$PROFDATA_PATH" -summary-only > "$CODECOV_PATH"

if [[ ! -f "$CODECOV_PATH" ]]; then
    echo "Coverage JSON not found at: $CODECOV_PATH" >&2
    exit 1
fi

if [[ "$MODE" == "export-only" ]]; then
    cp "$CODECOV_PATH" "$COVERAGE_FILE"
    exit 0
fi
else
    CODECOV_PATH="$COVERAGE_FILE"
    if [[ ! -s "$CODECOV_PATH" ]]; then
        echo "Coverage JSON not found at: $CODECOV_PATH" >&2
        exit 1
    fi
fi

# This gate intentionally excludes SwiftUI view bodies, app entry points,
# OS bridge wrappers, and other code where line coverage encourages shallow
# instantiation tests. It focuses on deterministic domain algorithms,
# planning, path building, hashing, indexing, and user-facing formatting.
#
# Edit MEANINGFUL_BASENAMES (not the regex) to add/remove files. Every
# basename listed here must resolve to a real .swift file under ui/Sources;
# the preflight loop below fails the build on phantom entries so the gate
# can't silently shrink when a file is renamed or removed.
MEANINGFUL_BASENAMES=(
    BLAKE2bHasher
    RunAccounting
    RunOutcomeRecord
    MediaLookupIndex
    BatchClock
    FreeMonthBatchPlanner
    DeduplicateReviewLane
    FreeDedupeBatchPlanner
    FolderSizeEstimator
    CopyPlanBuilder
    PairedSequenceAllocator
    DryRunPlanner
    EditedVariantDestinations
    MediaDiscovery
    PlanningPathBuilder
    DeduplicationPlanner
    DeduplicationProtection
    DeduplicateFolderRules
    DeduplicateFolderRulesStore
    PerceptualHash
    UserFacingErrorMessage
    RunHistoryIndexer
    "RunConfiguration+Profiles"
    TransferExecutor
    SourceReachability
    RevertExecutor
    DeduplicateExecutor
    ReorganizeExecutor
    DedupeFeatureCache
    PreviewReviewModels
    LibraryHealthScanner
    ClusterAnnotator
    ClusterConfidenceScorer
    DuplicateClusterer
    FingerprintIndex
    PhotoQualityScorer
    SafetyWarningDetector
    FaceExpressionAnalyzer
    BookmarkPathResolver
    FileIdentityHasher
    FileSystemMonitor
    WatchedSourceFreshness
    WatchedSourceCheckpointDatabase
    PhotosAuthorization
    PhotosCatalog
    PhotosExportPlanner
    PhotosExportExecutor
    EngineDomainModels
    BundleValidator
    OrganizerDatabase
    MediaDateResolver
    DeduplicatePairDetector
    DeduplicateScanner
    DestinationOperationLock
    LivePhotoMetadataLoader
    MutationRecoveryCoordinator
    GuardianModels
    GuardianManifestUpdater
    GuardianIntegrityClassifier
    GuardianMirrorPlanner
    GuardianRestorePlanner
    GuardianScheduler
    GuardianVerifyBaseline
    GuardianVerifyReport
    Entitlement
    TrialAllowance
    UnlockPresentation
    LicenseStatusPresentation
    FreeTestBatchPlanner
    TrialIndicatorPresentation
    NASVolumeClassifier
    NASSystemContainerRules
    NASLibraryIdentity
    NASMeteredFileReader
    NASAssessmentStore
    NASAssessmentScanner
    NASRemoteCopyPolicy
    NASDeduplicateFolderRefusal
    DeduplicateReviewSnapshot
    DeduplicateReviewRestorer
    PhotosImportCheckpoint
    NASCopyDestinationQualifier
    NASCopyDestinationRefusal
    SourceItemList
    TakeoutSidecarResolver
    TakeoutSidecarReader
    TakeoutDateReview
)

missing_basenames=()
for basename in "${MEANINGFUL_BASENAMES[@]}"; do
    if [[ -z "$(find ui/Sources -name "${basename}.swift" -print -quit)" ]]; then
        missing_basenames+=("$basename")
    fi
done
if (( ${#missing_basenames[@]} > 0 )); then
    echo "Phantom entries in MEANINGFUL_BASENAMES (no matching .swift under ui/Sources):" >&2
    for basename in "${missing_basenames[@]}"; do
        echo "  - ${basename}.swift" >&2
    done
    echo "Update the list in $(basename "$0") so the meaningful coverage gate stays load-bearing." >&2
    exit 2
fi

escape_regex_basename() {
    local input="$1"
    local escaped=""
    local i ch
    for (( i=0; i<${#input}; i++ )); do
        ch="${input:i:1}"
        case "$ch" in
            \\|.|\*|\+|\?|\(|\)|\[|\]|\{|\}|\||\^|\$|/)
                escaped+="\\${ch}"
                ;;
            *)
                escaped+="$ch"
                ;;
        esac
    done
    printf '%s' "$escaped"
}

regex_alternation=""
for basename in "${MEANINGFUL_BASENAMES[@]}"; do
    escaped="$(escape_regex_basename "$basename")"
    if [[ -z "$regex_alternation" ]]; then
        regex_alternation="$escaped"
    else
        regex_alternation+="|$escaped"
    fi
done
MEANINGFUL_REGEX="/(${regex_alternation})\\.swift\$"

summary_json="$(
    jq --arg regex "$MEANINGFUL_REGEX" '
        def add_lines:
            reduce .[] as $x ({count:0, covered:0};
                .count += $x.summary.lines.count
                | .covered += $x.summary.lines.covered
            )
            | .percent = (if .count == 0 then 0 else (.covered / .count * 100) end);

        .data[0].files as $files
        | {
            raw: ($files | map(.summary.lines) | reduce .[] as $x ({count:0, covered:0};
                .count += $x.count
                | .covered += $x.covered
            ) | .percent = (.covered / .count * 100)),
            meaningful: ($files | map(select(.filename | test($regex))) | add_lines),
            files: ($files
                | map(select(.filename | test($regex)))
                | map({
                    path: (.filename | sub("^.*/ui/Sources/"; "ui/Sources/")),
                    percent: .summary.lines.percent,
                    covered: .summary.lines.covered,
                    count: .summary.lines.count
                })
                | sort_by(.percent))
        }
    ' "$CODECOV_PATH"
)"

raw_percent="$(jq -r '.raw.percent' <<<"$summary_json")"
meaningful_percent="$(jq -r '.meaningful.percent' <<<"$summary_json")"
meaningful_covered="$(jq -r '.meaningful.covered' <<<"$summary_json")"
meaningful_count="$(jq -r '.meaningful.count' <<<"$summary_json")"

printf 'Raw Swift coverage: %.2f%%\n' "$raw_percent"
printf 'Meaningful Swift coverage: %.2f%% (%s/%s lines)\n' \
    "$meaningful_percent" "$meaningful_covered" "$meaningful_count"
echo
echo "Meaningful files:"
jq -r '.files[] | "  \(.path): \(.percent | tostring)% (\(.covered)/\(.count))"' <<<"$summary_json"

awk -v actual="$meaningful_percent" -v threshold="$THRESHOLD" '
    BEGIN {
        if (actual + 0.000001 < threshold) {
            printf("Meaningful Swift coverage %.2f%% is below the %.2f%% threshold.\n", actual, threshold) > "/dev/stderr"
            exit 1
        }
    }
'
