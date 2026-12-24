"""Writes the screenshots of UI test result bundles as plain image files.

    python3 -I Script/export-ui-screenshots.py <output-directory> <result-bundle>...

A file is named <bundle>_<test>_<nn>_<screenshot>, numbered in the order the
test took them. Recordings and other attachments are left out. A bundle that
cannot be read is reported and skipped; without screenshots nothing is
written, not even the directory.
"""

import json
import os
import re
import shutil
import subprocess
import sys
import tempfile

IMAGES = {".png", ".jpg", ".jpeg", ".heic"}


def plain(name):
    return re.sub(r"[^A-Za-z0-9.-]+", "-", name).strip("-.")[:80]


def export(bundle, output):
    name = plain(os.path.basename(bundle).removesuffix(".xcresult").removeprefix("libghostty-ui-"))
    count = 0
    with tempfile.TemporaryDirectory() as directory:
        command = ["xcrun", "xcresulttool", "export", "attachments", "--path", bundle, "--output-path", directory]
        subprocess.run(command, capture_output=True, check=True, timeout=60)
        with open(os.path.join(directory, "manifest.json")) as manifest:
            tests = json.load(manifest)
        for test in tests:
            case = plain(test["testIdentifier"].split("/")[-1].removesuffix("()"))
            shots = [a for a in test["attachments"] if os.path.splitext(a["exportedFileName"])[1].lower() in IMAGES]
            shots.sort(key=lambda shot: shot.get("timestamp", 0))
            for number, shot in enumerate(shots, 1):
                extension = os.path.splitext(shot["exportedFileName"])[1].lower()
                # XCTest puts _0_<UUID> after the name the test gave.
                title = os.path.splitext(shot.get("suggestedHumanReadableName", ""))[0]
                title = plain(re.sub(r"_\d+_[0-9A-Fa-f-]{36}$", "", title)) or "screenshot"
                os.makedirs(output, exist_ok=True)
                source = os.path.join(directory, os.path.basename(shot["exportedFileName"]))
                shutil.copyfile(source, os.path.join(output, f"{name}_{case}_{number:02}_{title}{extension}"))
                count += 1
    return count


output, bundles = sys.argv[1], sys.argv[2:]
for bundle in bundles:
    try:
        print(f"[*] {os.path.basename(bundle)}: {export(bundle, output)} screenshots")
    except (OSError, subprocess.SubprocessError, ValueError, KeyError) as error:
        print(f"[!] {os.path.basename(bundle)}: no screenshots, {type(error).__name__}")
