#!/usr/bin/env bash
# Build Swoop and put it in the Applications folder, so that it opens from Launchpad and Spotlight.
set -euo pipefail

cd "$(dirname "${BASH_SOURCE[0]}")/.."
bash scripts/package.sh "$@"

# A running copy would keep running the old program.
pkill -x Swoop || true
rm -rf /Applications/Swoop.app
ditto dist/Swoop.app /Applications/Swoop.app
echo "Installed /Applications/Swoop.app"
