#!/usr/bin/env bash
# Run by Swoop's "Update Swoop" menu entry. "check" prints what is new on main, one line per change.
# "install" gets it, builds and installs it, and opens the new Swoop.
set -euo pipefail

# All in one function, so that bash has read it before "git pull" changes this file.
main() {
    cd "$(dirname "${BASH_SOURCE[0]}")/.."
    # An app opened from Launchpad does not have the settings of a Terminal.
    if [ -z "${DEVELOPER_DIR:-}" ] && [ -d /Applications/Xcode.app ]; then
        export DEVELOPER_DIR=/Applications/Xcode.app/Contents/Developer
    fi
    export GIT_TERMINAL_PROMPT=0
    case "${1:-}" in
        check)
            git fetch -q origin main
            git log --first-parent --format=%s HEAD..origin/main
            ;;
        install)
            git checkout -q main
            git pull -q --ff-only origin main
            bash scripts/install.sh
            open /Applications/Swoop.app
            ;;
        *)
            echo "usage: update.sh check|install" >&2
            exit 2
            ;;
    esac
}
main "$@"
exit
