# CLAUDE.md

This file provides guidance to Claude Code (claude.ai/code) when working with code in this repository.

## Project Overview

SPM package wrapping Ghostty terminal emulator C library for Apple platforms (macOS 13+, iOS 15+, Mac Catalyst 15+, visionOS 1+). Swift tools 6.2, Swift 6 language mode, with the upcoming features `NonisolatedNonsendingByDefault`, `InferIsolatedConformances`, `MemberImportVisibility` and `ExistentialAny` on every target (the `swiftSettings` list, kept identical in all three manifests — see Manifest Sync). `MemberImportVisibility` means a file imports every module whose members it uses (`Combine` for `@Published`, `CoreGraphics` for `CGRect`), not just whatever a sibling file pulled in. Four library products:

- **GhosttyKit** — minimal re-export of the libghostty C API (`@_exported import libghostty`)
- **GhosttyTerminal** — Swift wrapper: native views, SwiftUI integration, input handling, display link, host-managed I/O
- **GhosttyTheme** — 485 terminal color themes from iTerm2-Color-Schemes (MIT License, depends on GhosttyTerminal)
- **ShellCraftKit** — sandboxed shell emulation framework (depends on GhosttyTerminal)

Binary target: pre-built `libghostty` XCFramework. Dependency: DisplayLink ^3.0.1.

## No GPL Files (hard rule — review every PR for it)

This package is MIT and its resource bundle (`GhosttyKit_GhosttyTerminal.bundle`)
lands inside every host app, so a GPL file here is a GPL redistribution
obligation for every downstream. **Nothing GPL-licensed may enter the
repository, in any form** — not as a resource, not as a string literal, not
"just for the exec backend".

The concrete thing this rule keeps out is upstream Ghostty's bash and zsh
shell integration (`bash/ghostty.bash`, `zsh/.zshenv`,
`zsh/ghostty-integration`). Those three files derive from Kitty and carry a
GPLv3 header. PR #40 was refused for exactly that; two days later PR #43,
titled as a clipboard change, brought the same files back under
`Resources/Ghostty/shell-integration` in its second summary bullet and was
merged unread. Every package release from 1.4.0 through 1.5.0 shipped them;
those tags and releases were withdrawn after 1.5.0.

What the bundle holds today, and all it may hold:

- `Resources/Ghostty/shell-integration/bash/ghostty.bash` and
  `zsh/.zshenv` + `zsh/ghostty-integration` — **our own MIT rewrite**, not
  upstream's. They speak the same environment contract as libghostty's
  `termio/shell_integration.zig` (bash: `--posix` + `ENV`,
  `GHOSTTY_BASH_INJECT` / `_RCFILE` / `_ENV` / `_UNEXPORT_HISTFILE`; zsh:
  `ZDOTDIR` + `GHOSTTY_ZSH_ZDOTDIR`) and emit OSC 133 A/B/C/D, OSC 7, OSC 2
  (feature `title`) and DECSCUSR (feature `cursor`). Other
  `GHOSTTY_SHELL_FEATURES` entries are ignored. bash and zsh only — no fish,
  elvish or nushell; upstream's copies of those are MIT but were dropped so
  the bundle is exactly what we maintain. macOS's `/bin/bash` 3.2 ignores
  `ENV` under `--posix`, so injection needs bash 4+ there; a 3.2 user
  sources `ghostty.bash` from `.bashrc` instead.
- `bash/bash-preexec.sh` — vendored from rcaloras/bash-preexec, MIT, with
  `LICENSE-bash-preexec.md` next to it.
- `Resources/terminfo/` — the `xterm-ghostty` entry compiled from Ghostty's
  `src/terminfo/ghostty.zig` (MIT; audited 2026-09-01 against ncurses'
  `terminfo.src`, which publishes the same entry under its MIT-style
  notice).

`Script/check-licenses.sh` enforces it: it greps every tracked file for GPL
license text and requires `shell-integration/` to hold exactly the five
files above. pr.yml and release.yml run it, and
`GhosttyRuntimeResourcesTests` asserts the same on the built bundle. When
reviewing a PR, read the manifest diff and the full file list, not the title
— run the script on the branch. When bumping Ghostty, never "refresh" the
integration from upstream; re-read the upstream `shell_integration.zig`
contract and adjust our scripts if it changed.

The rule covers the binary too, and LGPL with it. Upstream links its
bundled GNU libintl (LGPL-2.1+) into every Darwin build, and libghostty.a
carried it through 2.2.2026101501 (issue #88); statically linked, it puts a
relinking obligation on every host app. `Script/build-ghostty.sh` passes
`-Di18n=false` (every gettext call is comptime-gated, `src/os/i18n.zig`;
the package ships no message catalogs, so those calls only ever returned
their msgid) and `Patches/ghostty/0021-no-libintl.sh` makes upstream's link
follow that option. The one libintl job that reached users — converting
Apple's preferred languages into gettext names for `LANGUAGE`, which an
exec-backend shell inherits, on macOS and on jailbroken iOS alike — is
ours in Swift: `TerminalLocaleEnvironment` (`Configuration/`) sets `LANG`
and `LANGUAGE` before `ghostty_init` the way upstream's `setLangFromCocoa`
did, so Ghostty finds `LANG` set and skips its own export, and
`TerminalLocaleName` converts each tag. It reproduces libintl's
`_libintl_locale_name_canonicalize` byte for byte (verified against the
last libintl we linked on 249,952 tags, every expectation in
`TerminalLocaleNameTests` read off it); its tables are Apple's legacy
language names, the seven-byte script tags and the script modifiers. A
host that calls `ghostty_init` through GhosttyKit alone gets the raw
BCP-47 tags in `LANGUAGE`. `check-licenses.sh` only sees the
tree, so the archive is checked separately: `Script/verify-xcframework.sh`
refuses any slice that defines a `libintl_` symbol, and source-build.yml
does the same per slice. When bumping Ghostty, check `SharedDeps.zig` for a
new bundled C dependency and its license before the first release on it.

## Build & Test Commands

```bash
# Build the SPM package
swift build

# Run tests
swift test

# Multi-destination build verification (macOS, iOS, iOS Simulator, Mac Catalyst,
# and visionOS + visionOS Simulator when the host Xcode has the xros SDK)
./Script/test.sh

# Build full XCFramework from Ghostty source (requires zig)
./build.sh
./build.sh --platforms macos,ios --source /path/to/ghostty --skip-tests

# On a Mac with Xcode 27, install the Metal toolchain component first:
#   xcodebuild -downloadComponent MetalToolchain
# (an SDK overlay script under Script/support/ was for Zig 0.15.2; 0.16
# links its build runner against that SDK unaided, so it was removed)

# Generate Package.swift from Package.swift.template (release.yml runs this)
./Script/build-manifest.sh <xcframework_zip> <download_url>

# Regenerate GhosttyTheme Swift files from iTerm2-Color-Schemes
./Script/generate-themes.sh

# Compile Localization/Localizable.xcstrings into the shipped .lproj tables
# (--check: fail when they are stale; pr.yml runs it)
./Script/generate-localizations.sh

# Refuse GPL license text anywhere in the tree (pr.yml and release.yml run it)
./Script/check-licenses.sh

# Stage / check the notices each XCFramework slice carries in Headers/Licenses
# (build-ghostty.sh stages before compiling and verifies after; pr.yml runs
# the test against a sparse checkout of the pinned Ghostty)
./Script/stage-source-notices.sh <ghostty_source> <destination>
./Script/test-source-notices.sh <pinned_ghostty_checkout>
```

`Headers/Licenses/` holds Ghostty's LICENSE, ours, a `manifest.json`
(origin, commit, tree, hashes) and `ghostty/source.patch`, the patch stack
as applied to the pinned commit. The wrapper is recorded by commit only:
its checkout is where CI's Zig cache (`.zig-cache/`) and a developer's
stray files live, and an earlier draft that diffed it failed every slice
and would have published those files. `SOURCE_NOTICES_STRICT` (1 on GitHub
Actions, 0 elsewhere) decides whether a component must name a public GitHub
origin and a commit; a local build from a mirror or a tarball records
`null`. The notices do not cover the dependencies Ghostty bundles
(`SharedDeps.zig`). `merge-xcframework.sh` and `verify-xcframework.sh`
refuse an archive whose slices lack them or disagree, so they apply to
assets built from here on — not to the ones already published.

## Architecture

```
GhosttyKit (C API re-export)
  └─ libghostty.a (Zig → static lib) + ghostty.h

GhosttyTerminal (Swift wrapper, ~70 files)
  ├─ Configuration/    Config structs, themes, color schemes, ghostty.conf rendering, GhosttyRuntimeResources, TerminalLocaleEnvironment
  ├─ Controller/       TerminalController — app lifecycle, config, surface creation, C callbacks
  ├─ Debug/            TerminalDebugLog — category-gated logging to a host-settable sink
  ├─ InMemory/         Sandbox-safe I/O backend (no PTY), TerminalSessionBackend, C callback bridge
  ├─ Metrics/          Grid size, viewport dimensions, input/scroll modifiers
  ├─ Platform/AppKit/  macOS NSView: key events, NSTextInputClient IME, drop, CAMetalLayer, public input
  ├─ Platform/Shared/  Pasteboard reading, file staging, shell escaping, key tables, IME state, foreground pid
  ├─ Platform/UIKit/   iOS UIView: UITextInput, keyboard, touch/gesture, drop, pinch zoom, IME, input accessory bar
  ├─ Resources/        Our MIT bash/zsh shell integration + Ghostty terminfo (exec backend; see "No GPL Files"), Localization/<lang>.lproj string tables
  ├─ State/            ObservableObject TerminalViewState (SwiftUI state container)
  ├─ Surface/          TerminalSurface, coordinator + display link, SwiftUI TerminalSurfaceView, delegates, TerminalKey/TerminalKeyPress
  └─ View/             TerminalView typealias + platform representables

GhosttyTheme (485 terminal color themes)
  ├─ GhosttyThemeDefinition     — theme data model (name, colors, palette)
  ├─ GhosttyThemeCatalog        — static catalog, search, lookup by name
  ├─ +TerminalConfiguration     — bridge to TerminalConfiguration/TerminalTheme, isDark helper
  └─ Themes/                    — auto-generated Swift files (Themes_A-Z, Themes_Symbols, ThemeCatalog_Generated) from iTerm2-Color-Schemes

ShellCraftKit (6 files)
  ├─ Definition/       ShellDefinition + ShellCommandBuilder, ShellCommand struct, defaultSandboxShell
  └─ Session/          ShellSession + Bridge + Engine
```

Key types: `TerminalViewState` (ObservableObject, SwiftUI entry point), `TerminalSurfaceView` (SwiftUI view), `TerminalView` (platform typealias: UITerminalView / AppTerminalView), `TerminalController`, `TerminalSurfaceOptions` / `TerminalSessionBackend`, `InMemoryTerminalSession`, `TerminalKey` / `TerminalKeyPress` (key path for hosts), `TerminalPasteboardContent` / `TerminalFileStaging` (clipboard and drop payloads), `GhosttyThemeDefinition`, `GhosttyThemeCatalog`.

### Platform Branching

**The order is the rule: `canImport(UIKit)` is always asked first.** Mac
Catalyst imports UIKit *and* AppKit, so a chain that leads with AppKit sends
Catalyst down the AppKit branch. Write guards in exactly these shapes:

```swift
// Both platforms have code.
#if canImport(UIKit)
    ...
#elseif canImport(AppKit)
    ...
#endif

// UIKit only, with a Catalyst exclusion. `targetEnvironment(...)` is never
// the head of a chain — Catalyst is a UIKit platform, so it is only ever a
// nested check inside the UIKit branch.
#if canImport(UIKit)
    #if !targetEnvironment(macCatalyst)
        ...
    #endif
#endif

// AppKit only. When the UIKit branch would be empty, invert instead of
// leaving it there.
#if !canImport(UIKit) && canImport(AppKit)
    ...
#endif

// visionOS is a UIKit platform with a few APIs missing (`UIScreen`,
// `inputAccessoryView`, `UIImpactFeedbackGenerator`, `UIGlassEffect`,
// `inputAssistantItem`). Like `targetEnvironment`, `os(visionOS)` is only
// ever a nested check inside the UIKit branch, wrapped tightly around the
// one call that does not exist there — never a whole-file fork.
#if canImport(UIKit)
    #if !os(visionOS)
        ...
    #endif
#endif
```

Two omissions keep the noise down:

- An **empty branch is omitted**, never written out. An empty
  `#elseif canImport(AppKit)` is dropped; an empty leading UIKit branch
  becomes `#if !canImport(UIKit) && canImport(AppKit)`.
- **No `canImport` chain carries an `#else` / `#error` arm.** The
  unsupported-platform assertion lives once, in
  `Platform/PlatformSupport.swift`, and every other file simply compiles to
  nothing there. A nested `targetEnvironment(macCatalyst)`, `os(visionOS)`,
  or `os(iOS)` check may have an `#else`; that is a branch within a
  platform, not a platform fallback.

Swift spells the middle branch **`#elseif`**. C's `#elif` parses as an
expression and fails with "consecutive statements on a line must be separated
by ';'" pointing at the directive — an entire guard sweep once shipped broken
that way, so grep for it before pushing.

### Host-Managed I/O

All example apps run in App Sandbox. Use `GHOSTTY_SURFACE_IO_BACKEND_HOST_MANAGED` for non-PTY I/O: `TerminalSurfaceOptions.backend = .inMemory(session)` selects it (`TerminalController+Surface.swift`); the default `.exec` is a PTY and uses the bundled `Resources/` (`GhosttyRuntimeResources` exports `GHOSTTY_RESOURCES_DIR` before `ghostty_init`; the shell integration in there is ours, see "No GPL Files"). Never disable sandbox or spawn subprocesses.

### iOS Input Architecture (UITextInput)

`UITerminalView` conforms to `UITextInput` (which includes `UIKeyInput`) to receive both software keyboard and hardware keyboard input on iOS/Catalyst. The input chain:

1. **Hardware keys** → `pressesBegan`/`pressesEnded` in `+Keyboard.swift` → `handleKeyPress` builds `ghostty_input_key_s` (HID usage translated to an AppKit keycode by `TerminalHardwareKeyRouter.appKitKeyCodeForUIKit`) → `surface.sendKeyEvent()`. Sets `hardwareKeyboard.keyHandled = true` (`HardwareKeyboardState`) to suppress the duplicate `insertText`/`deleteBackward` that UIKit would otherwise deliver. Ctrl combos never reach `pressesBegan` — the text-input system consumes them first, on iPadOS and Catalyst alike — so `keyCommands` registers a `UIKeyCommand` for every Ctrl+letter/digit/symbol, and for every Ctrl+Shift+letter, Ctrl+Shift+' and Ctrl+Backspace, with `wantsPriorityOverSystemBehavior` (on Catalyst the text input system runs Cocoa's key bindings, which make Ctrl+Shift+A, B, E, F, N, P and V selection commands and Ctrl+Shift+' a typed `"`: only the modifier presses reached the surface; Ctrl+Backspace went the same way, and arrives as a key command on Catalyst, but on the iPhone simulator reaches neither the press nor the command; Ctrl+Tab does not reach the view on Catalyst at all, even as a key command; `testHardwareControlChordsReachTheTerminal` reads `terminal.keyLog`, the presses the example's view last sent, to check each chord arrived); `handleControlKeyCommand` sends it as a `TerminalKeyPress` on the key path, and `claimKeyCommandDelivery` dedupes per runloop turn against systems that deliver both the command and the press. Escape takes the same route for a different reason, on iPadOS and Catalyst alike: UIKit's system behaviour for a hardware Escape on a `UITextInput` first responder ends editing — the view resigns, the keyboard drops on iOS, and on Catalyst every later key goes nowhere until the next click — so `escapeKeyCommands` claims it under every non-Cmd modifier set and `handleEscapeKeyCommand` sends `.escape` to the surface; the commands are withheld while text is marked, since then the key is the input method's (it cancels the composition). Return under Shift, Option or Control (`modifiedReturnKeyCommands`, withheld the same way) is claimed too: on Catalyst the text input system otherwise takes it and hands it on as `insertText("\n")`, whose `sendReturnKey()` carries no modifiers, so Shift+Enter reached the program as a plain Enter. With the commands registered the press reaches `pressesBegan`; `handleReturnKeyCommand` sends `.enter` with the command's modifiers when the command is what arrives. A press sends no text that starts with a C0 or DEL character (`TerminalInputText.keyEventText`, Ghostty's own `keyEventText` rule): with `"\r"` as its text and Shift consumed, the kitty encoder drops Shift (`effectiveMods`), so Return, Tab, Escape and Backspace are built by the encoder from the key and its modifiers. On iOS (not Catalyst) a printable press under a composing input mode (`TerminalIMEComposition.shouldDeferKey`) is loaned to the input method as a `DeferredInputMethodKey`; any UITextInput mutation claims it (`claimPendingInputMethodKeys`), and an unclaimed one is forwarded to the text input system or replayed to the surface. A press the surface ignores — Caps Lock, a bare modifier, a language key — is forwarded as well: the text input system switches the input source on Caps Lock, and only a press that reaches it does so. Forwarding goes straight to `UIApplication.shared.pressesBegan/Ended/Cancelled` (`forwardPressesToTextInputSystem`), where UIKit hands an external keyboard's press to the text input system (`_handleKeyboardPressEvent:`) — **never `super`**: `super` walks the responder chain, and in a SwiftUI host that walk passes SwiftUI's `UIKitKeyPressResponder`, whose forward on iPadOS 26.0 returns to the hosting view below it; the press circled container → hosting view → key-press responder until the main thread's stack overflowed (`EXC_BAD_ACCESS`, "Thread stack size exceeded due to excessive recursion"). UIKit sends one `pressesBegan` for a held key and nothing after it, so the view repeats the most recent key itself (`startKeyRepeat`: `GHOSTTY_ACTION_REPEAT` after an initial delay, then at an interval), ended by its release, a new key down (a non-modifier press, a key command through `sendInputKey`, or on Catalyst text the text input system hands over with no press), `resignFirstResponder`, backgrounding, or keys going elsewhere (`isTakingHardwareKeys`: the key window of a `foregroundActive` scene — on the Mac the view stays its window's first responder while another window or app has the keyboard, and the release goes there). On iOS the text input system repeats only keys that reach it, and ours never do, so every key repeats here, at `TerminalKeyRepeat.initialDelay` / `interval`. On Mac Catalyst it repeats every key that types text itself, as `insertText` / `deleteBackward`, but spends the repeats of a held arrow, Home or F5 on moves through the UITextInput document, which holds no text, so none of them reaches the terminal. Only a key that types no text (`TerminalKeyRepeat.typesText`) repeats here on Catalyst — one generated on top of the system's would type every held character twice — at the user's Key Repeat setting, read off AppKit's `NSEvent` (`keyRepeatDelay` / `keyRepeatInterval`, through the runtime: Catalyst cannot import AppKit) so an arrow keeps step with a letter; `TerminalKeyRepeat.timing` falls back to the iOS values when that read fails. `TerminalKeyRepeat.repeats` leaves out modifiers, Cmd combos, a key the system repeats, and every key that is also a registered `UIKeyCommand` (the Ctrl combos, Escape, a modified Return): on a system that delivers both, the press may have lost its claim, and a repeat of it would double the command.
2. **Software keyboard** → UIKit calls `insertText(_:)` / `deleteBackward()` via UIKeyInput. `TerminalSoftwareKeyCommitRouter.route` (`Shared/TerminalInputText.swift`) reads the `hardwareKeyboard.keyHandled` flag to drop a hardware duplicate and turns a lone unmarked `"\n"`/`"\r"` into a synthetic Return key event (`sendSyntheticKey(usage: 0x28)` on iOS, `sendReturnKey()` on Catalyst). Other text is re-encoded as a key event (`sendTypedText`), **not** handed to `surface.paste(text:)` — see "Key Path vs Text Path" below.
3. **Input accessory bar** (iOS only, excludes Catalyst) → `TerminalInputAccessoryView` provides a toolbar above the software keyboard with Esc, Tab, arrow keys, modifier keys (Ctrl/Alt/Cmd), symbol keys, and Paste. The layout is `UITerminalView.inputAccessoryItems: [TerminalInputAccessoryItem]` (`defaultItems`; an empty array removes the bar). A text key is `.symbol(text)`, or `.symbol(text, presentation:)` (the `presentedSymbol` case) to draw it as something other than what it sends: `TerminalInputAccessoryItemPresentation.text` shows a label on one line in a capsule that widens to fit, `.image` fills a round button with a picture (an SF Symbol image is centered as a glyph instead), named by its `accessibilityLabel`. Modifier keys support **sticky states**: tap to arm (consumed after next key), double-tap to lock (persists until toggled off). Sticky modifier state is tracked by `TerminalStickyModifierState`; `+PublicSticky.swift` exposes it (`toggleStickyModifier`, `stickyActivation(for:)`, `resetStickyModifiers`, `setStickyModifierChangeHandler`) for hosts that draw their own bar. Actions are dispatched via `UITerminalView+InputAccessory.swift` (`handleInputBarKey`: keys go through `sendSyntheticKey`, symbols through `handleStickyTextInput`, Paste through `pasteFromPasteboard`). Button colors are configurable via `TerminalInputAccessoryStyle` (regular/active background and foreground), exposed as `UITerminalView.inputAccessoryStyle`. A clean direct-touch tap sends its click, then calls `toggleSoftwareKeyboard()` — an `open func` declared in the class body (not an extension) precisely so a host's `makePlatformView` subclass can override it; a keyboard lock overrides it to do nothing, and the tap's click still lands on the program. `softwareKeyboard.isVisible` counts the bar alone as visible: iOS 27 collapses the keys to the bar when hardware-keyboard input starts and posts `keyboardDidHide` with the bar's frame still on screen (`keyboardEndFrameIsOnScreen`), and a tap must then put the bar away, not re-acquire focus. On an iPad with iOS 18, `keyboardLayoutGuide` leaves the bar out and settles at the keys' own top, so a host that pins the terminal to the guide loses its last rows under the bar; `Example/MobileGhosttyApp/ViewController.swift` also holds the bottom edge above the docked frame from `keyboardWillChangeFrame`, which includes the bar.
4. **IME / marked text** → `setMarkedText` / `unmarkText` delegate to `TerminalTextInputHandler`, which keeps the composition in a `TerminalMarkedTextState` and calls `surface.preedit()` for inline composition preview. Committed text goes through `insertText`. Sticky modifiers are respected during IME composition (`handleStickyMarkedText` / `handleStickyCommittedText`).
5. **Text positioning** → `TerminalTextPosition` / `TerminalTextRange` (UITextPosition/UITextRange subclasses) provide minimal cursor geometry. On iOS the document starts with one empty anchor position ahead of the marked text (`TerminalTextInputHandler.document`, a `TerminalInputDocument`), and every position UIKit sees is in those coordinates: UIKit stops a held software-keyboard Delete whenever `-[UIResponder _selectionAtDocumentStart]` (selection start == `beginningOfDocument`) is true, and with an empty document at a prompt that was always, so a held Delete sent one backspace. The anchor reads as no text; selection, `text(in:)` and geometry all convert through `TerminalInputDocument`, never by hand. `caretRect`/`firstRect` use `surface.imePoint()` for IME candidate window placement.

Hosts drive the same paths through `+PublicInput.swift`: `sendKey(_:)` (commits an open composition, applies armed sticky modifiers), `paste(text:)`, `acquireProgrammaticFocus()`, `performBindingAction`, `jumpToPrompt(by:)`, `scrollToRow`, and read `fontSize` (see "Font Size").

Files in `Platform/UIKit/`:

- `UITerminalView.swift` — main view, `canBecomeFirstResponder`, coordinator setup, per-concern state storage, `setSurfaceVisible`, selection copy menu (context menu / edit menu), keyboard show/hide observers
- `UITerminalView+UITextInput.swift` — full UITextInput conformance (UIKeyInput, marked text, positions, geometry), `TextInputBridgeState`
- `UITerminalView+Keyboard.swift` — hardware key handling via UIPress, Ctrl `UIKeyCommand`s, input-method key deferral, modifier translation; `HardwareKeyboardState`, `SoftwareKeyboardState`
- `InputAccessory/UITerminalView+InputAccessory.swift` — input accessory bar integration (iOS only), key actions, sticky modifier dispatch, `sendSyntheticKey` / `sendControlByte` / `sendModifiedTextKey`
- `UITerminalView+Interaction.swift` — tap-to-click and keyboard toggle, touch scrolling, momentum scroll via CADisplayLink, scroll-wheel recognizer, indirect-pointer selection, long-press word selection, copy/paste actions; `PointerInteractionState`, `MomentumScrollState`
- `UITerminalView+ScrollSettle.swift` — bringing a viewport left between rows to a row when a scroll stops: through the system scroll view when it drives the viewport, else through the coordinator's `TerminalSmoothScrollSettler`
- `UITerminalView+SystemScroll.swift` — one-finger scrolling over scrollback through a hidden `UIScrollView` (`TerminalScrollDriverView`; iOS and visionOS, not Catalyst): whether it takes a drag, installing it; `SystemScrollState`. `+SystemScrollDelegate` (`TerminalScrollDriverDelegate`, a separate object) maps its offset onto the engine's position (`TerminalScrollOffsetMapping` in `Metrics/`, unit-tested), `+SystemScrollAlign` stops it and aligns it to a row, `+SystemScrollSync` brings it to the engine at rest and shows the rubber band
- `UITerminalView+Drop.swift` — drag and drop: files staged to paths, text and links as text (see "Key Path vs Text Path")
- `UITerminalView+PinchZoom.swift` — pinch changes font size via `increase_font_size` / `decrease_font_size` bindings (on Mac Catalyst from fingers on a touch display only); `FontZoomState` (the gesture's scale only — the size itself is tracked by the coordinator, see "Font Size")
- `UITerminalView+PublicInput.swift` — public `acquireProgrammaticFocus`, `paste(text:)`, `sendKey`, `performBindingAction`, `jumpToPrompt(by:)`, `scrollToRow`, `fontSize`
- `InputAccessory/UITerminalView+PublicSticky.swift` — public sticky-modifier API (`TerminalPublicStickyModifier` / `TerminalPublicStickyActivation`) for hosts with their own accessory UI (iOS only)
- `UITerminalView+Snapshot.swift` — public `snapshotImage()`: render-server snapshot (`drawHierarchy`) of the surface, Metal layer included; the AppKit twin (`AppTerminalView+Snapshot.swift`, `cacheDisplay`) is best-effort for Metal content. Reached from state via `TerminalViewState.attachedPlatformView`
- `UITerminalView+Lifecycle.swift` — application active/background observers, display scale, sublayer frames (held at `core.syncedViewSize`, not the bounds, while a resize throttle has the surface at an older size — a layer stretched to the new bounds shows the old frame scaled and the engine's derived `contentsScale` fights the post-render correction every tick), focus, color scheme; `FocusBridgeState`
- `InputAccessory/TerminalInputAccessoryView.swift` — input accessory bar UIView (blur background, scrollable button layout)
- `InputAccessory/TerminalInputAccessoryStyle.swift` — configurable button colors for the accessory bar (regular/active background and foreground)
- `InputAccessory/TerminalInputBarKey.swift` — public `TerminalInputAccessoryItem` (bar layout, `defaultItems`) and internal `TerminalInputBarKey` (esc, tab, arrows, symbols, paste)
- `InputAccessory/TerminalStickyModifierState.swift` — modifier key state machine (inactive/armed/locked, double-tap locking)
- `TerminalTextInputHandler@UIKit.swift` — IME state machine (marked text, preedit bridge, sticky modifier support), `sendTypedText`
- `TerminalTextPosition.swift` — TerminalTextPosition / TerminalTextRange subclasses

Files in `Platform/Shared/` (both platforms; the Foundation-only ones have unit tests in `Tests/GhosttyKitTest`):

- `TerminalFileStaging.swift` — staged files for pastes and drops: `directory`, `staleFileAge`, `stage`, `fileType(among:)`, cleanup (see "Key Path vs Text Path")
- `TerminalPasteboardContent.swift` — pasteboard reading: `text(string:urls:)` rule, `hasContent`, `text(from:)`, `fileURLs(in:)` (UIKit reads `public.file-url` items that `hasURLs`/`urls` do not report), `files(from:)`
- `TerminalShellEscape.swift` — backslash-escapes a path for a live prompt
- `TerminalHardwareKeyRouter.swift` — HID usage / AppKit keycode / `ghostty_input_key_e` tables, `unidentifiedAppKitKeyCode`
- `TerminalIMEComposition.swift` — which input modes compose (zh/ja/ko) and whether a hardware key belongs to the input method
- `TerminalInputText.swift` — function-key text filtering, `keyEventText`, `lineCount`, `TerminalSoftwareKeyCommitRouter`
- `TerminalMarkedTextState.swift` — marked text + selected range struct used by both `TerminalTextInputHandler`s
- `TerminalInputDocument.swift` — UITextInput document positions (empty anchor + marked text) ↔ marked-text offsets
- `TerminalKeyRepeat.swift` — which held hardware keys the view repeats (iOS and Mac Catalyst), and the repeat timing
- `TerminalFontSize.swift` — a surface's font size under Ghostty's own rules (steps, clamps, reset, config reload); `TerminalFontSizeAction.swift` — the four font-size actions from a binding-action string or a Cmd key's characters (see "Font Size")
- `TerminalTouchResampler.swift` — where a finger is at each display refresh and how fast it lifted, from a recognizer's reports (AppKit's touch pan)
- `TerminalPinchFontZoom.swift` — a pinch as font-size steps and its 4…64 range; `TerminalScrollMomentum.swift` — the glide after a finger lifts, for a view that produces it itself (AppKit's touch pan)
- `TerminalMainActor.swift` — `terminalRunOnMain` for C callbacks
- `TerminalView+Process.swift` — `foregroundPid` / `ttyName` on `TerminalView`

The macOS equivalent uses `NSTextInputClient` in `AppTerminalView+NSTextInputClient.swift` with a parallel `TerminalTextInputHandler@AppKit.swift`.

### Key Path vs Text Path (read before touching input)

libghostty has two ways to get characters into a surface, and they are **not**
interchangeable:

| | C API | ghostty core | shell sees |
| --- | --- | --- | --- |
| key path | `ghostty_surface_key` | `keyEvent` → `keyCallback` → key encoder | keystrokes, per terminal mode (legacy / modifyOtherKeys / Kitty) |
| text path | `ghostty_surface_text` | `textCallback` → `completeClipboardPaste` | **a paste**, wrapped in `ESC[200~ … ESC[201~` when the app enabled bracketed paste (mode 2004) |
| protected text path | `ghostty_surface_paste_text` | `pasteText` → `completeClipboardRequest` → paste protection | the same paste, once the host allowed it if Ghostty flagged it as unsafe |

Upstream says it outright, on `ghostty_surface_text` in
`src/apprt/embedded.zig` (the shipped `ghostty.h` documents no functions —
its own header comment points at the Zig sources):
*"Send raw text to the terminal. This is treated like a paste so this isn't
useful for sending escape sequences. For that, individual key input should be
used."*

**Typing goes on the key path. Only a paste — clipboard content, or what a
drop delivers — goes on the text path.**

Hosts get the same split. `sendKey(_:)` is the key path: `TerminalKey`
(`Surface/TerminalKey.swift`) has one case per `ghostty_input_key_e` plus the
US-layout table (`usLayoutCharacters`); `TerminalKeyPress`
(`Surface/TerminalKeyPress.swift`) adds `TerminalInputModifiers` and derives
`text` / `unshiftedCodepoint` from that table; `TerminalSurface.sendKey`
(same file) sends press then release and returns false for a key with no
macOS keycode (`hasPlatformKeycode`). It is re-exposed on `TerminalViewState`
and on both views in `+PublicInput.swift` — the UIKit one commits an open
composition and spends armed sticky modifiers first, the AppKit one commits
the composition. `paste(text:)` on the same three is the text path, and it is
the only name that path answers to: 2.0.0 removed
`TerminalViewState.send(_:)`, `AppTerminalView.sendText(_:)` and the
`TerminalSurface.sendText(_:)` primitive they wrapped, because hosts read
those names as "type this" and sent `"ls\r"` through a paste.
`TerminalSurface.paste(text:)` is the primitive the other two call.

`pasteWithProtection(text:)`, on the same three, is that paste with paste
protection in front of it: `ghostty_surface_paste_text` sends the text
through `completeClipboardRequest` as a clipboard paste, so text Ghostty
flags as unsafe waits for the host (see Clipboard Confirmation).
`ghostty_surface_text` never asks. Use the protected one for text the user
has not read; a drop does. `paste(text:)` stays unprotected for what the
library or the host wrote itself: an IME commit, staged paths from the
Paste button, a host's own string.

Getting this backwards does not fail loudly — it produces symptoms that look
like rendering or cursor bugs, because the shell is the thing that behaves
differently:

- zsh renders a pasted region using `zle_highlight`'s `paste:standout`, so a
  character typed through the text path sits there **reverse-video** until the
  next edit redraws the line. It reads as a block cursor stuck on the last
  character with the real cursor blinking a cell ahead. `zle_highlight=(paste:none)`
  in the affected session makes it vanish — that is the one-line confirmation
  that a paste, not the renderer, is at fault.
- Return sent as text lands in the edit buffer as a literal newline under
  bracketed paste instead of accepting the line (fixed in `f8c1bde`, which is
  why `TerminalSoftwareKeyCommitRouter.route` in `Shared/TerminalInputText.swift`
  turns a lone unmarked `insertText("\n")` / `"\r"` into a synthetic Return
  key event).
- A host that tries to rewrite the outbound byte stream to add modifiers hits
  the bracketed-paste markers wrapped around every `paste(text:)` call, which is
  why the sticky-modifier state machine is exposed instead
  (`UITerminalView+PublicSticky.swift`).

Neither the AppKit path nor the sample app can catch a regression here:

- AppKit types through `keyDown`, accumulating `insertText` output into the key
  event (`startCollectingText` / `finishCollectingText` in
  `TerminalTextInputHandler@AppKit.swift`), so it never touches the text path
  for typed characters; only an `insertText` outside a key event — an IME
  commit from the candidate window — reaches `paste(text:)`.
- `Example/MobileGhosttyApp` drives a ShellCraftKit simulated shell, which has
  no bracketed paste at all. **Only a real shell over a pty shows the bug**, so
  verify iOS input against one (`zsh` on device), not against the sample app.

Cocoa's key bindings run inside that `keyDown` (`interpretKeyEvents`), and a
terminal must not let them change what a key sends. `TerminalKeyEventHandler`
keeps a key's text when AppKit answers it with a command, as Ghostty's own
view does (`interpretedCommandKeepsText`; not under Command). Without the text,
Ctrl+Shift+A (`moveToBeginningOfParagraphAndModifySelection:`) and Ctrl+'
reached the program as nothing, and under modifyOtherKeys Ctrl+A was 0x01
instead of `CSI 27;5;97~`. `TerminalInputText.keyEventText` still keeps C0
text out, so Tab, Return and Escape stay keys. The quoted-keystroke binding
(`NSQuotedKeystrokeBinding`, Ctrl+Q) never reaches `interpretKeyEvents`
outside a composition: it swallowed the key after it.
`AppTerminalViewControlChordTests` presses every US key under every
Shift/Control/Option mix through the window and compares the bytes with what
Ghostty's view sends for the same event, in the legacy encoding, under
modifyOtherKeys and under the kitty protocol.

Where this lives today, in `Platform/UIKit`:

- `TerminalTextInputHandler@UIKit.swift` → `sendTypedText(_:)` — typing, IME
  commits, dictation, autocorrect replacements. Builds a `ghostty_input_key_s`
  with `keycode = 0xFFFF`, deliberately outside the AppKit virtual-keycode
  table, so ghostty resolves the physical key to `.unidentified` and encodes
  from `text` alone (no mods; `unshifted_codepoint` is the text's first
  scalar). The legacy encoder writes unmodified printable text directly; the
  Kitty encoder treats an unmapped key carrying UTF-8 as a pure text event.
  Text containing newlines falls back to the text path — whatever produced
  it, a shell must not read those lines as Return presses.
- `UITerminalView+Interaction.swift` → `paste(_:)` / `pasteFromPasteboard()` —
  clipboard only. The override is **load-bearing**: `UIResponder`'s default
  paste for a `UIKeyInput` conformer calls `insertText(_:)`, which would send
  a pasted multi-line command through the key path and run it line by line.
  It performs ghostty's `paste_from_clipboard` binding instead, so every
  paste — edit menu, the accessory bar's Paste button, hardware Cmd+V — is
  one pipeline: `readClipboard` in `TerminalController+Callbacks.swift`
  resolves the pasteboard and completes the request, and paste protection
  can ask (see Clipboard Confirmation) before an unsafe paste lands.
  `canPerformAction` gates it on `TerminalPasteboardContent.hasContent()`.

`readClipboard` reads through `TerminalPasteboardContent.text()` on both
platforms, and both apply upstream's `getOpinionatedStringContents` rule
(`text(string:urls:)`, shared and unit-tested in
`TerminalPasteboardContentTests`): URLs first — a file URL as its
shell-escaped path, any other verbatim — then the string. The order is
load-bearing: a file copied in Finder or Files carries its URL *and* its
display name as the string, and UIKit once took the string first, so a
copied screenshot pasted "Screenshot … AM" instead of a path. The one
exception is a URL that is only the string read as one (`isReading(of:_:)`,
equal once both are percent-decoded): UIKit — never AppKit — offers
`public.url` for any text that starts like a scheme, and since iOS 17 the
parse percent-encodes the rest instead of failing, so `Worker: 04` followed
by Chinese pasted as `Worker:%2004%0A%E6…`. The UIKit drop loads the text
beside the URLs for the same check. AppKit gets the
URLs from `readObjects(forClasses: [NSURL.self])`. UIKit gets `public.url`
items from `hasURLs` / `urls`, but those do not report `public.file-url`,
which is what a file copied in Finder (Catalyst) or Files lands as — the
reader saw no URL and either pasted the display name or staged a copy of the
file instead of its path — so `fileURLs(in:)` reads that representation off
every item (as `URL`, `Data`, or `String`) whenever the general list holds no
file URL, and `hasContent` asks for the type too. The reader has no side
effects, because the same callback serves a program's OSC 52 read. Image or
document data with no path (a screenshot, a file copied out of Files — what
a phone's clipboard holds far more often than a desktop's) is the host
button's business alone: `pasteFromPasteboard` calls
`TerminalPasteboardContent.files`, which stages it through
`TerminalFileStaging` and sends the escaped paths on the text path. Only the
standard clipboard is read or written; selection clipboard traffic
(`copy-on-select`) is dropped so a drag never replaces the user's pasteboard.

Drops (`UITerminalView+Drop.swift`, a `UIDropInteraction`, iOS and Catalyst)
go the same way: items with a stageable type (`TerminalFileStaging.fileType(among:)`
— images first, then any non-dynamic data that is not text, a link, or a
folder) are staged and their escaped paths sent on the text path; otherwise
the dropped URLs (a folder, a link — `text(string:urls:)` again, so a folder
pastes as its escaped path) or strings are sent as text. A drop never
becomes keystrokes, and every drop goes through `pasteWithProtection(text:)`:
text dragged out of a page can carry a newline the user never saw, so an
unsafe drop asks the host the way an unsafe Cmd+V does (upstream did the same
for its macOS drop in `5580df602`, which added the C function).

AppKit drops (`AppTerminalView+Drop.swift`, registered in `commonInit`) take
the same road: file URLs paste as escaped paths, image data with no file
(PNG, JPEG, GIF, WebP; TIFF is converted to PNG) is staged, links and text
paste as text. `acceptsFileDrops = false` turns files off for a host whose
shell runs on another machine; links and text still drop.

`TerminalFileStaging` (`Platform/Shared`, no UIKit or AppKit dependency so
`swift test` covers it on macOS in `TerminalFileStagingTests`) owns the
staged files: `directory` (default `<tmp>/ghostty-paste`;
`TerminalPasteboardContent.fileDirectory` forwards to it), `staleFileAge`
(24 h), the two writers (`stage(_:completion:)` for item providers,
`stage(data:name:type:completion:)` for raw bytes — both complete on the main
queue with the escaped, space-joined paths), the naming (`fileName`,
`uniqueURL`), the world-readable write (`store`, 0644 — the shell may not be
the app's user), and the two cleanups. A staged file belongs to the shell
that got its path and nothing in the library knows when that shell is done,
so cleanup is time-based by default (`prepareDirectory` creates the
directory 0755 and sweeps stale files before every paste or drop;
`removeStaleFiles()` on demand) and total only on the host's say-so:
`removeAllFiles()` when its last shell ends or the app quits with its shells.

Synthetic key events (`sendControlByte`, `sendModifiedTextKey` in
`UITerminalView+InputAccessory.swift`) must carry `unshifted_codepoint`. The
legacy encoder recovers the letter from the keycode, so shells never notice
its absence; the kitty encoder keys `CSI <cp>;<mods>u` off it and silently
drops the press without it — Ctrl+C never reached codex until it was set.

When adding an input entry point, decide which of the two it is first, and say
so in the code — "it's just text" is the mistake this section exists to prevent.

### iOS Touch and Pointer Input

- A short direct-touch tap is a
  left click first (`sendTapClick`: mouse position, press, release) and a
  keyboard toggle second, in both directions. A mouse-tracking TUI gets the
  press before the keyboard's resize; the shell sees click-to-move at its
  prompt. The click carries the pointer's modifiers and the accessory bar's
  sticky ones, spent as a key spends them; with ⌘ among them it is a
  Command-click on the cell under the finger, not clamped to the cursor's
  row (`tapClickPoint`), and no keyboard toggle follows. Without
  modifiers, a tap on an http or https link Command-clicks it the same way
  (see "Opening Links"). With inline selection on (the iOS default) the single-tap
  recognizer in `+TouchGestures` sends it, after clearing a selection or
  menu (see "iOS Touch Text Selection"). With it off, `touchesEnded` in
  `+Interaction` does, from a tap candidate in `SoftwareKeyboardState`:
  armed by a lone finger down, disarmed by a second finger, movement past
  `tapCandidateSlop` (10 pt), a recognized pan/pinch, or a press longer
  than `tapCandidateMaxDuration` (0.35 s, so a hold never toggles the
  keyboard).
- Indirect-pointer touches (`handleIndirectPointerTouches`, iOS and
  Catalyst) are mouse events: a click makes the view first responder and
  sends position and button with `TerminalInputModifiers` (not zero). A
  `UIHoverGestureRecognizer` sends `sendMousePos` while no button is down
  so DEC 1003 apps (tmux dividers) see the pointer before a click. Ghostty
  decides whether that position becomes application input. A right click
  inside a selection opens the copy menu only when
  `surface.isMouseCaptured` is false; a captured secondary click is sent
  to Ghostty immediately. Press/release pairing lives in
  `TerminalPointerButtonSession`: cancel and leaving the window release
  only a button whose press was sent. On Catalyst `touchesBegan` also
  calls `becomeFirstResponder`.
- Three pan recognizers coexist: direct touches scroll with momentum
  (`MomentumScrollState`, a `CADisplayLink`), indirect-pointer drags select
  (`handleIndirectPointerSelectionGesture`), and wheel/trackpad scroll
  events drive `handleScrollWheelGesture` on iOS and Catalyst alike.
  `TerminalScrollWheelGestureRecognizer` accepts scroll events only
  (`allowedScrollTypesMask` plus `shouldReceive(_:)`): a scroll event is
  neither a touch nor a pointer drag, so without it a mouse scrolls nothing
  on iOS, and with it a finger or a pointer drag never lands on it. Every
  scroll is sent with `precision: true`: UIKit delivers a discrete wheel
  notch as a point translation, not a line count, and ghostty's
  non-precision path would read it as lines times the scroll multiplier.
  Ghostty reads a precision delta as device pixels and applies no content
  scale to it, so the finger, the momentum and the wheel all send
  `TerminalScrollDistance.scrollPixels`: points times
  `resolvedDisplayScale()` (AppKit's `scrollWheel` does the same with a
  precise delta and the backing scale factor; a wheel notch there is a line
  count and is sent as is). The wheel path sends the last pointer position (view points; Ghostty
  applies content scale) before `sendMouseScroll` so a captured TUI can
  associate the wheel with the cell under the pointer. Pointer mods come
  from a live hover recognizer, else `GCKeyboard.coalesced` on iOS, else
  last `UIKey` flags, else `CGEvent` on Catalyst. `GHOSTTY_ACTION_MOUSE_SHAPE`
  drives a `UIPointerInteraction` on iOS and Catalyst alike (region-scoped,
  so nothing resets it when the pointer leaves; `applyMouseShape` calls
  `invalidate()` so a change lands while the pointer is inside) — never a
  global `NSCursor`. Hosts inject the same events through public
  `sendMousePos` / `sendMouseButton` / `sendMouseScroll` / `isMouseCaptured`
  on `TerminalSurface`, both platform views, and `TerminalViewState`. The
  hover recognizer must run simultaneously with the others and must not
  cancel touches. Do not wrap the view in a host `ScrollView` that steals
  wheel or pan events.
- With `0022-pixel-smooth-scrolling.sh` a surface that opted in moves its
  viewport by the pixel under a precision scroll, and it can stop between
  rows, where Ghostty's hit testing and `TerminalSelectionGrid`, both
  counting whole rows, are a row off. The opt-in is
  `TerminalSurface.setSmoothScrolling` (`Surface/TerminalSurface+SmoothScroll.swift`),
  and only the coordinator calls it, for the surfaces the views build: a
  host driving a surface of its own keeps upstream's row-at-a-time scroll.
  The views never keep a copy of the position: `smoothScrollPosition()`
  reads the engine's (row, last row, fraction, cell height, and whether a
  precision scroll would move it by the pixel now — Ghostty's decision,
  with `mouse-scroll-multiplier` and `mouse-reporting` in hand) under the
  renderer lock, and `smoothScroll(byPixels:)` moves it by raw pixels.
  `TerminalSmoothScrollSettler` (`Surface/`, one per coordinator) brings
  it back to a row: every precision scroll reaches it through
  `TerminalSurface.onPrecisionScroll` — trackpad, Magic Mouse, wheel on
  iPadOS and Catalyst, a finger, a glide, a host's `sendMouseScroll` — and
  one with no gesture around it (a wheel, a phaseless event, a host's
  call) is settled `idleDelay` (120 ms) after the last. A view holds the
  settler while a gesture or its glide moves the viewport and releases it
  at the end: on the way it was going when momentum ends or the fingers
  lift with the viewport still moving (never back against the travel, or a
  string of flicks jumps back and forth), to the nearer row when it was
  dragged to a stop. Still moving is a speed, not the last event's size:
  `velocity(at:)` is the precision scrolls of the last 50 ms, fading to
  nothing 0.1 s after the last one (fingers held still send no events). The
  snap sets off at that speed and slows down evenly to the row
  (`TerminalScrollAlignmentCurve` with `preferredSlope` 2, 0.1–0.4 s), and
  from rest it is smoothstep over 180 ms: eased out from any speed, it
  started at three times its average, and momentum ending at 60 pt/s was
  pushed on at 91–102 pt/s. It re-reads the engine every frame, so a multiplier or output arriving meanwhile cannot put it
  off; it stops if the viewport is moved away. A scroll meant to land on
  a row is counted from the viewport's first row
  (`TerminalSmoothScrollPosition.pixels(to:)`), never as a difference of
  absolute pixels: the engine floors what is left of its `Float` fraction
  into rows, and a last step a hair past a tiny fraction, rounded against
  `row * cellHeight`, landed a row too far. For the same reason the snap
  never steps back across its row and takes the last hundredth of a pixel
  in one step. A click (AppKit
  `mouseDown` and friends, the touch display's tap and hold, UIKit's
  pointer and `settleScrollNow`) settles at once first. AppKit:
  `AppTerminalView+SmoothScroll.swift` tells the settler about the
  trackpad's phases (a lift at 30 pt/s or more and momentum's end settle
  at once, momentum that follows holding the settler again; a lift from a
  stop waits 80 ms for momentum; a touch that lifts without moving,
  `.cancelled`, resumes what it stopped (`touchDown`): momentum or a snap
  on the way it went goes on that way, a snap from a stop on to the nearer
  row it was heading for, never turned round), `+DirectTouch` about
  the finger and its glide. UIKit:
  `+Scroll` for the wheel, the touch pan and its momentum, `+ScrollSettle`
  for the rest. A wheel notch, a program tracking the mouse and a screen
  with no scrollback go to the surface as before.
- All of the above is `TerminalSurfaceOptions.scrollBehavior`'s default,
  `.settlesOnRow`. `.rowAtATime` leaves the surface out of smooth
  scrolling (the engine clears a fraction when it goes off), and
  `.restsAnywhere` keeps the pixel scroll but nothing settles by itself:
  the settler's `settlesAutomatically` is off, and on iOS the scroll view's
  landing place is not rounded and its alignments are skipped, except a
  bounce let go out of range. Like `resizeThrottleMilliseconds` it is a
  policy outside `isEquivalent`, applied to the live surface as it changes
  (`TerminalSurfaceCoordinator.applyScrollBehavior`; back to
  `.settlesOnRow` settles at once). Resting anywhere, a press does not
  settle first: every point a view sends to the engine or hit-tests gains
  the fraction (`pointerRowOffsetPixels`; AppKit's `surfacePoint` /
  `mousePoint`, UIKit's `surfacePoint` / `sendPointerPosition`), since the
  engine counts rows from the viewport's first and the picture is drawn
  that much higher. The public `viewportCell(at:)` / `selectionContains`
  go through the same `surfacePoint`. What still counts in whole rows
  settles first: the touch selection, its tap and the touch menu, which
  also move their point by what the settle moved the picture
  (`settleScrollNow(keeping:)`), and the pinch. `beginTouchSelection`
  counts rows from the engine's row after the settle
  (`smoothScrollPosition().row`), not `touchViewportOffset`: the scrollbar
  report a settle onto the next row causes arrives a frame later, and the
  word one row up was selected. `AppTerminalViewScrollBehaviorTests` and the
  `MobileGhosttyAppUITests` that pass `--ui-testing-scroll-anywhere` or
  `--ui-testing-scroll-rows` cover it.
- On iOS and visionOS one finger over scrollback is the system's scroll
  (`+SystemScroll`): the view holds a `UIScrollView` that draws nothing,
  hit-tests to nil, is hidden from accessibility, leaves `scrollsToTop` to
  the host, and attaches its `panGestureRecognizer` to itself. Its
  delegate is a separate object (`TerminalScrollDriverDelegate`), so the
  open `UITerminalView` declares no `UIScrollViewDelegate` methods a host
  subclass could collide with. No transparent layer sits over the
  terminal, so taps, long presses and the selection handles reach the same
  recognizers as before. `contentSize.height` is the view's height plus the
  scrollback in points, `contentOffset` maps one to one onto the engine's
  position (`TerminalScrollOffsetMapping` in `Metrics/`), and
  `scrollViewDidScroll` moves the engine to the place the offset stands
  for, read fresh each time; the part of the offset out of range, UIKit's
  rubber band, is shown by translating the view's sublayers
  (`applyOverscroll`), so the renderer draws no frame for it, with the
  uncovered strip filled with the terminal's background.
  `scrollViewWillEndDragging` rounds a fling's landing place to a row,
  only the way the fling goes (`landingOffset(proposed:current:)`: a
  landing place behind the start pulls the content back within a frame).
  UIKit takes a lift under about 250 pt/s for a stop — no velocity, and
  the offset where it is as the landing place — and rounding that one sent
  the content back half the time, against a finger still dragging it on.
  It keeps its landing place instead, the pan's velocity is kept
  (`releaseVelocity`), and `didEndDragging(willDecelerate: false)` aligns
  to the row ahead of the finger at the finger's speed (`restingRow`;
  under 20 pt/s, the nearest row). UIKit still reports `isDragging` there,
  so that alignment passes `lifted`. After a touch stops a glide, a bounce
  or an alignment, the animated alignment that follows goes to the row
  ahead the way it went (`caughtDirection`); an immediate one goes to the
  nearest. Alignments run along `TerminalScrollAlignmentCurve`
  (`Metrics/`, unit-tested), a cubic that sets off at the scroll's speed
  and is smoothstep from rest: the cubic ease-out before it started at
  three times its average speed. A lift
  with no deceleration and a tap that stops a moving scroll align with the
  view's own display-link animation, never `setContentOffset(_:animated:)`:
  that one cannot be cancelled, and under a finger that drags again both
  write the offset every frame. While anything moves the scroll view
  (`systemScrollIsBusy`) nothing here writes the offset; it is brought to
  the engine at rest (`systemScrollSyncFromEngine`). While the scroll
  view moved in the last 0.1 s (`systemScrollMovedRecently`), a tick only
  an engine wakeup asked for neither refreshes nor draws on the main
  thread (`TerminalSurfaceCoordinator.wakeupSkipsDraw`): each row the
  viewport crosses posts a wakeup, the next tick's synchronous `draw()`
  waited for the frame the renderer thread was drawing, a whole frame at
  120 Hz, so a slow drag stalled at every row; a frame drawn on the main
  thread could land before an older one the renderer thread had queued;
  and the refresh drew each position twice. The app tick still runs, the
  renderer thread draws the scroll, the frame left out runs once the
  scroll rests, and ticks the host side asks for (size, metrics,
  visibility, selection, the first frame) still draw. Every
  `scrollViewDidScroll` also keeps the coordinator's display link running
  (`holdDisplayLinkForScroll`): UIKit's deceleration otherwise drops to
  80 Hz and then 40 Hz on its way to rest, frames 8 and 17 ms apart in
  turn, and a picture a fixed number of frames behind the scroll view
  speeds up and slows down with them. Each step goes to the engine
  numbered (`smoothScrollTracked`, `0023-smooth-scroll-presented.sh`) and
  `scrollViewDidScroll` then waits for the frame that holds it
  (`systemScrollWaitForFrame`, `smoothScrollPresented`): the renderer
  thread queues its present on the main queue, and only a present queued
  before the callback returns is committed with UIKit's frame instead of
  a refresh later. The wait ends `frameWaitBudget` into the turn of the
  run loop (`TerminalMainTurnClock`), counted from the wake so a turn the
  touch delivery already used up does not wait at all, and stands down
  for a while after three misses in a row. Do not replace it with a fixed
  sleep, and do not draw on the main thread instead: `draw()` shows what
  the renderer thread last updated, not the step just made. Output arriving at the
  bottom under a finger or a bounce is absorbed in
  `SystemScrollState.shiftPixels`. The view's own pan
  (`gestureRecognizerShouldBegin` stands it down otherwise) keeps a
  program tracking the mouse, a screen with nothing to scroll back to, two
  fingers and a drag that extends a selection. The rule about a host
  `ScrollView` above still holds: this one takes no touches.
- A pinch (`+PinchZoom`) steps the font size through the
  `increase_font_size:1` / `decrease_font_size:1` bindings, one step per
  0.1 of scale, and stops at 4…64, checked against the tracked size (see
  "Font Size"); the arithmetic is `TerminalPinchFontZoom`
  (`Platform/Shared`) and the stepping `core.applyPinchFontZoom`, shared
  with the Mac's touch display (see "Touch on a Mac"). On iOS the
  recognizer also takes a trackpad pinch. Cmd+`=`/`-`/`0` on a
  hardware keyboard are Ghostty's own keybinds on every platform.

### Touch on a Mac

A Mac with a touch display (macOS 27; a Sidecar iPad on iPadOS 27 is the
same input and the way to test without one) sends fingers to gesture
recognizers and nowhere else: not the responder chain, not `sendEvent`,
not an event monitor. Apple's sources are "Adopting gesture recognizers in
your app", TN3212 and TN3216; read them before changing any of this, and
note which emulation applies to us — it is not the one most write-ups
quote.

- **AppKit.** For a view that overrides `mouseDown(with:)`, as
  `AppTerminalView` does, AppKit emulates the mouse from one finger: a tap
  is a click and a drag is `mouseDown` / `mouseDragged` / `mouseUp`, which
  here selects text. Two fingers reach nothing. (The "immediate pan becomes
  a trackpad scroll, a pinch becomes magnify" emulation is the extra one
  for apps that embed a non-AppKit UI framework.) So neither scrolling nor
  zooming worked with a finger. `+DirectTouch` adds the two recognizers
  Apple's recipe names: an `NSPanGestureRecognizer` with `buttonMask = 0`
  for one finger — precision scroll in device pixels
  (`TerminalScrollDistance`), a glide after the lift from
  `TerminalScrollMomentum` on a timer, none for a program tracking the
  mouse — and an `NSMagnificationGestureRecognizer` for the pinch. The
  emulation does not survive a direct-touch recognizer on the view:
  `-[NSView _gestureRecognizersForMouseEmulation]` returns three
  recognizers (pan → left drag, press → context click, click) for a view
  that overrides `mouseDown`, and nil once ours are attached (probed on
  macOS 27.0; TN3216 hints at it). So the tap and the hold are ours too:
  an `NSClickGestureRecognizer` sends focus and a left click, an
  `NSPressGestureRecognizer` the secondary click — the copy menu over a
  selection, a right press and release otherwise. A finger no longer
  drag-selects; selection stays with the mouse. Three things keep a Mac without touch
  input exactly as it was, and `AppTerminalViewDirectTouchTests` holds
  them: all four are installed on macOS 27 and later only; none takes a
  mouse button; and their delegate (`TerminalDirectTouchGestureDelegate`,
  a separate object because a host subclass may be an
  `NSGestureRecognizerDelegate` itself) refuses every `NSEvent`, with
  `delaysMagnificationEvents` off — it is on by default for that class —
  so a trackpad pinch still reaches a host's `magnify(with:)` at once and
  only once. `scrollWheel(with:)` is not involved. No macOS 27-only symbol
  is used (`minimumNumberOfTouches` and friends), so the file builds with
  an older SDK.
- **AppKit, the scroll itself.** What a touch display sends was not
  known when the pan was written; it is now, from a MacBook Pro's
  (recordings in `mlamoure/mac-touch-display-probe`, 1,399 report
  intervals, and AppKit 27.2 disassembled). Reports come 120 times a
  second, locked to a clock of their own, whole pixels at a time; about 3
  in 100 are 4 ms or more late and under 1 in 100 is missing. AppKit does
  not hand them over with the display: each goes through the event queue
  and reaches the recognizers as it is taken off it
  (`_NSSendDirectTouchesEvent`), and only a backlog is merged. The run loop
  is in the event-tracking mode meanwhile, so a timer in the default mode
  does not fire under a finger. Three things follow, all in `+DirectTouch`:
  - A report does not scroll. It is added to the finger's travel, and the
    viewport is moved once a refresh (`directTouchFrame`, a `DisplayLink`
    of the view's own, paused when nothing moves) to where the finger was
    5 ms before (`TerminalTouchResampler`, `Platform/Shared`,
    unit-tested): between two reports, or on from the last at the finger's
    speed for no longer than they are apart, in whole pixels, and never
    back against the way the finger last moved. Scrolled straight from the
    reports, a refresh with none stood still and the next took two steps:
    1 refresh in 16 replaying the recorded fingers (1 in 27 now), 1 in 2 at
    60 reports a second or with reports arriving two at a time (1 in 100). The step is made `directTouchFrameOffset` (3 ms) after the
    refresh, not at it: at the refresh one refresh in seven showed no new
    frame and another two steps (the frame reaches the layer a couple of
    milliseconds after the scroll, about where the window server takes its
    frame). With no display link ticking (a window off screen, a test) a
    report scrolls at once, as before.
  - The glide sets off at the finger's speed over its last 25 ms
    (`TerminalTouchResampler.velocity`), not `velocity(in:)`. The
    recognizer's is a running average — a fifth of each report's speed and
    four fifths of what it was, which fits its own log to 3 pt/s — and it
    stops where the reports stop: of nine recorded fingers that slowed
    down and lifted it reported 1.7 to 15 times the speed of their last two
    reports, eight of them over the 50 pt/s a glide needs, and text that
    had come to rest set off again, at 210–415 pt/s for another 44–100 pt. The
    glide also moves on the refreshes while they tick (its timer is what
    moves it otherwise, and what says one is running), and carries on from
    where the last refresh put the viewport rather than making up the 5 ms
    in one frame.
  - The end of a scroll goes on, not back. A lift still moving but too
    slow to glide (30–50 pt/s) goes to the row ahead, as the trackpad's
    does; a finger that catches a glide sends it on to the row ahead after
    `directTouchCatchSettleDelay`; and the tap that stopped a glide is only
    that (`directTouchDown`, `caughtGlide`), as on iOS — no click for the
    program and no settling to the nearer row in one frame. While a finger
    pans or a glide runs, a wakeup does not draw on the main thread
    (`directTouchIsScrolling` → `wakeupSkipsDraw`), for the reasons given
    under UIKit's system scroll: replaying the recorded fingers an older
    frame reached the layer after a newer one 40 times in 9,590 refreshes.
  All of it was measured without the hardware: a synthetic or a recorded
  finger on `handleDirectTouchPan`, in a window on a 120 Hz display, and
  the frame the layer holds read back every half millisecond (every row of
  the scrollback a grey that encodes its number, so one column of pixels
  says where the viewport is). A recording does not say where in the
  refresh a report arrived, so each was replayed at eight phases.
- **Mac Catalyst.** A finger is a `.direct` `UITouch`; the mouse and the
  trackpad are `.indirectPointer` touches and scroll events (given
  `UIApplicationSupportsIndirectInputEvents`, which the pointer paths
  already need). Catalyst had no direct-touch recognizer at all — the
  touch pan and the pinch were compiled for iOS alone.
  `setupDirectTouchInput` (`+Interaction`) adds the iOS touch pan
  (`handleTouchScrollGesture`, with its momentum) and the pinch, as
  `TerminalDirectTouchPinchGestureRecognizer`, which refuses the
  `.transform` event a trackpad pinch arrives as. Inline touch selection,
  the tap's click and the keyboard toggle stay iOS-only.
- The maintainer checked it by hand on touch input before it merged
  (2026-11-13); it was written without a touch display or a Sidecar iPad
  at hand. No automated test reaches the hardware: the handlers are tested
  with the values a recognizer reports, and what AppKit does between a
  finger and the recognizer is taken from the documentation above. A
  change here needs the same hand check: a tap clicks once, a one-finger
  drag scrolls and selects nothing, a hold over a selection opens the copy
  menu at the lift and scrolling still works after it closes, a pinch
  zooms, a flick glides, text dragged to a stop stays there when the
  finger lifts, and a tap on a glide stops it and clicks nothing.

### Font Size

The C API has no font-size getter: `font_size` exists only in the
creation-time `ghostty_surface_config_s`, and `ghostty_surface_size_s`
carries grid, pixel and cell sizes. So the wrapper tracks the size itself
and reports it through `TerminalSurfaceFontSizeDelegate`
(`terminalDidChangeFontSize`), `TerminalViewState.fontSize` (published
through `publishSoon`, key `.fontSize`) and the views' read-only
`fontSize`. A host that remembers zoom app-wide hands the value to the
*next* surface's `TerminalSurfaceOptions.fontSize`; writing it into the
live surface's own options rebuilds it.

- `TerminalFontSize` (`Platform/Shared`, unit-tested in
  `TerminalFontSizeTests`) mirrors `Surface.zig` rule for rule: increase
  and decrease clamp the step to 0…255 and the result to 1…255,
  `set_font_size` clamps its argument, `reset_font_size` returns to the
  config's `font-size` (never to the creation option), and each sets or
  clears Ghostty's `font_size_adjusted`; a config reload moves the size
  only while that flag is clear. The pinch's 4…64 is the gesture's limit,
  not Ghostty's.
- It lives in the coordinator (`TerminalSurfaceCoordinator+FontSize`),
  not in a view, because the rebuild, the config reload, the delegate and
  the surface all meet there, and AppKit, Catalyst and iOS share it.
  `startFontSizeTracking` starts every new surface at the option or the
  controller's `configuredFontSize` and always reports it; teardown clears
  it. Otherwise the delegate hears only a size that moved.
- Every font-size action reaches it through `TerminalSurface`, the one
  funnel for both platforms: `performBindingAction` parses the action
  string (`TerminalFontSizeAction(bindingAction:)`), so a host's call on a
  view, on `TerminalViewState` or on the raw surface counts, and so does
  the pinch; `sendKeyEvent` recognizes Cmd+`=`/`+`/`-`/`_`/`0` from the
  key's text and unshifted codepoint and counts it only when
  `ghostty_surface_key_is_binding` says the key is bound — under the kitty
  keyboard protocol an unbound Cmd key is encoded for the program and
  reported handled too. A keybind that a custom config moves to another
  key is not seen.
- `TerminalController.configuredFontSize` is read back from the effective
  ghostty config (`ghostty_config_get` "font-size"), never assumed:
  `TerminalConfiguration.default` sets 10 on iOS and Mac Catalyst and 14
  elsewhere, and Ghostty's default applies when a config sets none. The
  controller takes a new config *before* `ghostty_app_update_config`, so
  the `CONFIG_CHANGE` each surface reports from inside that call
  (`TerminalCallbackBridge.onConfigChange`) reads the new value.
- `TerminalSurfaceOptions.fontSize` is applied through `set_font_size` as
  well as the config's `font_size` (`TerminalController.holdFontSize`):
  `font_size` alone leaves the adjusted flag clear, and every reload — a
  theme change, a light/dark switch — snapped the surface back to the
  config's size.

### Clipboard Confirmation

Ghostty asks the host before a protected clipboard operation: an OSC 52 read
(`clipboard-read = ask`, the default), an OSC 52 write when
`clipboard-write = ask`, and a paste or a drop that paste protection flagged
(newlines into a program without bracketed paste). `TerminalViewState` conforms to
`TerminalSurfaceClipboardConfirmationDelegate` and forwards to
`onClipboardConfirmationRequest`; while that hook is `nil` a program's read or
write is denied silently and a paste the user started is allowed. A host that
wants programs to read the clipboard, or a say on unsafe pastes, sets it and
presents the request. The request is a `TerminalClipboardConfirmationRequest`
(`contents`, `kind: TerminalClipboardRequestKind` — `.paste`, `.osc52Read`,
`.osc52Write`) answered once with `respond(allow:)`; dropping it unanswered
denies. `TerminalCallbackBridge.handleClipboardConfirmation` denies outright
when the delegate does not adopt the protocol. The C side is the
`confirm_read_clipboard_cb` runtime callback (`TerminalController+Config.swift`
→ `TerminalCallbacks.confirmReadClipboard`) for reads and pastes, and the
write-clipboard callback for `.osc52Write`; tests in
`Tests/GhosttyKitTest/Clipboard/TerminalClipboardConfirmationTests.swift`.

### Opening Links

A cmd-click on a link is `GHOSTTY_ACTION_OPEN_URL`, and the action's return
value tells Ghostty whether the host took it.
`TerminalCallbackBridge.handleOpenURL` asks a delegate that adopts
`TerminalSurfaceOpenURLHandlingDelegate`
(`terminalShouldHandleOpenURL(_:kind:) -> Bool`) first; a delegate that
adopts only the older `TerminalSurfaceOpenURLDelegate` takes every link, as
before. `TerminalViewState` adopts the handling protocol and forwards to
`onOpenURL`, answering `false` while it is `nil`. An unhandled link falls to
core's opener (`src/os/open.zig`), which on macOS refuses `.unknown` (a URL
detected in the text) and `.osc8` with `error.UntrustedLink` and spawns
`open` for `.text` / `.html` only, and on iOS is unimplemented — so links
open only when the host takes them. Tests in
`Tests/GhosttyKitTest/Surface/TerminalOpenURLDelegateTests.swift`.

`TerminalSurface.readLink(at:)` looks up the untrusted target in surface
points with a top-left origin. Each platform view offers the same method
in its own coordinates. Patch 0024 reuses Ghostty's Command-click matching
under the renderer lock, preserves OSC 8 targets and soft wraps, and declines
an undelimited text match at a hard right edge. The result is copied before
the lock is released. Lookup leaves mouse, selection, and hover state alone
and runs independently of mouse reporting or `link-previews`. The host owns
activation and URL validation.

On iOS a finger Command-clicks three ways (`UITerminalView+TouchLink`): the
touch menu leads with Open Link (`terminal.openLink`) when a link lies at
its point — for a selection, where the selection began
(`touchSelection.menuPoint`) while the viewport has not moved, not where a
handle was let go — a tap with
⌘ armed on the accessory bar, or held on a hardware keyboard, leaves the
keyboard alone, and so does a tap without modifiers on an http or https
link when the host handles it (`openWebLink`, `linkProbe.opened`). Any other link a plain tap lands on, a file path in
particular, is clicked plainly and toggles the keyboard: Ghostty's default
link regex matches paths, and tapping the prompt must still raise the
keyboard. The platform view calls `openWebLinkFromTap(at:)` after it has
handled menu and scroll gestures. A host can override it to look up and
open its own links or return false to fall through to the usual click and
keyboard paths. The hook also runs while mouse tracking is active; the
default implementation leaves those clicks to the program.
Ghostty matches a link only under ⌘ alone
(`ctrlOrSuper` is super on Darwin) and with the mouse untracked, and looks
again only when the pointer reaches another cell (`link_point`), behind
the embedded apprt's drop of sub-pixel moves, so each probe and click moves
the pointer in from (-1, -1) and back out. Meanwhile the bridge's
`linkProbe` keeps the `MOUSE_SHAPE` and `MOUSE_OVER_LINK` it causes from
the pointer interaction and `onHoverLink`. The pointer shape, which Ghostty
sets over any link whatever `link-previews` says, answers whether there is
a link; its URL comes only with `MOUSE_OVER_LINK`, which Ghostty sends for
a matched link while `link-previews` is `true` and for an OSC 8 hyperlink
unless it is `false`, so a plain tap opens no link the config keeps from
previewing. Ghostty reads an OSC 8 link's URI from the cell, so a link a
program wraps across rows with hard line breaks opens whole.

The link under the pointer is `GHOSTTY_ACTION_MOUSE_OVER_LINK`
(`TerminalSurfaceHoverLinkDelegate`), and `TerminalViewState` forwards it to
`onHoverLink`: the URL while a highlighted link is under the pointer, nil
when it leaves. Like `onOpenURL` it is not routed through `publishSoon` — a
host that moves the pointer with `sendMousePos` reads the link before the
call returns. Both actions are emitted from inside Ghostty's mouse handling
(`mouseRefreshLinks`, the click release), which upstream comments as holding
the renderer lock, so the doc comments tell a host to wait a main-queue turn
before reading the surface back from either closure; that a synchronous
read hangs is read off the source, not reproduced. `TerminalViewStateLinkTests`
runs the hover and a Cmd-click on a real surface.

### Scrollback Search

Ghostty's search runs on a thread of its own over the screen and the
scrollback. Binding actions drive it — `search:<needle>` (an empty needle
stops it), `navigate_search:next` / `:previous`, `end_search`,
`start_search`, `search_selection` — and it reports through
`TerminalSurfaceSearchDelegate`. `TerminalViewState` adopts that protocol
and forwards each report to `onSearch` as a `TerminalSearchEvent`
(`.started(needle:)`, `.ended`, `.total`, `.selected`): one call per report,
in order, and not through `publishSoon`. After a new `search:` the old
search's reports can still land, and what marks the new one is the
`selected(nil)` it reports before counting again; coalesced newest per key,
that would be gone. What `TerminalViewStateSearchTests` measures on a live
surface (Ghostty cf5519b): matching ignores ASCII case;
`navigate_search:next` with nothing selected selects index 0; an empty
needle reports `total(nil)` and `selected(nil)` and no end; `end_search`
reports `.ended` before the call returns, whether or not a search was
running. iGhostVT's find bar is the consumer, and until this hook it
declared the conformance itself (`@retroactive`) — the release that adopts
it breaks that build, so the app moves to `onSearch` when it takes the
release.

### Selection Region

`TerminalSurface.selectionRegion()` (re-exposed as `selectionRegion` on both
views and `TerminalViewState`) says where Ghostty's own selection lies:
`TerminalSelectionRegion`, its corners as `TerminalViewportCell`s, the
terminal grid they count in, `isRectangle` and which edge was clipped by
the viewport; nil with no selection or none in view. It reads
`ghostty_surface_selection_viewport`, which `Patches/ghostty/0020` adds.
Do not rebuild it from `ghostty_surface_read_selection`: that one's
`offset_start` / `offset_len` are linear offsets counted in the terminal's
own column count, which lags `ghostty_surface_size` while a resize is on
its way (issue #75 measured 53 against 37), and it has no rectangle flag.
`contains(_:)` is Ghostty's `Selection.contains`; the views'
`viewportCell(at:)` / `selectionContains(_:)` map a point in their own
coordinates through `TerminalSelectionGrid`, which an AppKit host asks in
`mouseDown` before `super` to drag the selected text out. The iOS inline
touch selection is an overlay, not Ghostty's selection, and is not reported.

`TerminalSurface.readCells(_:columns:viewport:)` returns a `TerminalCellText`
for an inclusive cell range (`row * columns + column`) without touching the
selection, the mouse state or the program's input; the touch selection reads
through it too. A hard line break is the `\n` in `text`, a soft wrap no
separator, and a wide glyph appears once; empty cells at a row's end are
left out, spaces the program wrote are kept. `columns` must be the width the
terminal wraps at, which `size()` can lag during a resize. A range below the
grid reads as empty text, not nil. `firstBaseline` is the first cell in
view's left edge and text baseline in view points (Ghostty divides
`tl_px_x` / `tl_px_y` by the content scale, whatever their names say), and
(-1, -1) for a range out of view; `offsetStart` / `offsetLength` count in
the viewport and the terminal's own columns. `TerminalReadCellsTests`
covers it, at a content scale of 2 for the units.

### iOS Touch Text Selection

Inline touch selection is the iOS default: `UITerminalView.usesInlineTextSelection`
starts true, and `+TouchGestures`, `+TouchSelection` and `+TouchMenu` own
direct-touch selection. Long press (0.7 s) selects the word under the finger,
a drag before the lift extends it, and the lift presents a native
`UIEditMenuInteraction`; over blank cells it presents the menu alone.
Double/triple taps select a word/row, and a
single tap clears selection or dismisses its menu; otherwise it opens the
http or https link under it, or sends the terminal click before toggling the
keyboard, including in mouse-captured TUIs.
One-finger pans extend an active selection around a fixed endpoint; two-finger
pans scroll local history using `scrollToRow`, without reporting mouse events.
`TouchSelectionState` owns this state. Selection reads exact screen cells and
paints an overlay; it never synthesizes mouse drags. Copy clears the selection.
A drag past the top or bottom edge scrolls the viewport a row per tick
(`startTouchSelectionScrolling`); when the selection goes — copied, tapped
away, invalidated by output — `dismissTouchSelection` puts the viewport back
where the selection began (`viewportBeforeSelection`, the bottom when it began
there), but only while it still sits on the row the drag left it
(`autoscrolledOffset`): a viewport the user scrolled since stays put, and the
scroll gestures dismiss with `restoringViewport: false`. Left in history, the
terminal's live rows were off screen after every selection that dragged up.
Every UIKit copy — the touch selection, the menu's Copy over Ghostty's own
(pointer) selection, and ⌘C over either, which is taken before Ghostty's
binding sees it — goes through `TerminalCopyText.clean`: trailing blanks off
every line, and at most the selection's start column of leading spaces off
every line after the first. A TUI that lays out its own lines (Claude Code)
pads each row to paint its background, starts the next with a gutter, and
moves between rows with the cursor, so no soft-wrap mark exists to join them
by; read verbatim, every copied line carried that padding. The overlay draws
each row only over its occupied cells (`textCells(inRow:)`, cached per row in
`TouchSelectionState.rowTextCells` and dropped at each re-validation), so
what is highlighted is what a copy keeps.
UIKit owns menu folding, overflow and expansion. Preserve its supplied AutoFill
menu; override the independent `touchMenuItems(for:)` and
`touchSelectionMenuItems(for:)` methods before/after selection. Like the AppKit
menu hook, each returns default actions that the host can localize by identifier
(`terminal.openLink`, `terminal.copy`, `terminal.paste`, `terminal.select`,
`terminal.selectAll`) and
extend. The contexts carry `systemMenuItems`, and the default return values include
those system menus after the terminal actions. The host's final return value is
presented as-is; the wrapper does not append AutoFill again. Preserve returned
elements unchanged; the host owns grouping, ordering and separators. Paste remains
on `pasteFromPasteboard`. While a selection is active the menu targets the
whole highlight plus both handles (`touchMenuTargetRect`, the edit-menu
delegate's `targetRectFor`), so UIKit places it clear of the selection —
pointed at the touch it covered the lower handle and nothing could drag it.
While a finger drags a handle, or a one-finger pan or held long press extends
the selection, the system loupe (`UITextLoupeSession`, iOS 17+, not visionOS)
magnifies the moving endpoint (`+TouchSelectionLoupe`); the endpoint is the
bound the drag carried away from `pivot`. `usesTouchSelectionLoupe` turns it off and
`touchSelectionLoupeCaretRect(forEndpointCell:isStart:)` shapes the caret it
tracks; both are `open` in the class body. The default menu titles (Open
Link, Copy, Paste, Select, Select All, and AppKit's Copy) come from
`Resources/Localization/<lang>.lproj/Localizable.strings` through
`String(localized:bundle: .ghosttyTerminal)`,
in the 18 languages `TerminalLocalizationTests` lists; a new title gets every
one of them. A host app must declare its localizations or set
`CFBundleAllowMixedLocalizations` for the titles to follow the user's
language: otherwise the system resolves the package bundle to the app's own
languages, English alone (both examples set the key). The tables are
compiled from `Localization/Localizable.xcstrings` by
`Script/generate-localizations.sh` and committed; edit the catalog, run the
script, commit both (pr.yml fails on stale tables). **Never put an
`.xcstrings` file back into a target**: swiftbuild compiles it with
`xcstringstool`, which only Xcode.app carries, so the package stopped
building on the Command Line Tools (#81). SwiftPM's native build system
lowercases the folder names (`zh-hans.lproj`); Foundation matches languages
case-insensitively, and so does the test. The example UI tests cover
the gesture and menu contracts.

Setting `usesInlineTextSelection = false` opts out of touch selection
entirely: the tap recognizers are disabled, the long-press recognizer never
begins (`gestureRecognizerShouldBegin`), the scroll pan takes one finger,
and a single tap is the tap candidate in `touchesEnded`, opening a link or
clicking and toggling the keyboard as above. There is no fallback UI. Mac Catalyst keeps its pointer
selection path; the property stays false there and setting it does nothing.

The earlier long-press flow that handed a viewport snapshot to a host sheet
was removed, a breaking change: `TerminalTextSelectionRequest`,
`TerminalSurfaceTextSelectionRequestDelegate`,
`TerminalViewState.onTextSelectionRequest` and the internal
`TerminalSelectionAnchor` no longer exist. `TerminalSurface.quicklookWord()`
and `InMemoryTerminalSession.readViewportText()` remain.

In iPhone UI tests, synthesize ordinary terminal taps as explicitly short presses and verify `hasKeyboardFocus` before `typeText`; a loaded hosted runner can stretch `tap()` long enough to miss the tap recognizers' timing. Keep the ordinary XCTest tap and typing path on iPad, where short presses do not reliably publish keyboard focus through accessibility.

### Manifest Sync

Generated configs live in `TerminalController.managedConfigDirectory`
(`<tmp>/<host bundle identifier>/ghostty-config-<UUID>.conf`, with the
process name as the fallback for an unbundled host). Controllers remove their
files on replacement and destruction. A host can clear the directory before
creating controllers and on termination to recover leftovers from force-quits;
never clear it during a live controller's use. The old loose files in shared
tmp have no host identity, so the library does not sweep them across apps.

When changing SwiftPM products, targets, or test dependencies, update all three together:

- `Package.swift` — production manifest (remote XCFramework URL + checksum)
- `Package.local.swift` — local development (path-based binary target,
  `BinaryTarget/GhosttyKit.xcframework`)
- `Package.swift.template` — CI template with `__DOWNLOAD_URL__` / `__CHECKSUM__` placeholders

`Script/build-manifest.sh <zip> <url>` renders `Package.swift` from the
template (release.yml and `build.sh --download-url` both call it), so an edit
made only to `Package.swift` is lost at the next release. release.yml also
copies `Package.local.swift` over `Package.swift` to run the test matrix, so
the two must describe the same targets.

While the checked-in manifest still points at a binary that predates
`ghostty_surface_read_link`, `readLink(at:)` returns nil there. The local
manifest and the release template define `GHOSTTY_HAS_READ_LINK` for the
source-built binary. Source Build checks the exported symbol on every slice
and runs `TerminalReadLinkTests` against its macOS slice with the local
manifest. The test report must include a passing scale-two lookup case,
which is only compiled with that define. PR Build & Test checks the fallback
on the previous public binary. The generated release manifest enables the
lookup after the updated XCFramework is published.

### Release Versioning

Two release tracks, decoupled since 1.4.0:

- **`upstream.<sha12>` tags own the XCFramework.** Ghostty is pinned to a
  *commit*, not a release: `Ghostty.ref` (repo root, one line, a full
  lowercase sha) names it, and the "Build Upstream XCFramework" workflow
  (build.yml, dispatch-only) checks the sha resolves exactly on
  ghostty-org/ghostty, builds all targets with Zig, and publishes
  `GhosttyKit.xcframework.zip` on the `upstream.<first 12 hex of the sha>`
  release (it exits early if that tag already exists). Upstream tags
  rarely, and a release pin kept us off the fixes on main while still
  taking upstream's regressions with each bump; a commit pin is what we
  can actually choose. There is no `Ghostty.version` any more — the
  `upstream.1.3.1`, `upstream.1.3.1-2` and `upstream.1.3.1-3` releases
  predate the switch and stay as they are. Patches in `Patches/ghostty/`
  target the pinned commit; the "Source Build" workflow (source-build.yml)
  rebuilds every target on a PR that touches `Ghostty.ref`, `Patches/`,
  `Script/apply-patches.sh`, `Script/build-ghostty.sh`,
  `Script/prepare-zig-lib.sh`, or `Script/support/`. When bumping, keep the Zig version pinned in build.yml
  *and* source-build.yml (0.17.1 today) in sync with the pinned upstream's
  `minimum_zig_version` (build.zig.zon) — and re-diff `Patches/zig/` against
  the new std, since `prepare-zig-lib.sh` looks the patch up by exact Zig
  version. **`Ghostty.build`** is the asset revision for one pinned
  commit: `Script/storage-tag.sh` turns sha + build into the storage tag
  (`upstream.<sha12>` for build 1 or no file, `upstream.<sha12>-2` from 2
  on), and both build.yml and release.yml read it from there. Bump it when
  the patch stack or the target set changes without a Ghostty bump —
  build.yml exits early on an existing tag, so nothing else republishes
  the asset; delete it again on the next `Ghostty.ref` bump. A new pin's
  storage tag does not exist until build.yml has run for it, and
  release.yml refuses to cut a package until it does. The iOS and visionOS slices build against a
  patched Zig std when `Patches/zig/` carries a patch for the Zig on PATH
  (`Script/prepare-zig-lib.sh` — a copy under the build cache exported as
  `ZIG_LIB_DIR`; the toolchain itself is never edited). Zig 0.17.1 needs
  none (0.17.0 did: its `Io.Threaded` did not compile for those tags, and
  upstream no longer builds for iOS, so only our Source Build catches such a
  regression). Zig 0.16 also renamed Mac Catalyst from
  `*-ios-macabi` to `*-maccatalyst`, its own OS tag — `0016-maccatalyst.sh`
  and `0017-zig-pkg-apple-targets.sh` give it the iOS arms in Ghostty and
  in the Zig packages (libxev, aro) under `<source>/zig-pkg/`.
- **Bare semver tags (1.4.0+) are Swift package releases** and follow their
  own sequence, independent of upstream's. Since 2.2.2026100302 the
  version is `<major.minor>.<UTC YYYYMMDD><NN>` (`2.2.2026100401`): the
  patch is the release date plus that day's two-digit revision, 01 first,
  so a `from:` pin takes every weekly release, a day can hold several
  releases without borrowing tomorrow's date, and major.minor moves only
  when someone passes a version by hand. From 1.5.2 through 2.2.20261003
  the patch was the bare date (`1.5.20260903`), and a second release on
  one day took the latest patch + 1, so those can read a day or two ahead
  of the calendar; release.yml counts a bare-date patch as that day's 01.
  Every version from now on keeps all ten digits: a bare date would sort
  below an earlier day's dated revision. The "Release Package"
  workflow (release.yml, dispatch; `package_version` optional, derived
  from the latest tag when empty) never runs Zig: it refuses a version
  that is not newer than the latest semver tag, requires the storage
  release from `Script/storage-tag.sh` to exist, renders `Package.swift`
  against its asset, runs `Script/test.sh` and `swift test` through
  `Package.local.swift`, commits the manifest, tags, and runs
  `Script/verify-release.sh <package_tag> <upstream_tag>` to check the
  manifest's URL and checksum against the asset the tag serves. A
  Swift-only change releases in minutes. **The "Weekly Upstream" workflow
  (weekly.yml, Monday 02:00 UTC or dispatch) chains the whole thing**: it
  pins `Ghostty.ref` to upstream main's head (dropping `Ghostty.build`),
  pushes that commit, then dispatches build.yml and release.yml in turn
  through `Script/dispatch-workflow.sh`, which waits for each run and
  fails with it — a pin that does not build stops the chain with main
  pointing at it and a red run to fix (usually a new `-vN` patch variant,
  see `Patches/ghostty/README.md`, or a Zig bump when upstream's
  `minimum_zig_version` moved). The release step is skipped when main has
  not moved since the latest package tag.
  **Never push a bare semver tag by hand**: nothing but release.yml checks
  a manifest against its asset before tagging, and a hand-pushed tag gets
  no GitHub release (1.4.8, 1.4.9 and 1.4.12 were pushed that way; their
  releases were created after the fact once their manifests had been
  verified). `Script/audit-releases.sh` walks every 1.4.0+ tag and
  reports one with no release, no upstream URL/checksum, or a checksum
  its `upstream.*` asset does not carry — run it after any release
  activity, and before deleting a storage or upstream release.
- `storage.<package-version>` is the pre-1.4.0 legacy layout; those
  releases were built from upstream *main* snapshots (e.g. storage.1.3.2 ←
  ghostty commit 35e1a016, 2026-07), not from the similarly numbered
  upstream tags.
- Before deleting a storage or upstream release, repoint every live manifest that references it to an available compatible asset; otherwise package resolution fails before any build starts.
- Do not publish arm64e slices until the Zig compiler supports Apple's complete arm64e pointer-authentication ABI; never synthesize an architecture by rewriting Mach-O metadata or patching selected ABI boundaries.

## Swift Code Style

- **Per-concern view state structs**: the platform views (`UITerminalView` /
  `AppTerminalView`) keep no loose stored properties. Each concern's mutable
  state is a struct defined in the `+Xxx` extension file that owns the
  behavior (UIKit: `HardwareKeyboardState` and `SoftwareKeyboardState` in
  `+Keyboard`, `PointerInteractionState` and `MomentumScrollState` in
  `+Interaction`, `SystemScrollState` in `+SystemScroll`, `FontZoomState` in
  `+PinchZoom`, `FocusBridgeState` in
  `+Lifecycle`, `TextInputBridgeState` in `+UITextInput`; AppKit:
  `KeyEchoState` and `PointerSelectionState` in `+Input`, `FocusBridgeState`
  in `+Lifecycle`, `DirectTouchState` in `+DirectTouch`); the root class declares only `var xxx: XxxState = .init()`
  lines — the storage must live in the class because extensions cannot add
  stored properties. Lazy objects that need `self` (`inputHandler`,
  `terminalInputAccessory`) and reference-type helpers
  (`TerminalStickyModifierState`) stay in the class; constants are
  `static let`s in the extension that uses them; anything derivable from
  other state is a computed var, never stored.
- **4-space indentation**, opening brace on same line
- PascalCase types, camelCase properties/methods
- PascalCase files for types, `+` for extensions (e.g., `AppTerminalView+Input.swift`)
- **ObservableObject/@Published** for SwiftUI state that must support iOS 15 / Mac Catalyst 15
- **Swift concurrency**: async/await, Task, actor, @MainActor
- Early returns, guard statements, single responsibility per type/extension
- Value types over reference types, composition over inheritance
- Dependency injection over singletons
- Avoid protocol-oriented design unless necessary
- Split files frequently — keep files small and focused (~40-100 lines typical)
- Don't extract methods unnecessarily — avoid premature abstraction

## Shell Script Style

- Failure handling: `set -euo pipefail` in every script
- Two shebang/prefix conventions exist, by lineage: the build and release
  pipeline (`build.sh`, `Script/build*.sh`, `merge-xcframework.sh`,
  `test*.sh`, `verify-*.sh`) is `#!/bin/bash` with `[*]` progress and `[!]`
  failure; the repo-maintenance scripts (`apply-patches.sh`,
  `generate-themes.sh`, `audit-releases.sh`) are `#!/bin/zsh` with `[+]`
  success and `[-]` failure. Match the file you are editing; use zsh and
  `[+]`/`[-]` for a new standalone script
- Scripts `cd "$(dirname "$0")/.."` to the repo root first; most then
  refuse to run unless the `.root` marker file is there
- Minimal comments, no color output, assume tools available
- Don't add if-checks when pipefail handles failures

## GhosttyKit Design Requirements

### Wrapper Design

- GhosttyTerminal must expose **all** functionality from `ghostty.h`
- Clean Swift APIs mapping to C API: config, app lifecycle, surfaces, input, clipboard, inspector, splits, mouse, IME, text selection
- Proper Swift patterns: enums for C enums, structs for C structs, closures for callbacks
- Known gaps today: the inspector is compiled out of the shipped library
  (`Patches/ghostty/0007-disable-inspector.sh`), so `ghostty_inspector_*`
  and `ghostty_surface_inspector` are deliberately unbound; the
  `ghostty_surface_split*` family, `ghostty_app_key*`,
  `ghostty_config_load_cli_args` / `ghostty_config_load_default_files` /
  `ghostty_config_load_recursive_files` (the controller only calls
  `ghostty_config_load_file` on its rendered config; `ghostty_config_get`
  is bound for `background` alone — `TerminalController.backgroundColor`)
  and `ghostty_surface_quicklook_font` have no Swift wrapper yet. The
  smooth-scroll functions `0022` and `0023` add are bound internally only
  (`TerminalSurface+SmoothScroll.swift`): a surface that moves by the pixel
  needs something to bring it back to a row, and that is the views'
  settler

### Example App Requirements

- Two apps: `Example/GhosttyTerminalApp` (macOS 13+, AppKit,
  `Entitlement.entitlements` = app-sandbox + user-selected read-only) and
  `Example/MobileGhosttyApp` (iOS 16+, iPhone and iPad, Catalyst enabled,
  sandboxed by the platform); each has a `*UITests` target, and ui-tests.yml
  runs them on PRs as four jobs (iPhone and iPad simulators, Mac Catalyst,
  macOS AppKit). The simulator jobs run `Script/test-ui-simulator.sh
  <iPhone|iPad> <result-prefix>` — run the same script locally. It creates a
  throwaway simulator and pins its settings first (English, the US QWERTY
  keyboard alone, no autocorrection, prediction, smart punctuation or
  slide-to-type tip; and "Paste from Other Apps" allowed through the
  simulator's TCC database, since the paste prompt is a remote alert XCTest
  cannot tap), because a Chinese host or a Pinyin keyboard changes
  the keys and menu titles the tests look for; the tests also launch the
  app with `-AppleLanguages (en)`. It runs the suite with inline selection
  off (`LIBGHOSTTY_INLINE_SELECTION=0`, which launches the app with
  `--no-inline-selection`), then on, then each test that presses XCTest's hardware keyboard
  (`HARDWARE_KEY_TESTS`) alone on a fresh boot: after one hardware key
  press the software keyboard stays hidden for the rest of the boot, and
  every later software-keyboard test fails. A new test that calls
  `typeKey` belongs in that list. Long presses use `longPressDuration` (1.2 s): at 0.8 s, so close to the
  recognizer's 0.7 s, a loaded iPad runner ended one as a single tap. An
  iPad simulator can start with only the accessory bar up, as if a hardware
  keyboard were attached, until XCTest first types; `requireSoftwareKeyboard`
  types a space and deletes it to bring the keys up, because a tap toggles
  the focused terminal's keyboard away. On the Mac (AppKit and Catalyst) a
  drag is `click(forDuration:thenDragTo:)`: since Xcode 27,
  `press(forDuration:thenDragTo:)` plays a touch digitizer gesture there, so
  it resizes no window and selects nothing. iOS touch drags keep `press`.
  Whether the AppKit app hid is asked of `NSRunningApplication.isHidden`,
  not `isHittable`: a hidden app's hit test lands on the app behind it, and
  with another terminal there XCTest fails resolving the hit
- Apps run in **App Sandbox** (`ENABLE_APP_SANDBOX = YES` in both projects)
  — must NOT spawn subprocesses (non-negotiable)
- Use simulated terminal IO with the real GhosttyTerminal surface/view layer:
  both apps drive ShellCraftKit's `defaultSandboxShell` through a
  `ShellSession` and hand `backend: .inMemory(shellSession.terminalSession)`
  to the surface, which the controller maps to
  `GHOSTTY_SURFACE_IO_BACKEND_HOST_MANAGED`; never `.exec`, and never
  disable the sandbox for a PTY workaround
- Keep the simulated shell in ShellCraftKit, separate from the
  GhosttyTerminal integration in the view controllers
