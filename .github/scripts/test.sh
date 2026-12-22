#!/usr/bin/env bash
# All tests, five times in a row, no retries, no skips. The logs are kept for safety-tests.sh.
set -uo pipefail
. "$(dirname "$0")/lib.sh"
logs=.build/test-logs

# Ways to skip a test, to expect its failure, or to switch it off by name, comment or condition.
sources=$(mktemp) || exit 1
find Tests -name '*.swift' -type f -exec cat {} + > "$sources" || exit 1
[ -s "$sources" ] || { echo "::error title=Tests::no test sources found"; exit 1; }
banned='XCTSkip|XCTExpectFailure|withKnownIssue|\.disabled\(|\.enabled\(|#if +(false|0)([^A-Za-z0-9_]|$)'
banned="$banned|func +([xX]|_+|[dD]isabled_?|[sS]kip(ped)?_?|[iI]gnored?_?|[oO]ff_?|[nN]o_?)[tT]est"
banned="$banned|//.*func +test|//.*@Test"
if matches "$banned" "$sources"; then
  grep -rnE -e "$banned" Tests
  echo "::error title=Tests::skipped, switched-off or expected-failure tests are not allowed"; exit 1
fi

rm -rf "$logs" && mkdir -p "$logs" || exit 1
for run in 1 2 3 4 5; do
  log="$logs/run-$run.log"
  echo "=== test run $run of 5 ==="
  if ! swift test --skip-build --enable-code-coverage 2>&1 | tee "$log"; then
    annotate "Tests failed on run $run" "$log"; exit 1
  fi
  # XCTest: "Test Case '...' skipped (0.0 seconds)", "with 1 test skipped". Swift Testing: "Test foo() skipped."
  if matches "(Test Case|Test|Suite) .* skipped([ .:(]|$)|with [0-9]+ tests? skipped" "$log"; then
    annotate "Tests were skipped on run $run" "$log"; exit 1
  fi
  if ! matches "Executed [1-9][0-9]* tests?" "$log"; then
    annotate "No tests ran on run $run" "$log"; exit 1
  fi
done
