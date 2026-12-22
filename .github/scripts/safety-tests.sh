#!/usr/bin/env bash
# Every rule in safety-rules.txt needs two tests that ran and passed in every test run of this build (see test.sh).
# A rule is excused only while its source folder is still the untouched stub.
set -euo pipefail
here="$(cd "$(dirname "$0")" && pwd)"
. "$here/lib.sh"
cd "$(git rev-parse --show-toplevel)"
fail=0
count=0
problem() { echo "::error title=Safety tests::$1"; fail=1; }

while read -r rule folder extra || [ -n "$rule" ]; do
  case "$rule" in ''|'#'*) continue ;; esac
  count=$((count + 1))
  if [ -z "$folder" ] || [ -n "$extra" ]; then problem "cannot read the line for $rule"; continue; fi
  [ -d "Tests/${folder}Tests" ] || { problem "Tests/${folder}Tests does not exist"; continue; }
  if is_stub "$folder"; then
    echo "$rule: Sources/$folder not written yet"; continue
  fi
  for suffix in isBlockedOrAsks harmlessActionPasses; do
    name="testRule_${rule}_${suffix}"
    for run in 1 2 3 4 5; do
      log=".build/test-logs/run-$run.log"
      [ -f "$log" ] || { problem "$log is missing, run test.sh first"; break 2; }
      if ! matches "^Test Case '-\[${folder}Tests\.[A-Za-z0-9_]+ ${name}\]' passed" "$log"; then
        problem "$name did not pass in Tests/${folder}Tests (run $run)"; break
      fi
    done
  done
done < .github/safety-rules.txt

[ "$count" -gt 0 ] || problem "safety-rules.txt lists no rules"
exit $fail
