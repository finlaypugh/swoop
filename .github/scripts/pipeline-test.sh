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
echo "$*" >> "$SWIFT_CALLS"
case " $* " in
  *" --show-bin-path "*) echo "$SWIFT_BIN" ;;
  *) cat "$SWIFT_OUTPUT"; exit "${SWIFT_STATUS:-0}" ;;
esac
SWIFT
printf '#!/bin/sh\necho "$0 $*" >> "$SWIFT_CALLS"\n' > "$tmp/bin/codesign"
printf '#!/bin/sh\nexit "${PLUTIL_STATUS:-0}"\n' > "$tmp/bin/plutil"
chmod +x "$tmp/bin/"*
export PATH="$tmp/bin:$PATH" SWIFT_OUTPUT="$tmp/swift-output" SWIFT_STATUS=0 SWIFT_CALLS="$tmp/calls" SWIFT_BIN="$tmp/built"
repo="$tmp/repo"

fail() { cat "$tmp/output"; echo "::error title=Pipeline self-test::$1"; exit 1; }
run() { (cd "$repo" && bash ".github/scripts/$1" ${2:+"$2"} > "$tmp/output" 2>&1); }
must_pass() { run "$1" "${3:-}" || fail "$1 rejected: $2"; }
must_fail() { # $1 = script, $2 = case, $3 = its argument, $4 = words the output must hold
  if run "$1" "${3:-}"; then fail "$1 accepted: $2"; fi
  grep -qF -- "${4:-::error}" "$tmp/output" || fail "$1 failed for another reason: $2"
}

new_repo() {
  rm -rf "$repo"; mkdir -p "$repo/.github"
  cp -R "$here" "$repo/.github/scripts"
  cp -R "$here/../../scripts" "$repo/scripts"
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

all() { for folder in Core Brain Acting; do passed "${folder}Tests.ModuleTests" testModule; done; }

# test.sh
new_repo; { all; finish; } > "$SWIFT_OUTPUT"; : > "$SWIFT_CALLS"
must_pass test.sh "a clean run"
[ "$(grep -c '^test ' "$SWIFT_CALLS")" -eq 5 ] || fail "test.sh must run the tests five times"
for line in 'throw XCTSkip("later")' '@Test(.enabled(if: false)) func a() {}' '@Test(.disabled("x")) func a() {}' \
  'func xtestSending() {}' 'func disabled_testSending() {}' 'func skipTestSending() {}' '// func testSending() {' '#if false'; do
  new_repo; echo "$line" >> "$repo/Tests/CoreTests/ModuleTests.swift"
  must_fail test.sh "$line" "" "switched-off"
done
# Switched off in ways that only the comparison with the log can see.
for line in '/* func testSending() {} */' '#if NEVER\nfunc testSending() {}\n#endif' '#if !true\nfunc testSending() {}\n#endif' \
  'private func testSending() async throws {}' 'func testModule() {}'; do
  new_repo; printf '%b\n' "$line" >> "$repo/Tests/CoreTests/ModuleTests.swift"
  must_fail test.sh "$line" "" "is in the sources but did not run"
done
new_repo; echo 'func makeTestSnapshot() {}; func testHelper(of name: String) {}; #if DEBUG' >> "$repo/Tests/CoreTests/ModuleTests.swift"
must_pass test.sh "helpers with test in their name"
for line in '@Test func sending() {}' '@Test("Sending") func testSending() {}' 'import Testing' '@testable import struct Testing.Test'; do
  new_repo; echo "$line" >> "$repo/Tests/CoreTests/ModuleTests.swift"
  must_fail test.sh "$line" "" "switched-off"
done
# The same test name in another module does not count.
new_repo; echo 'func testSending() {}' >> "$repo/Tests/CoreTests/ModuleTests.swift"
{ all; passed BrainTests.ModuleTests testSending; finish; } > "$SWIFT_OUTPUT"
must_fail test.sh "a pass in another module" "" "CoreTests.testSending is in the sources but did not run"
{ all; finish; } > "$SWIFT_OUTPUT"
new_repo
for line in "Test Case '-[A.B testC]' skipped (0.001 seconds)." "Executed 3 tests, with 1 test skipped and 0 failures" \
  "➜ Test sending() skipped." '➜ Test "Sending asks" skipped: "later"'; do
  { all; echo "$line"; finish; } > "$SWIFT_OUTPUT"
  must_fail test.sh "$line" "" "Tests were skipped"
done
{ all; echo "Executed 0 tests, with 0 failures"; } > "$SWIFT_OUTPUT"; must_fail test.sh "a run without tests" "" "No tests ran"
{ all; finish; } > "$SWIFT_OUTPUT"; SWIFT_STATUS=1; must_fail test.sh "failed tests" "" "Tests failed"; SWIFT_STATUS=0

# build.sh
strict="-Xswiftc -warnings-as-errors"
echo "Build complete!" > "$SWIFT_OUTPUT"; : > "$SWIFT_CALLS"; must_pass build.sh "a clean build"
grep -q "^build --build-tests .*$strict" "$SWIFT_CALLS" || fail "build.sh must treat warnings as errors"
SWIFT_STATUS=1; must_fail build.sh "a failed build without a warning" "" "Build failed"; SWIFT_STATUS=0
echo "a.swift:1:1: warning: unused" > "$SWIFT_OUTPUT"; must_fail build.sh "a warning" "" "Build has warnings"

# smoke.sh
app() { mkdir -p "$SWIFT_BIN"; printf '#!/bin/sh\n[ "$1" = --self-test ] || exit 9\n%s\n' "$1" > "$SWIFT_BIN/Swoop"; chmod +x "$SWIFT_BIN/Swoop"; }
new_repo; echo "Build complete!" > "$SWIFT_OUTPUT"; : > "$SWIFT_CALLS"
app 'echo "SWOOP SELF-TEST OK"'; must_pass smoke.sh "a good app"
grep -q "^build -c release $strict" "$SWIFT_CALLS" || fail "smoke.sh must treat release warnings as errors"
grep -q "codesign --verify" "$SWIFT_CALLS" || fail "package.sh must verify the signature"
app 'echo "SWOOP SELF-TEST OK"; exit 1'; must_fail smoke.sh "a self-test that fails" "" "Self-test failed"
app 'echo "all fine"'; must_fail smoke.sh "a missing OK line" "" "no OK line"
app 'echo "NOT SWOOP SELF-TEST OK"'; must_fail smoke.sh "an OK line that is part of another" "" "no OK line"
app 'echo "SWOOP SELF-TEST OK"'
export PLUTIL_STATUS=1; if run smoke.sh; then fail "smoke.sh accepted a broken Info.plist"; fi; export PLUTIL_STATUS=0
echo "a.swift:1:1: warning: unused" > "$SWIFT_OUTPUT"; must_fail smoke.sh "a release warning" "" "Release build has warnings"
echo "Build complete!" > "$SWIFT_OUTPUT"; SWIFT_STATUS=1; must_fail smoke.sh "a failed release build" "" "Packaging failed"; SWIFT_STATUS=0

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
written; logs "$(both | head -n 1)"; must_fail safety-tests.sh "no test for a harmless action" "" harmlessActionPasses
written; logs "$(both | tail -n 1)"; must_fail safety-tests.sh "no test for blocking or asking" "" isBlockedOrAsks
new_repo; echo "struct Policy {}" > "$tmp/Linked.swift"; ln -s "$tmp/Linked.swift" "$repo/Sources/Core/Policy.swift"
mkdir -p "$repo/.build/test-logs"; logs ""; must_fail safety-tests.sh "code behind a link" "" "did not pass"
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
written; must_fail coverage.sh "code with nothing measured" "$json" "no lines were measured"
measured Core 85 100 > "$json"; must_pass coverage.sh "85 percent" "$json"
measured Core 84 100 > "$json"; must_fail coverage.sh "84 percent" "$json" "needs 85%"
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
