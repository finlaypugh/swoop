#!/usr/bin/env bash
# Build everything, tests included. Any warning fails. The release build is checked in smoke.sh.
set -uo pipefail
. "$(dirname "$0")/lib.sh"
log=$(mktemp) || exit 1
swift --version
if ! swift build --build-tests --enable-code-coverage -Xswiftc -warnings-as-errors 2>&1 | tee "$log"; then
  annotate "Build failed" "$log"; exit 1
fi
if matches "(^|[^A-Za-z])warning:" "$log"; then
  annotate "Build has warnings" "$log"; exit 1
fi
