"""Prints when the failed tests of a result bundle ran, for `log show`.

    python3 -I Script/failed-test-windows.py <result-bundle>

One line per stretch of time, from 30 s before a failed test started to 10 s
after it ended, overlapping stretches merged: start, end and the test names,
separated by tabs. A test whose start the bundle does not record is left out.
"""

import datetime
import json
import math
import subprocess
import sys


def results(*arguments):
    command = ["xcrun", "xcresulttool", "get", "test-results", *arguments]
    command += ["--path", sys.argv[1], "--compact"]
    return json.loads(subprocess.run(command, capture_output=True, check=True, timeout=20).stdout)


def failed_cases(node):
    if node.get("nodeType") == "Test Case" and node.get("result") == "Failed":
        yield node
    for child in node.get("children", []):
        yield from failed_cases(child)


def start_times(activities):
    for activity in activities:
        if activity.get("title", "").startswith("Start Test at") and "startTime" in activity:
            yield activity["startTime"]
        yield from start_times(activity.get("childActivities", []))


def stamp(seconds):
    return datetime.datetime.fromtimestamp(seconds, datetime.timezone.utc).strftime("%Y-%m-%d %H:%M:%S+0000")


windows = []
for node in results("tests").get("testNodes", []):
    for case in failed_cases(node):
        try:
            runs = results("activities", "--test-id", case["nodeIdentifier"])["testRuns"]
            start = min(time for run in runs for time in start_times(run["activities"]))
        except (subprocess.SubprocessError, ValueError, KeyError):
            continue
        end = start + case.get("durationInSeconds", 0)
        windows.append((math.floor(start - 30), math.ceil(end + 10), case["nodeIdentifier"]))

merged = []
for start, end, name in sorted(windows):
    if merged and start <= merged[-1][1]:
        merged[-1][1] = max(merged[-1][1], end)
        merged[-1][2].append(name)
    else:
        merged.append([start, end, [name]])
for start, end, names in merged:
    print(stamp(start), stamp(end), " ".join(names), sep="\t")
