#!/usr/bin/env bash
# Fails unless the xcodebuild test log $1 has at least one passed test case, no failed or skipped
# one, and "TEST SUCCEEDED": a run that executed zero tests also prints TEST SUCCEEDED, and a
# skipped test (XCTSkip) is one that stopped running. Used by the CI job
# "secure-flow-flutter-apple".
set -euo pipefail
log="$1"
passed="$(grep -cE "Test [Cc]ase .*passed" "$log" || true)"
failed="$(grep -cE "Test [Cc]ase .*failed" "$log" || true)"
skipped="$(grep -cE "Test [Cc]ase .*skipped" "$log" || true)"
echo "XCTest: $passed passed, $failed failed, $skipped skipped"
if [ "$passed" -eq 0 ] || [ "$failed" -ne 0 ] || [ "$skipped" -ne 0 ] ||
  ! grep -q 'TEST SUCCEEDED' "$log"; then
  echo "::error::No XCTest passed, one failed or was skipped, or the run did not succeed ($log)."
  exit 1
fi
