#!/usr/bin/env bash
# Runs the posting step of claude-approve.yml against a stand-in for gh, and proves that it approves only on a clear
# verdict for a commit that is still the newest, with both checks passed and no open thread.
set -euo pipefail
here="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
tmp=$(mktemp -d)
trap 'rm -rf "$tmp"' EXIT
mkdir "$tmp/bin"
sed -n '/# post-verdict begin/,/# post-verdict end/p' "$here/../workflows/claude-approve.yml" > "$tmp/post.sh"
grep -q "pulls/\$PR/reviews" "$tmp/post.sh" || { echo "::error title=Approval test::posting step not found"; exit 1; }

cat > "$tmp/bin/gh" <<'GH'
#!/usr/bin/env bash
[ -z "${GH_BROKEN:-}" ] || exit 1
case "$*" in
  "api --method POST repos/o/r/pulls/7/reviews --input - --jq .state") cat > "$POSTED" ;;
  "api graphql -f query=q -f owner=o -f name=r -F pr=7") echo "$THREADS" ;;
  "api repos/o/r/commits/abc/check-runs?per_page=100") echo "$CHECKS" ;;
  "api repos/o/r/pulls/7 --jq .head.sha") echo "$CURRENT" ;;
  "api --paginate repos/o/r/pulls/7/files?per_page=100 --jq "*) printf '%b\n' "${FILES:-Sources/a.swift}" ;;
  *) echo "unexpected call: gh $*" >&2; exit 1 ;;
esac
GH
chmod +x "$tmp/bin/gh"

check() { printf '{"name":"%s","conclusion":%s,"app":{"slug":"%s"}}' "$1" "$2" "${3:-github-actions}"; }
runs() { local IFS=,; echo "{\"check_runs\":[$*]}"; }
threads() { echo "{\"data\":{\"repository\":{\"pullRequest\":{\"reviewThreads\":{\"totalCount\":$1,\"nodes\":[$2]}}}}}"; }
scan=$(check "Secret scan" '"success"')
build=$(check "Build, test, package" '"success"')
good_checks=$(runs "$scan" "$build")
no_threads=$(threads 0 "")

expect() { # $1 = APPROVE, REQUEST_CHANGES or NOTHING; $2 = case; $3 = verdict; then optional checks, threads, newest commit
  local got=NOTHING status=0
  rm -f "$tmp/posted"
  VERDICT="$3" CHECKS="${4:-$good_checks}" THREADS="${5:-$no_threads}" CURRENT="${6:-abc}" POSTED="$tmp/posted" \
    REPO=o/r PR=7 HEAD_SHA=abc QUERY=q PATH="$tmp/bin:$PATH" bash "$tmp/post.sh" > "$tmp/output" 2>&1 || status=$?
  if [ -s "$tmp/posted" ]; then
    got=$(jq -r .event "$tmp/posted")
    [ "$(jq -r .commit_id "$tmp/posted")" = abc ] && [ -n "$(jq -r .body "$tmp/posted")" ] || got="a broken review"
  fi
  # A run that posts nothing must end red, and a run that posts must end green.
  if [ "$got" = NOTHING ]; then
    [ "$status" -ne 0 ] || got="nothing, and a green run"
  else
    [ "$status" -eq 0 ] || got="$got, and a red run"
  fi
  [ "$got" = "$1" ] || { cat "$tmp/output"; echo "::error title=Approval test::$2: expected $1, got $got"; exit 1; }
}

ok=$'APPROVE\nAll fine.\n'
expect APPROVE "clear approval" "$ok"
expect APPROVE "approval without a text" "APPROVE"
expect REQUEST_CHANGES "clear refusal" $'REQUEST_CHANGES\nA bug.'
grep -q "A bug" "$tmp/posted" || { echo "::error title=Approval test::the text of the review was lost"; exit 1; }
for unclear in "" $'\nAPPROVE' "approve" "APPROVE " " APPROVE" $'APPROVE\r\nfine' "APPROVED" "I APPROVE" \
  $'REQUEST_CHANGES\nAPPROVE' '$(echo APPROVE)' "\`echo APPROVE\`"; do
  expect REQUEST_CHANGES "unclear verdict '$unclear'" "$unclear"
done
expect REQUEST_CHANGES "failed check" "$ok" "$(runs "$scan" "$(check "Build, test, package" '"failure"')")"
expect REQUEST_CHANGES "unfinished check" "$ok" "$(runs "$scan" "$(check "Build, test, package" null)")"
expect REQUEST_CHANGES "missing check" "$ok" "$(runs "$scan")"
expect REQUEST_CHANGES "no checks" "$ok" "$(runs)"
expect REQUEST_CHANGES "one of two runs failed" "$ok" "$(runs "$scan" "$build" "$(check "Secret scan" '"failure"')")"
expect REQUEST_CHANGES "check from another app" "$ok" "$(runs "$scan" "$(check "Build, test, package" '"success"' other)")"
expect APPROVE "resolved thread" "$ok" "$good_checks" "$(threads 1 '{"isResolved":true}')"
expect REQUEST_CHANGES "open thread" "$ok" "$good_checks" "$(threads 1 '{"isResolved":false}')"
expect REQUEST_CHANGES "threads that were not listed" "$ok" "$good_checks" "$(threads 101 '{"isResolved":true}')"
expect NOTHING "new commit during the review" "$ok" "$good_checks" "$no_threads" def
export FILES
for FILES in '.github/workflows/x.yml\t' 'Sources/a.swift\t\n.claude/settings.json\t' 'docs/x.yml\t.github/workflows/x.yml'; do
  expect REQUEST_CHANGES "protected file '$FILES'" "$ok"
done
FILES='docs/.github.md\t\nSources/claude/a.swift\t'
expect APPROVE "similar names that are not protected" "$ok"
FILES=$(printf 'Sources/%s.swift\\n' $(seq 3000))
expect REQUEST_CHANGES "too many files to check" "$ok"
unset FILES

export GH_BROKEN=1
expect NOTHING "GitHub cannot be reached" "$ok"
unset GH_BROKEN

# The job that runs Claude must stay without a shell, without write access and without the pull request checked out.
sed -n '/^  review:/,/^  post:/p' "$here/../workflows/claude-approve.yml" > "$tmp/review.yml"
weak() { echo "::error title=Approval test::the review job $1"; exit 1; }
same() { # $1 = what, $2 = expected lines, $3 = lines found; indentation does not matter
  [ "$(sed 's/^ *//' <<< "$3")" = "$2" ] || weak "has other $1 than the ones checked here"
}
same permissions 'permissions:
contents: read
pull-requests: read
checks: read' "$(sed -n '/^ *permissions:/,/^ *outputs:/{/outputs:/!p;}' "$tmp/review.yml")"
same "arguments for Claude" 'claude_args: >-
--model opus
--setting-sources user
--strict-mcp-config
--permission-mode dontAsk
--tools "Read,Grep,Glob,Write"
--allowedTools "Read(/${{ runner.temp }}/review/**),Edit(/${{ runner.temp }}/review/verdict.md)"
--disallowedTools "Read(//proc/**),Read(.git/**)"' "$(sed -n '/^ *claude_args:/,/^ *prompt:/{/prompt:/!p;}' "$tmp/review.yml")"
same checkouts 'uses: actions/checkout@11d5960a326750d5838078e36cf38b85af677262 # v4
with:
ref: ${{ github.event.repository.default_branch }}
fetch-depth: 0
persist-credentials: false' "$(grep -A4 'actions/checkout' "$tmp/review.yml" | sed 's/^ *- //')"
grep -q '^  pull_request_target:$' "$here/../workflows/claude-approve.yml" || weak "can be rewritten by the pull request"
grep -q '^  pull_request:$' "$here/../workflows/claude-approve.yml" && weak "also runs from the pull request's copy"
grep -q '^    environment: approval$' "$tmp/review.yml" || weak "does not use the approval environment"
echo "Approval test passed"
