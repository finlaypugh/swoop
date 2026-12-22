#!/usr/bin/env bash
# Build everything, tests included. Any warning fails.
set -uo pipefail
. "$(dirname "$0")/lib.sh"
log=$(mktemp)
swift --version
if ! swift build --build-tests --enable-code-coverage -Xswiftc -warnings-as-errors 2>&1 | tee "$log"; then
  annotate "Build failed" "$log"; exit 1
fi
if grep -qE "(^|[^A-Za-z])warning:" "$log"; then
  annotate "Build has warnings" "$log"; exit 1
fi
