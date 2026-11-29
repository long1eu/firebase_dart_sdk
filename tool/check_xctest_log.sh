#!/usr/bin/env bash
# Fails unless the xcodebuild test log $1 has at least one passed test case, no failed or skipped
# one, and "TEST SUCCEEDED": a run that executed zero tests also prints TEST SUCCEEDED, and a
# skipped test (XCTSkip) is one that stopped running. Each further argument `Class=N` also
# requires at least N passed test cases of that class, so that a test class that stops being run
# (or loses tests) fails. Used by the CI job "secure-flow-flutter-apple".
# Usage: tool/check_xctest_log.sh <log> [Class=N ...]
set -euo pipefail
log="$1"
shift
passed="$(grep -cE "Test [Cc]ase .*passed" "$log" || true)"
failed="$(grep -cE "Test [Cc]ase .*failed" "$log" || true)"
skipped="$(grep -cE "Test [Cc]ase .*skipped" "$log" || true)"
echo "XCTest: $passed passed, $failed failed, $skipped skipped"
if [ "$passed" -eq 0 ] || [ "$failed" -ne 0 ] || [ "$skipped" -ne 0 ] ||
  ! grep -q 'TEST SUCCEEDED' "$log"; then
  echo "::error::No XCTest passed, one failed or was skipped, or the run did not succeed ($log)."
  exit 1
fi
for expected in "$@"; do
  class="${expected%%=*}"
  minimum="${expected#*=}"
  # "Test case 'Class.test()' passed" (Swift Testing style) or "Test Case '-[Module.Class test]' passed".
  count="$(grep -cE "Test [Cc]ase '(-\\[[A-Za-z0-9_]+\\.)?${class}[ .][^']*' passed" "$log" || true)"
  echo "XCTest: $class: $count passed (at least $minimum expected)"
  if [ "$count" -lt "$minimum" ]; then
    echo "::error::Only $count tests of $class passed; at least $minimum were expected ($log)."
    exit 1
  fi
done
