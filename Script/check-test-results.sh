#!/bin/bash

# Refuses a UI test run that xcodebuild passed without running its tests.
#
#   Script/check-test-results.sh <result-bundle> [<class>/<test> ...]
#
# Prints how many tests of the bundle passed, failed and were skipped, and
# fails when none ran, when one failed, or when a test named on the command
# line did not run. Tests skipped beside others that ran are fine.

set -euo pipefail

BUNDLE=${1:?Usage: check-test-results.sh <result-bundle> [<class>/<test> ...]}
shift

TREE=$(mktemp)
trap 'rm -f "$TREE"' EXIT
xcrun xcresulttool get test-results tests --path "$BUNDLE" --compact >"$TREE" || {
    echo "[!] cannot read the test results in $BUNDLE"
    exit 1
}

python3 -I - "$TREE" "$@" <<'PYTHON'
import json
import sys


def cases(node):
    if node.get("nodeType") == "Test Case":
        yield node.get("nodeIdentifier", "").removesuffix("()"), node.get("result")
    for child in node.get("children", []):
        yield from cases(child)


with open(sys.argv[1]) as file:
    found = [case for node in json.load(file).get("testNodes", []) for case in cases(node)]

ran = {"Passed", "Failed", "Expected Failure"}
passed = sum(result in ("Passed", "Expected Failure") for _, result in found)
failed = sum(result == "Failed" for _, result in found)
skipped = sum(result == "Skipped" for _, result in found)
print(f"[*] tests: {passed} passed, {failed} failed, {skipped} skipped")

problems = []
if not passed + failed:
    problems.append("no test ran")
if failed:
    problems.append(f"{failed} failed")
executed = {name for name, result in found if result in ran}
problems += [f"{name} did not run" for name in sys.argv[2:] if name not in executed]
for problem in problems:
    print(f"[!] {problem}")
sys.exit(bool(problems))
PYTHON
