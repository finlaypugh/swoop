#!/usr/bin/env bash
# Package the app with no warnings in the release build, and start it in test mode.
set -uo pipefail
. "$(dirname "$0")/lib.sh"
log=$(mktemp) || exit 1
if ! bash scripts/package.sh -Xswiftc -warnings-as-errors 2>&1 | tee "$log"; then
  annotate "Packaging failed" "$log"; exit 1
fi
if matches "(^|[^A-Za-z])warning:" "$log"; then
  annotate "Release build has warnings" "$log"; exit 1
fi
binary="dist/Swoop.app/Contents/MacOS/Swoop"
[ -x "$binary" ] || { echo "::error title=Smoke test::$binary is missing"; exit 1; }
plutil -lint dist/Swoop.app/Contents/Info.plist || exit 1
"$binary" --self-test > "$log" 2>&1 &
pid=$!
for _ in $(seq 1 60); do kill -0 "$pid" 2>/dev/null || break; sleep 1; done
if kill -0 "$pid" 2>/dev/null; then kill "$pid"; annotate "Self-test hung" "$log"; exit 1; fi
if ! wait "$pid"; then annotate "Self-test failed" "$log"; exit 1; fi
cat "$log"
matches "^SWOOP SELF-TEST OK$" "$log" || { annotate "Self-test gave no OK line" "$log"; exit 1; }
