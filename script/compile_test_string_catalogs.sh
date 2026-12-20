#!/usr/bin/env bash
set -euo pipefail

# Compiles string catalogs that SwiftPM copied into a built resource bundle as-is.
#
# SwiftPM before Swift 6.4 (CI's Xcode 16.4) copies `.xcstrings` without compiling it, so
# every language falls back to the English keys and a test that lays out a German screen
# silently measures English. Newer toolchains compile the catalog and leave no raw copy in
# the bundle, so this does nothing there.
#
# Usage: script/compile_test_string_catalogs.sh <products-directory>

if [[ $# -ne 1 || ! -d "$1" ]]; then
    echo "Usage: $(basename "$0") <products-directory>" >&2
    exit 2
fi

while IFS= read -r catalog; do
    echo "Compiling string catalog $catalog"
    xcrun xcstringstool compile --output-directory "$(dirname "$catalog")" "$catalog"
done < <(find "$1" -type f -path '*.bundle/*' -name '*.xcstrings' -print)
