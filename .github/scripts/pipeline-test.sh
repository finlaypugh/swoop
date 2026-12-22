#!/usr/bin/env bash
# Proves that the build, test, safety-test and coverage gates fail when they should. Uses a stand-in for swift, so it
# needs no Mac.
set -euo pipefail
here="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
tmp=$(mktemp -d)
trap 'rm -rf "$tmp"' EXIT
mkdir "$tmp/bin"
cat > "$tmp/bin/swift" <<'SWIFT'
#!/usr/bin/env bash
cat "$SWIFT_OUTPUT"
exit "${SWIFT_STATUS:-0}"
SWIFT
chmod +x "$tmp/bin/swift"
export PATH="$tmp/bin:$PATH" SWIFT_OUTPUT="$tmp/swift-output" SWIFT_STATUS=0
repo="$tmp/repo"

fail() { cat "$tmp/output"; echo "::error title=Pipeline self-test::$1"; exit 1; }
run() { (cd "$repo" && bash ".github/scripts/$1" ${2:+"$2"} > "$tmp/output" 2>&1); }
must_pass() { run "$1" "${3:-}" || fail "$1 rejected: $2"; }
must_fail() { if run "$1" "${3:-}"; then fail "$1 accepted: $2"; fi; }

new_repo() {
  rm -rf "$repo"; mkdir -p "$repo/.github"
  cp -R "$here" "$repo/.github/scripts"
  git -C "$repo" init -q
  for folder in Core Brain Acting; do
    mkdir -p "$repo/Sources/$folder" "$repo/Tests/${folder}Tests"
    printf '/// What it is for.\npublic enum Swoop%sModule {}\n' "$folder" > "$repo/Sources/$folder/Module.swift"
    echo "func testModule() {}" > "$repo/Tests/${folder}Tests/ModuleTests.swift"
  done
  printf '# rule folder\nsending Core\nuserInput Acting\n' > "$repo/.github/safety-rules.txt"
}
passed() { echo "Test Case '-[$1 $2]' passed (0.001 seconds)."; }
finish() { echo "	 Executed 3 tests, with 0 failures (0 unexpected) in 0.002 (0.004) seconds"; }
both() { passed CoreTests.PolicyTests testRule_sending_isBlockedOrAsks; passed CoreTests.PolicyTests testRule_sending_harmlessActionPasses; }

# test.sh
new_repo; { both; finish; } > "$SWIFT_OUTPUT"
must_pass test.sh "a clean run"
for line in 'throw XCTSkip("later")' '@Test(.enabled(if: false)) func a() {}' '@Test(.disabled("x")) func a() {}' \
  'func xtestSending() {}' 'func disabled_testSending() {}' 'func skipTestSending() {}' '// func testSending() {' '#if false'; do
  new_repo; echo "$line" >> "$repo/Tests/CoreTests/ModuleTests.swift"
  must_fail test.sh "$line"
done
new_repo; echo 'func makeTestSnapshot() {}; #if DEBUG' >> "$repo/Tests/CoreTests/ModuleTests.swift"
must_pass test.sh "a helper with Test in its name"
for line in "Test Case '-[A.B testC]' skipped (0.001 seconds)." "Executed 3 tests, with 1 test skipped and 0 failures" \
  "➜ Test sending() skipped." '➜ Test "Sending asks" skipped: "later"'; do
  { both; echo "$line"; finish; } > "$SWIFT_OUTPUT"
  must_fail test.sh "$line"
done
echo "Executed 0 tests, with 0 failures" > "$SWIFT_OUTPUT"; must_fail test.sh "a run without tests"
{ both; finish; } > "$SWIFT_OUTPUT"; SWIFT_STATUS=1; must_fail test.sh "failed tests"; SWIFT_STATUS=0

# build.sh
echo "Build complete!" > "$SWIFT_OUTPUT"; must_pass build.sh "a clean build"
echo "a.swift:1:1: warning: unused" > "$SWIFT_OUTPUT"; must_fail build.sh "a warning"

# safety-tests.sh
new_repo; must_pass safety-tests.sh "stubs only"
rm -r "$repo/Sources/Core"; must_fail safety-tests.sh "a missing source folder"
new_repo; rm -r "$repo/Tests/CoreTests"; must_fail safety-tests.sh "a missing test folder"
new_repo; rm "$repo/Sources/Core/Module.swift"; must_fail safety-tests.sh "an empty source folder"
new_repo; echo "# nothing" > "$repo/.github/safety-rules.txt"; must_fail safety-tests.sh "no rules"
new_repo; echo "sending" > "$repo/.github/safety-rules.txt"; must_fail safety-tests.sh "a rule without a folder"

written() { new_repo; echo "struct Policy {}" > "$repo/Sources/Core/Policy.swift"; mkdir -p "$repo/.build/test-logs"; }
logs() { for n in 1 2 3 4 5; do cat > "$repo/.build/test-logs/run-$n.log" <<< "$1"; done; }
written; rm -r "$repo/.build"; must_fail safety-tests.sh "no test logs"
written; logs "$(both)"; must_pass safety-tests.sh "both tests passed"
written; logs "$(both | head -n 1)"; must_fail safety-tests.sh "one test missing"
written; logs "$(both | sed 's/passed/failed/')"; must_fail safety-tests.sh "tests that failed"
written; logs "$(both | sed 's/CoreTests\./ActingTests./')"; must_fail safety-tests.sh "tests in the wrong folder"
written; logs "$(both)"; : > "$repo/.build/test-logs/run-4.log"; must_fail safety-tests.sh "a run without the tests"
written; logs ""; echo "// func testRule_sending_isBlockedOrAsks()" >> "$repo/Tests/CoreTests/ModuleTests.swift"
must_fail safety-tests.sh "a test that is only a comment"
written; rm "$repo/Sources/Core/Policy.swift"; echo "struct Policy {}" >> "$repo/Sources/Core/Module.swift"; logs ""
must_fail safety-tests.sh "code hidden in Module.swift"
written; logs ""; printf 'sending Core' > "$repo/.github/safety-rules.txt"
must_fail safety-tests.sh "a last line without a line break"

# coverage.sh
measured() { # $1 = folder, $2 = covered, $3 = count
  echo "{\"data\":[{\"files\":[{\"filename\":\"/x/Sources/$1/A.swift\",\"summary\":{\"lines\":{\"covered\":$2,\"count\":$3}}}]}]}"
}
json="$tmp/coverage.json"
new_repo; measured App 1 1 > "$json"; must_pass coverage.sh "stubs only" "$json"
written; must_fail coverage.sh "code with nothing measured" "$json"
measured Core 85 100 > "$json"; must_pass coverage.sh "85 percent" "$json"
measured Core 84 100 > "$json"; must_fail coverage.sh "84 percent" "$json"
rm -r "$repo/Sources/Brain"; measured Core 100 100 > "$json"; must_fail coverage.sh "a missing folder" "$json"

# lib.sh
. "$here/lib.sh"
{ for _ in {1..400}; do echo "error: $(printf 'x%.0s' {1..300})"; done; echo "THE-END"; } > "$tmp/long"
annotate Title "$tmp/long" > "$tmp/output"
grep -q "THE-END" "$tmp/output" || { echo "::error title=Pipeline self-test::the end of a long log was cut"; exit 1; }
[ "$(wc -l < "$tmp/output")" -eq 1 ] || { echo "::error title=Pipeline self-test::an annotation must be one line"; exit 1; }
if (matches x "$tmp/does-not-exist") > "$tmp/output" 2>&1; then fail "a grep that cannot read its file"; fi
grep -q "grep failed" "$tmp/output" || fail "a grep error was taken for no match"
echo "Pipeline self-test passed"
