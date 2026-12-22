#!/usr/bin/env bash
# At least 85% line coverage for Sources/Core and for Sources/Brain. Nothing measured is only fine while the folder is
# still the untouched stub. An optional argument names a coverage file to read instead of the one from the last test run.
set -euo pipefail
. "$(dirname "$0")/lib.sh"
json=${1:-$(swift test --show-codecov-path)}
stubs=""
for folder in Core Brain; do
  if is_stub "$folder"; then stubs="$stubs $folder"; fi
done
python3 - "$json" "$stubs" <<'PY'
import json, sys
data = json.load(open(sys.argv[1]))
stubs = sys.argv[2].split()
failed = False
for folder in ("Core", "Brain"):
    covered = total = 0
    low = []
    for f in data["data"][0]["files"]:
        if f"/Sources/{folder}/" in f["filename"]:
            lines = f["summary"]["lines"]
            covered += lines["covered"]
            total += lines["count"]
            low.append(f'{f["filename"].split("/Sources/")[1]} {lines["covered"]}/{lines["count"]}')
    if total == 0:
        if folder in stubs:
            print(f"Sources/{folder}: not written yet")
        else:
            print(f"::error title=Coverage::no lines were measured in Sources/{folder}")
            failed = True
        continue
    percent = 100.0 * covered / total
    print(f"Sources/{folder}: {percent:.1f}% of {total} lines")
    for row in low:
        print("   ", row)
    if percent < 85.0:
        print(f"::error title=Coverage::Sources/{folder} is {percent:.1f}%, needs 85% :: " + "; ".join(low))
        failed = True
sys.exit(1 if failed else 0)
PY
