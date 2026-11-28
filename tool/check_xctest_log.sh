#!/usr/bin/env bash
# Fails unless the xcodebuild test log $1 has at least one passed test case, no failed or skipped
# one, and "TEST SUCCEEDED": a run that executed zero tests also prints TEST SUCCEEDED, and a
# skipped test (XCTSkip) is not a pass. With $2 and $3, it also fails unless at least $3 test cases
# of the class $2 passed (a test file left out of the target runs no test of its own). Used by the
# CI job "secure-flow-flutter-apple".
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
if [ $# -ge 3 ]; then
  class="$2"
  minimum="$3"
  # "Test case 'Class.test()' passed" (Swift Testing style) or "Test Case '-[Module.Class test]' passed".
  of_class="$(grep -cE "Test [Cc]ase '(-\\[[A-Za-z0-9_]+\\.)?${class}[ .][^']*' passed" "$log" || true)"
  echo "XCTest: $of_class of $class passed (at least $minimum expected)"
  if [ "$of_class" -lt "$minimum" ]; then
    echo "::error::Only $of_class XCTests of $class passed; at least $minimum expected ($log)."
    exit 1
  fi
fi
