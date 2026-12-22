#!/usr/bin/env bash
# Secret and personal-data scan over tracked files and every commit reachable from HEAD.
# Run before every push; CI runs it again.
set -euo pipefail
cd "$(git rev-parse --show-toplevel)"

fail=0
report() { echo "::error title=Secret scan::$1"; fail=1; }

secret='-----BEGIN [A-Z ]*PRIVATE KEY-----|sk-ant-[A-Za-z0-9_-]{8,}|sk-[A-Za-z0-9]{32,}|gh[pousr]_[A-Za-z0-9]{30,}|github_pat_[A-Za-z0-9_]{30,}|AKIA[0-9A-Z]{16}|AIza[0-9A-Za-z_-]{35}|xox[baprs]-[A-Za-z0-9-]{10,}|eyJ[A-Za-z0-9_-]{15,}\.eyJ[A-Za-z0-9_-]{15,}\.[A-Za-z0-9_-]{10,}'
homepath='/(Users|home)/[A-Za-z][A-Za-z0-9._-]*'
allowed_home='/(Users|home)/(runner|example|someone)([^A-Za-z0-9._-]|$)'
email='[A-Za-z0-9._%+-]+@[A-Za-z0-9-]+(\.[A-Za-z0-9-]+)*\.[A-Za-z]{2,}'
allowed_email='^(noreply@anthropic\.com|noreply@github\.com|git@github\.com|[0-9]+\+[A-Za-z0-9-]+@users\.noreply\.github\.com|[A-Za-z0-9._+-]+@example\.(com|org|net))$'
session='claude\.ai/code/session_[A-Za-z0-9]+'

check_text() { # $1 = label, $2 = file holding text
  local hits
  if grep -aqE -e "$secret" "$2"; then report "possible secret in $1"; fi
  hits=$(grep -aoE -e "$homepath([^A-Za-z0-9._-]|$)" "$2" | grep -avE -e "$allowed_home" || true)
  [ -z "$hits" ] || report "personal home path in $1"
  hits=$(grep -aoE -e "$email" "$2" | grep -avE -e "$allowed_email" || true)
  [ -z "$hits" ] || report "email address in $1"
  if grep -aqE -e "$session" "$2"; then report "session link in $1"; fi
}

tmp=$(mktemp -d)
trap 'rm -rf "$tmp"' EXIT

while IFS= read -r -d '' file; do
  case "$file" in
    *.p12|*.pem|*.key|*.cer|*.mobileprovision|.env|*/.env|.env.*) report "credential file tracked: $file" ;;
    *.png|*.jpg|*.jpeg|*.gif|*.heic|*.tiff|*.mov|*.mp4) report "image or video tracked (no screenshots): $file" ;;
  esac
  [ "$file" = ".github/scripts/scan.sh" ] && continue
  [ -f "$file" ] && check_text "$file" "$file"
done < <(git ls-files -z)

git log -p --no-color HEAD --format='commit %H%n%an <%ae>%n%cn <%ce>%n%B' -- . ':(exclude).github/scripts/scan.sh' > "$tmp/history"
check_text "commit history" "$tmp/history"

if [ "$fail" -ne 0 ]; then echo "Secret scan FAILED"; exit 1; fi
echo "Secret scan passed"
