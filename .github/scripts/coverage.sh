#!/usr/bin/env bash
# At least 85% line coverage for Sources/Core and for Sources/Brain.
set -euo pipefail
json=$(swift test --show-codecov-path)
python3 - "$json" <<'PY'
import json, sys
data = json.load(open(sys.argv[1]))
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
    percent = 100.0 if total == 0 else 100.0 * covered / total
    print(f"Sources/{folder}: {percent:.1f}% of {total} lines")
    for row in low:
        print("   ", row)
    if percent < 85.0:
        print(f"::error title=Coverage::Sources/{folder} is {percent:.1f}%, needs 85% :: " + "; ".join(low))
        failed = True
sys.exit(1 if failed else 0)
PY
