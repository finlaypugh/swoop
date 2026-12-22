#!/usr/bin/env bash
# Proves that scan.sh catches planted data, in its own file too, and lets harmless text through. Planted strings are put
# together at run time so that this file does not trip the scan.
set -euo pipefail
here="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
tmp=$(mktemp -d)
trap 'rm -rf "$tmp"' EXIT
export GIT_CONFIG_GLOBAL=/dev/null GIT_CONFIG_NOSYSTEM=1
repo="$tmp/repo"

g() { git -C "$repo" -c user.name=test -c user.email="${author:-test@example.com}" -c commit.gpgsign=false "$@"; }
new_repo() {
  rm -rf "$repo"; mkdir -p "$repo/.github/scripts"
  cp "$here/scan.sh" "$repo/.github/scripts/scan.sh"
  g init -q -b main
  echo "harmless text" > "$repo/a.txt"; commit
}
commit() { g add -A -f; g commit -q --allow-empty -m "${1:-test}"; }
scan() { (cd "$repo" && PATH="${fake_path:-}$PATH" bash .github/scripts/scan.sh > "$tmp/output" 2>&1); }
fail() { echo "::error title=Scanner self-test::$1"; exit 1; }
must_pass() { scan || { cat "$tmp/output"; fail "rejected: $1"; }; }
must_catch() { # $1 = what, $2 = words the report must hold
  if scan; then fail "missed: $1"; fi
  grep -qF -- "$2" "$tmp/output" || { cat "$tmp/output"; fail "wrong report for: $1"; }
}

new_repo; must_pass "a clean repository"

slash=/ at=@
person="planted.person${at}mail.test-domain.io"
home="${slash}Users${slash}plantedname"
plant() { # $1 = planted text, $2 = words the report must hold
  local target
  for target in a.txt .github/scripts/scan.sh; do
    new_repo; echo "# $1" >> "$repo/$target"; commit
    must_catch "$2 in $target" "$2"
  done
  new_repo; echo "$1" > "$repo/a.txt"; commit; echo clean > "$repo/a.txt"; commit
  must_catch "$2 in an older commit" "$2"
  new_repo; echo "$1" > "$repo/a.txt"
  must_catch "$2 not committed yet" "$2"
  new_repo; commit "about $1"
  must_catch "$2 in the message of an empty commit" "$2"
}
a20=$(printf 'a%.0s' {1..20})
plant "sk-ant-$a20" "possible secret"
plant "sk-proj-$a20" "possible secret"
plant "ghp_$a20$a20" "possible secret"
plant "-----BEGIN RSA PRIVATE"" KEY-----" "possible secret"
plant_once() { # the same, only in one commit: enough to prove that the pattern works
  new_repo; echo "key: $1" > "$repo/a.txt"; commit
  must_catch "$1" "possible secret"
}
for kind in svcacct admin or; do plant_once "sk-$kind-$a20"; done
plant_once "sk-$a20$a20"
for kind in o u s r; do plant_once "gh${kind}_$a20$a20"; done
plant_once "github_pat_$a20$a20"
plant_once "AKIA$(printf 'A%.0s' {1..16})"
plant_once "AIza$(printf 'a%.0s' {1..35})"
for kind in b a p r s; do plant_once "xox$kind-$a20"; done
plant_once "eyJ$a20.eyJ$a20.$a20"
plant "$home${slash}file" "personal home path"
plant "file:${slash}${slash}$home" "personal home path"
plant "${slash}home${slash}plantedname" "personal home path"
plant "$person" "email address"
plant "claude.ai${slash}code${slash}session_abc123" "session link"

new_repo; author="$person"; commit; author=""
must_catch "the author of an empty commit" "email address"

# Data that only ever existed on a side branch, dropped again by the merge.
new_repo; g checkout -q -b side; echo "$person" > "$repo/b.txt"; commit
g checkout -q main; echo more > "$repo/a.txt"; commit
g merge -q --no-commit --no-ff side > /dev/null 2>&1; rm "$repo/b.txt"; commit
must_catch "a merged side branch" "email address"
# Data added by the merge commit itself.
new_repo; g checkout -q -b side; echo b > "$repo/b.txt"; commit
g checkout -q main; echo more > "$repo/a.txt"; commit
g merge -q --no-commit --no-ff side > /dev/null 2>&1; echo "$person" > "$repo/c.txt"; commit; rm "$repo/c.txt"; commit
must_catch "a merge commit" "email address"

new_repo; ln -s "$home" "$repo/link"; commit
must_catch "the target of a link" "personal home path"
new_repo; printf '\0\1binary %s\0' "$person" > "$repo/data.bin"; commit; rm "$repo/data.bin"; commit
must_catch "an old binary file" "email address"
new_repo; echo x > "$repo/$person.txt"; commit
must_catch "a file name" "email address"

for name in config/.env.local .env signing.P12 AuthKey.p8 login.keychain-db deploy/id_ed25519 .netrc; do
  new_repo; mkdir -p "$(dirname "$repo/$name")"; echo x > "$repo/$name"; commit
  must_catch "$name" "credential file"
  rm "$repo/$name"; commit
  must_catch "$name after it was deleted" "credential file"
done
for name in shot.PNG docs/shot.webp page.pdf voice.m4a voice.WAV clip.mov; do
  new_repo; mkdir -p "$(dirname "$repo/$name")"; echo x > "$repo/$name"; commit
  must_catch "$name" "image, video, audio or PDF"
  rm "$repo/$name"; commit
  must_catch "$name after it was deleted" "image, video, audio or PDF"
done

for text in "icon${at}2x.png" "https://www.example.com${slash}home${slash}page" "someone${at}example.com" \
  "${slash}Users${slash}runner${slash}work" "Environment.swift key monkey.keys" "noreply${at}anthropic.com"; do
  new_repo; echo "$text" > "$repo/a.txt"; commit
  must_pass "$text"
done

# A clone without its history cannot be judged.
new_repo; echo "$person" > "$repo/a.txt"; commit; echo clean > "$repo/a.txt"; commit
mv "$repo" "$tmp/full"; git clone -q --depth 1 "file://$tmp/full" "$repo"; rm -rf "$tmp/full"
must_catch "a shallow clone" "whole history"

# A tool that breaks must fail the scan.
for tool in grep sed git; do
  new_repo
  rm -rf "$tmp/bin"; mkdir "$tmp/bin"
  case "$tool" in
    git) printf '#!/bin/sh\ncase " $* " in *" ls-files "*) exit 128;; esac\nexec "%s" "$@"\n' "$(command -v git)" ;;
    *) printf '#!/bin/sh\nexit 2\n' ;;
  esac > "$tmp/bin/$tool"
  chmod +x "$tmp/bin/$tool"
  fake_path="$tmp/bin:"
  must_catch "a broken $tool" "the scan itself failed"
  fake_path=""
done
echo "Scanner self-test passed"
