#!/bin/bash

# Check that a built macOS libghostty survives a host that changes the
# environment after ghostty_init (Patches/ghostty/0024, issue #131).

set -euo pipefail

cd "$(dirname "$0")/.."

if [ ! -f .root ]; then
    echo "[!] repository root not found. Run this script from a libghostty-spm checkout."
    exit 1
fi

LIBRARY=${1:-}
HEADER_DIR=${2:-}

if [ ! -f "$LIBRARY" ] || [ ! -f "$HEADER_DIR/ghostty.h" ]; then
    echo "Usage: $0 <macos libghostty.a> <directory of ghostty.h>"
    exit 1
fi

WORK_DIR=$(mktemp -d)
trap 'rm -rf "$WORK_DIR"' EXIT

cat >"$WORK_DIR/environ.c" <<'C'
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include "ghostty.h"

static void finalize_config(void) {
    ghostty_config_t config = ghostty_config_new();
    ghostty_config_finalize(config);
    ghostty_config_free(config);
}

int main(int argc, char **argv) {
    const char *mode = argv[1];
    char *arguments[] = {argv[0], NULL};

    // Finding TERM_PROGRAM would end the scan before the last entry.
    unsetenv("TERM_PROGRAM");
    setenv("SPM_PROBE", "1", 1);
    setenv("LANG", strcmp(mode, "invalid-lang") == 0 ? "xx_INVALID.UTF-8" : "en_US.UTF-8", 1);
    if (ghostty_init(1, arguments) != GHOSTTY_SUCCESS) return 2;

    if (strcmp(mode, "unsetenv") == 0) {
        unsetenv("SPM_PROBE");
    } else if (strcmp(mode, "setenv") == 0) {
        // Enough names to move the array, then blocks to overwrite the old one.
        char name[32];
        for (int i = 0; i < 400; i++) {
            snprintf(name, sizeof(name), "SPM_PROBE_%d", i);
            setenv(name, "1", 1);
        }
        for (size_t size = 64; size <= 4096; size += 16) {
            for (int i = 0; i < 8; i++) memset(malloc(size), 0x41, size);
        }
    }

    finalize_config();
    return 0;
}
C

xcrun clang -w -I"$HEADER_DIR" "$WORK_DIR/environ.c" "$LIBRARY" -o "$WORK_DIR/environ" \
    -lc++ \
    -framework AppKit -framework Carbon -framework CoreText -framework CoreVideo \
    -framework IOSurface -framework Metal -framework QuartzCore

for mode in unchanged invalid-lang unsetenv setenv; do
    if ! "$WORK_DIR/environ" "$mode" >"$WORK_DIR/output" 2>&1; then
        echo "[!] ghostty_config_finalize failed after: $mode"
        tail -n 20 "$WORK_DIR/output"
        exit 1
    fi
    echo "[*] environment $mode: ok"
done
