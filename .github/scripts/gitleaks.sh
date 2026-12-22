#!/usr/bin/env bash
# Runs gitleaks over the whole history with its own default rules. A pull request cannot quieten it: the configuration
# is written here, its .gitattributes cannot hide text (--text), merges are read too (-m), "gitleaks:allow" comments are ignored, and a gitleaks settings file in the repository is an error.
# GITLEAKS_BIN names a local gitleaks to use instead of the pinned image.
set -euo pipefail
cd "$(git rev-parse --show-toplevel)"
image=ghcr.io/gitleaks/gitleaks:v8.21.2@sha256:0e99e8821643ea5b235718642b93bb32486af9c8162c8b8731f7cbdc951a7f46

found=$(find . -path ./.git -prune -o \( -iname '*gitleaks*.toml' -o -iname '.gitleaksignore' \) -print)
if [ -n "$found" ]; then
  echo "::error title=gitleaks::a gitleaks settings file is not allowed in this repository: $found"; exit 1
fi

tmp=$(mktemp -d)
trap 'rm -rf "$tmp"' EXIT
printf '[extend]\nuseDefault = true\n' > "$tmp/config.toml"
chmod 755 "$tmp"
options=(--redact --no-banner --ignore-gitleaks-allow --log-opts="--text -m --full-history --all")
if [ -n "${GITLEAKS_BIN:-}" ]; then
  "$GITLEAKS_BIN" git . --config "$tmp/config.toml" "${options[@]}"
else
  docker run --rm -v "$PWD:/repo:ro" -v "$tmp:/settings:ro" "$image" git /repo --config /settings/config.toml "${options[@]}"
fi
