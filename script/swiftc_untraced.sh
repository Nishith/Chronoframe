#!/bin/bash
# Runs swiftc outside the CodeQL build tracer.
#
# The CodeQL workflow passes this as SWIFT_EXEC_MANIFEST, so SwiftPM uses it only to
# compile Package.swift. App sources still go through the traced compiler.
set -euo pipefail

swiftc="$(xcrun --find swiftc)"
unset DYLD_INSERT_LIBRARIES "${!CODEQL_@}" "${!SEMMLE_@}"
exec "$swiftc" "$@"
