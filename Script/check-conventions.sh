#!/bin/zsh

set -euo pipefail

cd "$(dirname "$0")/.."

if [ ! -f .root ]; then
    echo "[-] repository root not found. Run this script from a libghostty-spm checkout."
    exit 1
fi

python3 - <<'PY'
import os
import re
import sys
from pathlib import Path

ROOT = Path.cwd()
errors = []

def fail(msg):
    errors.append(msg)

# 1. Manifest sync: Package.swift, Package.local.swift, Package.swift.template
def normalize_manifest(text):
    text = re.sub(r'^\s*///?.*$', '', text, flags=re.MULTILINE)
    text = re.sub(r'\.binaryTarget\s*\([^)]*\)', '.binaryTarget(<STRIPPED>)', text, flags=re.DOTALL)
    # Ignore trailing comma differences between manifests.
    text = re.sub(r',(\s*[\)\]])', r'\1', text)
    return "\n".join(line.rstrip() for line in text.splitlines() if line.strip())

pkg = (ROOT / "Package.swift").read_text()
pkg_local = (ROOT / "Package.local.swift").read_text()
pkg_tmpl = (ROOT / "Package.swift.template").read_text()

if normalize_manifest(pkg) != normalize_manifest(pkg_local):
    fail("Manifest drift: Package.swift and Package.local.swift differ outside .binaryTarget")
if normalize_manifest(pkg) != normalize_manifest(pkg_tmpl):
    fail("Manifest drift: Package.swift and Package.swift.template differ outside .binaryTarget")

bin_block = re.search(r'\.binaryTarget\s*\(([^)]*)\)', pkg, flags=re.DOTALL)
url_m = re.search(r'url:\s*"([^"]+)"', bin_block.group(1)) if bin_block else None
chk_m = re.search(r'checksum:\s*"([^"]+)"', bin_block.group(1)) if bin_block else None
if not (url_m and chk_m):
    fail("Package.swift missing remote binaryTarget url or checksum")
else:
    rendered = pkg_tmpl.replace("__DOWNLOAD_URL__", url_m.group(1)).replace("__CHECKSUM__", chk_m.group(1))
    if rendered != pkg:
        fail("Package.swift does not match Package.swift.template rendered with its binaryTarget url/checksum")

# 2. No .xcstrings in SPM Sources/ or Package manifests
xcstrings_in_sources = list((ROOT / "Sources").rglob("*.xcstrings"))
if xcstrings_in_sources:
    fail(f".xcstrings forbidden inside Sources/: {[str(p.relative_to(ROOT)) for p in xcstrings_in_sources]}")
for name in ("Package.swift", "Package.local.swift", "Package.swift.template"):
    if ".xcstrings" in (ROOT / name).read_text():
        fail(f".xcstrings referenced in {name}")

# 3. Swift platform guard conventions across Sources/ and Tests/
swift_files = sorted(list((ROOT / "Sources").rglob("*.swift")) + list((ROOT / "Tests").rglob("*.swift")))
for path in swift_files:
    rel = str(path.relative_to(ROOT))
    if rel.startswith("Sources/GhosttyTheme/Themes/"):
        continue
    lines = path.read_text().splitlines()
    stack = []
    for idx, raw in enumerate(lines, 1):
        s = raw.strip()
        if re.match(r'^#elif\b', s):
            fail(f"{rel}:{idx}: use #elseif, never C #elif")
            continue
        if re.match(r'^#if\b', s):
            if stack:
                stack[-1]["has_body"] = True
            cond = s[3:].strip()
            # AppKit must never lead without UIKit mentioned first (either !canImport(UIKit) or canImport(UIKit) ||).
            if re.search(r'\bcanImport\s*\(\s*AppKit\s*\)', cond) and not re.search(r'canImport\s*\(\s*UIKit\s*\)', cond):
                fail(f"{rel}:{idx}: #if canImport(AppKit) must check canImport(UIKit) first (Mac Catalyst imports both)")
            in_uikit = any("canImport(UIKit)" in f["cond"] and "!canImport(UIKit)" not in f["cond"] for f in stack)
            if (re.search(r'\btargetEnvironment\s*\(', cond) or re.search(r'\bos\s*\(\s*visionOS\s*\)', cond)) and not in_uikit:
                if rel.startswith("Sources/"):
                    fail(f"{rel}:{idx}: '{s}' must be nested inside #if canImport(UIKit)")
            stack.append({"cond": cond, "is_ci": "canImport(" in cond, "has_body": False, "line": idx, "in_else": False})
        elif re.match(r'^#elseif\b', s):
            if stack:
                top = stack[-1]
                if not top["has_body"] and rel.startswith("Sources/"):
                    fail(f"{rel}:{top['line']}: empty conditional branch before #elseif on line {idx}")
                top["cond"] = s[7:].strip()
                top["has_body"] = False
                top["line"] = idx
        elif re.match(r'^#else\b', s):
            if stack:
                top = stack[-1]
                if not top["has_body"] and rel.startswith("Sources/"):
                    fail(f"{rel}:{top['line']}: empty conditional branch before #else on line {idx}")
                if top["is_ci"] and rel != "Sources/GhosttyTerminal/Platform/PlatformSupport.swift":
                    fail(f"{rel}:{idx}: #else on canImport chain forbidden outside PlatformSupport.swift (use #elseif canImport(...) or drop empty fallback)")
                top["has_body"] = False
                top["line"] = idx
                top["in_else"] = True
        elif re.match(r'^#endif\b', s):
            if stack:
                top = stack.pop()
                if not top["has_body"] and rel.startswith("Sources/"):
                    fail(f"{rel}:{top['line']}: empty conditional branch before #endif on line {idx}")
        else:
            if s and not s.startswith("//"):
                if stack:
                    stack[-1]["has_body"] = True
                    if re.match(r'^#error\b', s) and stack[-1]["is_ci"] and stack[-1]["in_else"]:
                        if rel != "Sources/GhosttyTerminal/Platform/PlatformSupport.swift":
                            fail(f"{rel}:{idx}: #else/#error on canImport chain only allowed in PlatformSupport.swift")

# 4. UIKit & Surface safety invariants
uikit_dir = ROOT / "Sources/GhosttyTerminal/Platform/UIKit"
uikit_text_all = ""
for p in sorted(uikit_dir.rglob("*.swift")):
    rel = str(p.relative_to(ROOT))
    txt = p.read_text()
    uikit_text_all += "\n" + txt
    for idx, line in enumerate(txt.splitlines(), 1):
        code = line.split("//", 1)[0]
        if re.search(r'\bsuper\.presses(Began|Ended|Cancelled|Changed)\b', code):
            fail(f"{rel}:{idx}: never call super.presses* in UITerminalView (causes iPadOS 26 SwiftUI responder recursion)")
        if re.search(r'\bNSCursor\b', code):
            fail(f"{rel}:{idx}: NSCursor forbidden in Platform/UIKit")
        if re.search(r'\bsetContentOffset\s*\([^)]*animated:\s*true', code):
            fail(f"{rel}:{idx}: setContentOffset(animated: true) forbidden in Platform/UIKit")
        if re.search(r'(extension|class)\s+UITerminalView\s*:\s*[^{]*\bUIScrollViewDelegate\b', code):
            fail(f"{rel}:{idx}: UITerminalView must not conform to UIScrollViewDelegate directly")

if not re.search(r'(override\s+(open|public)|(open|public)\s+override)\s+func\s+paste\s*\(', uikit_text_all):
    fail("UITerminalView must override paste(_:) to route through paste_from_clipboard")
if re.search(r'\bsuper\.paste\s*\(', uikit_text_all):
    fail("UITerminalView must not call super.paste(_:)")

for p in sorted((ROOT / "Sources/GhosttyTerminal/Platform").rglob("*Drop*.swift")):
    rel = str(p.relative_to(ROOT))
    for idx, line in enumerate(p.read_text().splitlines(), 1):
        code = line.split("//", 1)[0]
        if re.search(r'\.paste\s*\(\s*text:', code):
            fail(f"{rel}:{idx}: drop handler must use pasteWithProtection(text:), not unprotected paste(text:)")

surface_txt = (ROOT / "Sources/GhosttyTerminal/Surface/TerminalSurface.swift").read_text()
m_sr = re.search(r'func\s+selectionRegion\s*\(\s*\)[^{]*\{(.*?)\n    \}', surface_txt, flags=re.DOTALL)
if m_sr and "ghostty_surface_read_selection" in m_sr.group(1):
    fail("selectionRegion() must use ghostty_surface_selection_viewport, not ghostty_surface_read_selection")

# 5. Example app sandbox & UI test invariants
for pbx in sorted((ROOT / "Example").rglob("project.pbxproj")):
    txt = pbx.read_text()
    if "ENABLE_APP_SANDBOX = NO" in txt:
        fail(f"{pbx.relative_to(ROOT)}: ENABLE_APP_SANDBOX must remain YES")
    if "ENABLE_APP_SANDBOX = YES" not in txt:
        fail(f"{pbx.relative_to(ROOT)}: missing ENABLE_APP_SANDBOX = YES")

for ent in sorted((ROOT / "Example").rglob("*.entitlements")):
    txt = ent.read_text()
    if not re.search(r'<key>com\.apple\.security\.app-sandbox</key>\s*<true\s*/>', txt):
        fail(f"{ent.relative_to(ROOT)}: com.apple.security.app-sandbox must be true")

for p in sorted((ROOT / "Example").rglob("*.swift")):
    rel = str(p.relative_to(ROOT))
    if "UITests" in rel:
        continue
    for idx, line in enumerate(p.read_text().splitlines(), 1):
        code = line.split("//", 1)[0]
        if re.search(r'\b(Process\(|NSTask|posix_spawn|fork\(|execv|system\(|GHOSTTY_SURFACE_IO_BACKEND_EXEC)\b', code):
            fail(f"{rel}:{idx}: subprocess/exec API forbidden in sandboxed Example apps")
        if re.search(r'backend:\s*\.exec\b', code):
            fail(f"{rel}:{idx}: Example apps must use .inMemory backend, never .exec")

for p in sorted((ROOT / "Example").glob("*UITest*/**/*.swift")):
    code = "\n".join(line.split("//", 1)[0] for line in p.read_text().splitlines())
    for m in re.finditer(r'\bXCTNSPredicateExpectation\b|\bexpectation\(\s*for:', code):
        line = code.count("\n", 0, m.start()) + 1
        fail(f"{p.relative_to(ROOT)}:{line}: use waitFor(_:timeout:read:until:); a predicate expectation drops the query its deadline interrupts")
    for line, text in enumerate(code.splitlines(), 1):
        if ".snapshot()" in text and '"terminal.focus"' not in text:
            fail(f"{p.relative_to(ROOT)}:{line}: read value, not snapshot(), which cuts a value off after 512 characters")

def blank(m):
    return re.sub(r'[^\n]', ' ', m.group(0))

mobile_ui_tests = ROOT / "Example/MobileGhosttyAppUITests/MobileGhosttyAppUITests.swift"
if mobile_ui_tests.exists():
    code = "\n".join(line.split("//", 1)[0] for line in mobile_ui_tests.read_text().splitlines())
    # Mac Catalyst has no SpringBoard to wait for.
    code = re.sub(r'#if targetEnvironment\(macCatalyst\)(?:(?!#if|#else|#endif).|#if(?:(?!#endif).)*#endif)*', blank, code, flags=re.DOTALL)
    for m in list(re.finditer(r'\bmakeDrag\s*\{', code)):
        end, depth = m.end(), 1
        while depth and end < len(code):
            depth += {"{": 1, "}": -1}.get(code[end], 0)
            end += 1
        code = code[:m.start()] + re.sub(r'[^\n]', ' ', code[m.start():end]) + code[end:]
    for m in re.finditer(r'\bthenDragTo:|\.(?:swipe(?:Up|Down|Left|Right)|pinch|rotate)\(', code):
        line = code.count("\n", 0, m.start()) + 1
        fail(f"{mobile_ui_tests.relative_to(ROOT)}:{line}: make drags and pinches in makeDrag {{ }}, which waits for SpringBoard")

mac_ui_tests = ROOT / "Example/GhosttyTerminalAppUITests"
if mac_ui_tests.exists():
    for p in sorted(mac_ui_tests.rglob("*.swift")):
        rel = str(p.relative_to(ROOT))
        for idx, line in enumerate(p.read_text().splitlines(), 1):
            code = line.split("//", 1)[0]
            if re.search(r'press\s*\(\s*forDuration:.*thenDragTo:', code):
                fail(f"{rel}:{idx}: use click(forDuration:thenDragTo:) on macOS, not press(forDuration:thenDragTo:)")
            if re.search(r'\.isHittable\s*==\s*false', code):
                fail(f"{rel}:{idx}: check NSRunningApplication.isHidden instead of isHittable == false")

sim_script = (ROOT / "Script/test-ui-simulator.sh").read_text()
hw_block = re.search(r'HARDWARE_KEY_TESTS=\((.*?)\)', sim_script, flags=re.DOTALL)
hw_tests = set(re.findall(r'\b(test[A-Za-z0-9_]+)\b', hw_block.group(1))) if hw_block else set()
hw_tests.add("testTerminalUserOperations")  # its Cmd+- comes after every test that taps the software keys
mob_ui_test = ROOT / "Example/MobileGhosttyAppUITests/MobileGhosttyAppUITests.swift"
if mob_ui_test.exists():
    lines = mob_ui_test.read_text().splitlines()
    in_catalyst = False
    depth = 0
    cur_test = None
    cur_brace = 0
    for idx, raw in enumerate(lines, 1):
        s = raw.strip()
        if s.startswith("#if targetEnvironment(macCatalyst)"):
            in_catalyst = True
            depth = 1
        elif in_catalyst and s.startswith("#if "):
            depth += 1
        elif in_catalyst and s.startswith("#else") and depth == 1:
            in_catalyst = False
        elif in_catalyst and s.startswith("#endif"):
            depth -= 1
            if depth == 0:
                in_catalyst = False
        code = raw.split("//", 1)[0]
        if in_catalyst and re.search(r'press\s*\(\s*forDuration:.*thenDragTo:', code):
            fail(f"Example/MobileGhosttyAppUITests/MobileGhosttyAppUITests.swift:{idx}: use click(forDuration:thenDragTo:) on Mac Catalyst")
        if not in_catalyst:
            m_fn = re.search(r'\bfunc\s+(test[A-Za-z0-9_]+)\s*\(', code)
            if m_fn:
                cur_test = m_fn.group(1)
                cur_brace = 0
            if cur_test:
                cur_brace += code.count("{") - code.count("}")
                if "typeKey(" in code and cur_test not in hw_tests:
                    fail(f"MobileGhosttyAppUITests.{cur_test} calls typeKey() on iOS but is missing from HARDWARE_KEY_TESTS in Script/test-ui-simulator.sh")
                if cur_brace <= 0 and "}" in code:
                    cur_test = None

# 6. Patch, Zig version, Ghostty.ref, and shell script hygiene
ghostty_ref = (ROOT / "Ghostty.ref").read_text().strip()
if not re.fullmatch(r'[0-9a-f]{40}', ghostty_ref):
    fail(f"Ghostty.ref must be a 40-char lowercase hex SHA, got: {ghostty_ref!r}")

patch_nums = set()
for p in sorted((ROOT / "Patches/ghostty").iterdir()):
    if p.name == "README.md":
        continue
    m = re.match(r'^([0-9]{4})-.*\.(patch|sh)$', p.name)
    if not m:
        fail(f"Patches/ghostty/{p.name}: must match NNNN-*.(patch|sh)")
        continue
    if m.group(1) in patch_nums:
        fail(f"Patches/ghostty/{p.name}: duplicate patch number {m.group(1)}")
    patch_nums.add(m.group(1))
    if p.suffix == ".sh" and not os.access(p, os.X_OK):
        fail(f"Patches/ghostty/{p.name}: must be executable")
    if p.suffix == ".patch" and not re.search(r'^index [0-9a-f]+\.\.[0-9a-f]+', p.read_text(), flags=re.MULTILINE):
        fail(f"Patches/ghostty/{p.name}: must be cut with `git diff` (missing index lines)")

zig_patches_dir = ROOT / "Patches/zig"
if zig_patches_dir.exists():
    for p in sorted(zig_patches_dir.iterdir()):
        if p.name == "README.md":
            continue
        if not re.fullmatch(r'[0-9]+\.[0-9]+\.[0-9]+-ios-visionos-std\.patch', p.name):
            fail(f"Patches/zig/{p.name}: must match X.Y.Z-ios-visionos-std.patch")

def extract_zig_version(wf_path):
    txt = (ROOT / wf_path).read_text()
    m = re.search(r'mlugg/setup-zig@[^\n]+\n\s+with:\n\s+version:\s*([^\s]+)', txt)
    return m.group(1) if m else None

zv_build = extract_zig_version(".github/workflows/build.yml")
zv_src = extract_zig_version(".github/workflows/source-build.yml")
if not zv_build or zv_build != zv_src:
    fail(f"Zig version mismatch between build.yml ({zv_build}) and source-build.yml ({zv_src})")

for sh in [ROOT / "build.sh"] + sorted((ROOT / "Script").glob("*.sh")):
    txt = sh.read_text()
    rel = str(sh.relative_to(ROOT))
    if "set -euo pipefail" not in txt:
        fail(f"{rel}: missing `set -euo pipefail`")
    if re.search(r'\\033\[|\\x1b\[|\\e\[|\btput\s+(setaf|sgr0)\b', txt):
        fail(f"{rel}: ANSI color output forbidden in shell scripts")

for sh in sorted((ROOT / "Patches/ghostty").glob("*.sh")):
    if "set -euo pipefail" not in sh.read_text():
        fail(f"Patches/ghostty/{sh.name}: missing `set -euo pipefail`")

claude_md = ROOT / "CLAUDE.md"
if not (claude_md.is_symlink() and os.readlink(claude_md) == "AGENTS.md"):
    fail("CLAUDE.md must be a symlink to AGENTS.md")

if errors:
    for e in errors:
        print(f"[-] {e}")
    sys.exit(1)

print("[+] all repository conventions verified (manifests, platform guards, UIKit/AppKit/Example invariants, patches, scripts)")
PY
