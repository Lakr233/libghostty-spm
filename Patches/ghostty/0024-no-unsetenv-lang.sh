#!/bin/bash

set -euo pipefail

SOURCE_DIR="${1:?Usage: $0 <ghostty-source-dir>}"

# =============================================================================
# Avoid unsetenv("LANG") when resetting an invalid locale
# =============================================================================
#
# In src/os/locale.zig, ensureLocale() retries setlocale(LC_ALL, "") after:
#
#   _ = setenv("LANG", "", 1);
#   _ = unsetenv("LANG");
#
# On Darwin, unsetenv("LANG") shifts `environ` down and writes NULL into the
# old tail slot without updating Zig's cached `std.os.environ.len`. Any later
# scan of `global.environ()` (such as Config.finalize() checking TERM_PROGRAM)
# then iterates into that trailing NULL entry and crashes with SIGSEGV
# (KERN_INVALID_ADDRESS at 0x0). See issue #131.
#
# Setting LANG="" alone clears LANG for setlocale(LC_ALL, "") without shrinking
# `environ`, matching upstream's own comment ("We don't need to do both of
# these things").
# =============================================================================

PYTHONPATH="$(cd "$(dirname "$0")/../../Script/support" && pwd)" python3 - "$SOURCE_DIR" <<'PY'
import sys

from anchored_edit import Source

source_dir = sys.argv[1]

src = Source(source_dir, "src/os/locale.zig")
src.replace(
    """            // We don't need to do both of these things but we do them
            // both to be sure that lang is either empty or unset completely.
            _ = setenv("LANG", "", 1);
            _ = unsetenv("LANG");
""",
    """            // libghostty-spm: avoid unsetenv("LANG") because Darwin shrinks
            // `environ` and writes NULL at the old tail without updating
            // Zig's cached `std.os.environ.len`, causing SIGSEGV in later
            // global.environ() scans (e.g. Config.finalize checking
            // TERM_PROGRAM; issue #131).
            _ = setenv("LANG", "", 1);
""",
)
src.save()
PY

echo "[+] avoided unsetenv(\"LANG\") in src/os/locale.zig"
