#!/bin/bash

set -euo pipefail

SOURCE_DIR="${1:?Usage: $0 <ghostty-source-dir>}"

# =============================================================================
# Read the process environment as it is, not as it was at ghostty_init
# =============================================================================
#
# global.zig keeps `environ[0..len]`, a slice of libc's array taken at the end
# of ghostty_init. In a library the host owns that array and changes it later:
#
#   unsetenv  shifts the entries down and writes NULL into the last slot,
#             inside the cached length;
#   setenv    of a new name reallocates the array, which leaves the slice
#             pointing at freed memory.
#
# The next scan then dereferences NULL or garbage. The first one is usually
# ghostty_config_finalize looking for TERM_PROGRAM (issue #131).
#
# On Darwin `environ()` and `environMap()` now take the slice on every call.
# The std.Io instance scans its copy lazily, possibly on another thread, so
# it gets one that nobody else can change. As with getenv, the host must not
# change the environment on one thread while Ghostty reads it on another.
#
# Script/test-environ.sh covers it.
# =============================================================================

PYTHONPATH="$(cd "$(dirname "$0")/../../Script/support" && pwd)" python3 - "$SOURCE_DIR" <<'PY'
import sys

from anchored_edit import Source

source_dir = sys.argv[1]

src = Source(source_dir, "src/global.zig")
src.replace(
    """    if (builtin.is_test) return std.testing.environ;

    return state.?.environ;
}
""",
    """    if (builtin.is_test) return std.testing.environ;

    // libghostty-spm: the host may have changed the environment since init.
    if (comptime builtin.target.os.tag.isDarwin()) {
        assert(state != null);
        return processEnviron();
    }

    return state.?.environ;
}

/// libghostty-spm: libc's environment as it is now. The slice is valid until
/// the next setenv or unsetenv, so use it right away and do not store it.
fn processEnviron() std.process.Environ {
    var len: usize = 0;
    while (std.c.environ[len]) |_| : (len += 1) {}
    return .{ .block = .{ .slice = std.c.environ[0..len :null] } };
}
""",
)
src.replace(
    "    return state.?.environ.createMap(state.?.alloc);\n",
    "    return environ().createMap(state.?.alloc);\n",
)
src.replace(
    "            state.?.io_impl.environ = .{ .process_environ = new_environ };\n",
    """            // libghostty-spm: the I/O implementation scans this lazily, so
            // give it a copy that a later setenv or unsetenv cannot change.
            // It lives as long as the process.
            state.?.io_impl.environ = .{ .process_environ = .{
                .block = new_environ.createPosixBlock(std.heap.c_allocator, .{}) catch .empty,
            } };
""",
)
src.save()
PY

echo "[+] environment is read live on Darwin"
