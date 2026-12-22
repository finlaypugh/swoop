#!/usr/bin/env bash
# Secret and personal-data scan over tracked files and every commit reachable from HEAD: names, messages, authors and
# changes. No file is exempt, this one included. Run before every push; CI runs it again.
# A tool that fails counts as a failed scan, never as a clean one.
set -euo pipefail
export LC_ALL=C
cd "$(git rev-parse --show-toplevel)"

shallow=$(git rev-parse --is-shallow-repository)
if [ "$shallow" != false ]; then
  echo "::error title=Secret scan::this clone does not hold the whole history; run \"git fetch --unshallow\" first"
  echo "Secret scan FAILED"; exit 1
fi

fail=0
report() { echo "::error title=Secret scan::$1"; fail=1; }
broken() { echo "::error title=Secret scan::the scan itself failed: $1"; echo "Secret scan FAILED"; exit 1; }

secret='-----BEGIN [A-Z ]*PRIVATE KEY-----|sk-ant-[A-Za-z0-9_-]{8,}|sk-(proj|svcacct|admin|or)-[A-Za-z0-9_-]{16,}|sk-[A-Za-z0-9]{32,}|gh[pousr]_[A-Za-z0-9]{30,}|github_pat_[A-Za-z0-9_]{30,}|AKIA[0-9A-Z]{16}|AIza[0-9A-Za-z_-]{35}|xox[baprs]-[A-Za-z0-9-]{10,}|eyJ[A-Za-z0-9_-]{15,}\.eyJ[A-Za-z0-9_-]{15,}\.[A-Za-z0-9_-]{10,}'
homepath='/(Users|home)/[A-Za-z][A-Za-z0-9._-]*'
allowed_home='/(Users|home)/(runner|example|someone)([^A-Za-z0-9._-]|$)'
# "/home/..." straight after the host of a web address is a page, not a folder.
web_home='s#(https?://[A-Za-z0-9-]+(\.[A-Za-z0-9-]+)+(:[0-9]+)?)/home/#\1/#g'
email='[A-Za-z0-9._%+-]+@[A-Za-z0-9-]+(\.[A-Za-z0-9-]+)*\.[A-Za-z]{2,}'
allowed_email='^(noreply@anthropic\.com|noreply@github\.com|git@github\.com|[0-9]+\+[A-Za-z0-9-]+@users\.noreply\.github\.com|[A-Za-z0-9._+-]+@example\.(com|org|net)|[A-Za-z0-9._+-]+@[1-9]x\.(png|jpg|jpeg|gif|heic|pdf|svg))$'
session='claude\.ai/code/session_[A-Za-z0-9]+'

credential_file='(^|/)(\.env(\..*)?|\.netrc|\.npmrc|\.credentials\.json|credentials\.json|id_(rsa|dsa|ecdsa|ed25519))$|\.(p12|pfx|p8|pem|key|cer|crt|der|jks|keystore|keychain|keychain-db|mobileprovision|provisionprofile|kdbx|ovpn)$'
media_file='\.(png|jpg|jpeg|gif|heic|heif|tif|tiff|bmp|webp|pdf|mov|mp4|m4v|avi|mkv|webm|m4a|mp3|wav|aif|aiff|aifc|caf|flac|ogg|opus|aac)$'

tmp=$(mktemp -d)
trap 'rm -rf "$tmp"' EXIT

# grep with status 1 (no match) made normal; anything above that is a failure of the tool.
search() { # $1 = output file, the rest = grep arguments
  local out=$1 status=0
  shift
  grep "$@" > "$out" || status=$?
  [ "$status" -le 1 ] || broken "grep ended with status $status"
}

check_text() { # $1 = label, $2 = file holding text
  search "$tmp/hits" -acE -e "$secret" -- "$2"
  [ "$(cat "$tmp/hits")" = 0 ] || report "possible secret in $1"

  sed -E "$web_home" "$2" > "$tmp/paths" || broken "sed could not read $1"
  search "$tmp/found" -aoE -e "$homepath([^A-Za-z0-9._-]|$)" -- "$tmp/paths"
  search "$tmp/hits" -avE -e "$allowed_home" -- "$tmp/found"
  [ ! -s "$tmp/hits" ] || report "personal home path in $1"

  search "$tmp/found" -aoE -e "$email" -- "$2"
  search "$tmp/hits" -aviE -e "$allowed_email" -- "$tmp/found"
  [ ! -s "$tmp/hits" ] || report "email address in $1"

  search "$tmp/hits" -acE -e "$session" -- "$2"
  [ "$(cat "$tmp/hits")" = 0 ] || report "session link in $1"
}

# Every file name, now and in history, so that a file deleted later is still found.
history=(git -c core.quotePath=false -c log.showRoot=true log -m --no-renames --no-color --no-ext-diff --no-textconv)
git ls-files -z > "$tmp/files" || broken "git ls-files"
"${history[@]}" -z --name-only --format= HEAD > "$tmp/old-files" || broken "git log (file names)"
tr '\0' '\n' < "$tmp/files" > "$tmp/names"
tr '\0' '\n' < "$tmp/old-files" >> "$tmp/names"
sort -u "$tmp/names" > "$tmp/all-names"
check_text "a file name" "$tmp/all-names"
search "$tmp/bad" -aiE -e "$credential_file" -- "$tmp/all-names"
while IFS= read -r name; do report "credential file tracked, now or in history: $name"; done < "$tmp/bad"
search "$tmp/bad" -aiE -e "$media_file" -- "$tmp/all-names"
while IFS= read -r name; do report "image, video, audio or PDF tracked, now or in history: $name"; done < "$tmp/bad"

# The files as they are now, uncommitted changes to tracked files included.
while IFS= read -r -d '' file; do
  if [ -L "$file" ]; then
    readlink -- "$file" > "$tmp/link" || broken "readlink $file"
    check_text "$file" "$tmp/link"
  elif [ -f "$file" ]; then
    check_text "$file" "./$file"
  fi
done < "$tmp/files"

# Every commit: first authors and messages (empty commits and merges too), then what each one changed.
git log --no-color --format='commit %H%n%an <%ae>%n%cn <%ce>%n%B' HEAD > "$tmp/messages" || broken "git log (messages)"
[ -s "$tmp/messages" ] || broken "there is no history to read"
check_text "a commit author or message" "$tmp/messages"
# The +/- markers become spaces, so that they cannot join on to the text behind them.
"${history[@]}" -p --text --output-indicator-new=' ' --output-indicator-old=' ' --format='commit %H' HEAD > "$tmp/changes" || broken "git log (changes)"
check_text "commit history" "$tmp/changes"

if [ "$fail" -ne 0 ]; then echo "Secret scan FAILED"; exit 1; fi
echo "Secret scan passed"
