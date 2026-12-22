#!/usr/bin/env bash
# All tests, five times in a row, no retries, no skips.
set -uo pipefail
. "$(dirname "$0")/lib.sh"
if grep -rnE "XCTSkip|XCTExpectFailure|\.disabled\(|withKnownIssue" Tests; then
  echo "::error title=Tests::skipped or expected-failure tests are not allowed"; exit 1
fi
for run in 1 2 3 4 5; do
  log=$(mktemp)
  echo "=== test run $run of 5 ==="
  if ! swift test --skip-build --enable-code-coverage 2>&1 | tee "$log"; then
    annotate "Tests failed on run $run" "$log"; exit 1
  fi
  if grep -qE "Test Case .* skipped|with [0-9]+ tests? skipped" "$log"; then
    annotate "Tests were skipped on run $run" "$log"; exit 1
  fi
  if ! grep -qE "Executed [1-9][0-9]* tests?" "$log"; then
    annotate "No tests ran on run $run" "$log"; exit 1
  fi
done
