#!/usr/bin/env bash
# Proves that gitleaks.sh finds a planted key and that a repository cannot switch it off.
set -euo pipefail
here="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
tmp=$(mktemp -d)
trap 'rm -rf "$tmp"' EXIT
repo="$tmp/repo"
g() { git -C "$repo" -c user.name=test -c user.email=test@example.com -c commit.gpgsign=false "$@"; }
new_repo() { rm -rf "$repo"; mkdir "$repo"; g init -q; echo harmless > "$repo/a.txt"; }
commit() { g add -A -f; g commit -qm test; }
run() { (cd "$repo" && bash "$here/gitleaks.sh" > "$tmp/output" 2>&1); }
fail() { cat "$tmp/output"; echo "::error title=gitleaks self-test::$1"; exit 1; }
must_catch() { # $1 = case, $2 = words the output must hold
  if run; then fail "missed: $1"; fi
  grep -qE -- "$2" "$tmp/output" || fail "wrong output for: $1"
}
# Made up, and put together at run time so that this file is clean.
key="ghp_$(printf '%s' 'x7Kq2Vb9Lm4' 'Tz8Rw1Yc6Nd3' 'Hf5Js0Pg7Au2E')"

new_repo; commit; run || fail "rejected a clean repository"
new_repo; echo "token = \"$key\"" > "$repo/a.txt"; commit; must_catch "a planted key" "leaks found: [1-9]"
new_repo; echo "token = \"$key\" # gitleaks:allow" > "$repo/a.txt"; commit; must_catch "a key with an allow comment" "leaks found: [1-9]"
new_repo; echo "token = \"$key\"" > "$repo/a.txt"; commit; echo harmless > "$repo/a.txt"; commit
must_catch "a key removed later" "leaks found: [1-9]"
new_repo; echo "*.txt -diff" > "$repo/.gitattributes"; echo "token = \"$key\"" > "$repo/a.txt"; commit
must_catch "a key hidden by .gitattributes" "leaks found: [1-9]"
# Added by the merge commit itself and removed after it.
new_repo; g checkout -q -b base; commit; g checkout -q -b side; echo b > "$repo/b.txt"; commit
g checkout -q base; echo c > "$repo/c.txt"; commit
g merge -q --no-commit --no-ff side > /dev/null 2>&1; echo "token = \"$key\"" > "$repo/a.txt"; commit
echo harmless > "$repo/a.txt"; commit
must_catch "a key added in a merge commit" "leaks found: [1-9]"
for name in .gitleaks.toml .gitleaksignore docs/.gitleaksignore; do
  new_repo; mkdir -p "$(dirname "$repo/$name")"; : > "$repo/$name"; commit
  must_catch "$name" "settings file is not allowed"
done
echo "gitleaks self-test passed"
