#!/usr/bin/env bash
set -euo pipefail
cd "$(git rev-parse --show-toplevel)"
fail=0
while read -r rule folder; do
  case "$rule" in ''|'#'*) continue ;; esac
  if [ -z "$(find "Sources/$folder" -name '*.swift' ! -name 'Module.swift' -print -quit)" ]; then
    echo "$rule: Sources/$folder not written yet"; continue
  fi
  for suffix in isBlockedOrAsks harmlessActionPasses; do
    if ! grep -rqE "func testRule_${rule}_${suffix}\b" "Tests/${folder}Tests"; then
      echo "::error title=Safety tests::missing testRule_${rule}_${suffix} in Tests/${folder}Tests"; fail=1
    fi
  done
done < .github/safety-rules.txt
exit $fail
