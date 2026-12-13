#!/usr/bin/env bash
# Shared build/test wrapper for every docs/plan/* implementation plan.
# Kept so plan documents and subagents that name it keep working; the real
# wrapper is script/swift_local.sh.
set -euo pipefail
ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/../../../.." && pwd)"
case "${1:-}" in
  test) exec "$ROOT/script/swift_local.sh" test "${2:?usage: cf_swift.sh test FILTER}" ;;
  build|suite|coverage|guards|xcode) exec "$ROOT/script/swift_local.sh" "$@" ;;
  *) echo "usage: cf_swift.sh build | test FILTER | suite | coverage | guards [BASE_REF] | xcode" >&2; exit 2 ;;
esac
