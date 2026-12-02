# GhosttyKit

Swift Package wrapping [Ghostty](https://ghostty.org)'s terminal emulator library for Apple platforms.

> Pre-built `libghostty` static library distributed as an XCFramework binary target.

## Platforms

- macOS 13+
- iOS 15+
- Mac Catalyst 15+
- visionOS 1+

Requires Swift 6.2 (Xcode 26 or later). The package builds in the Swift 6
language mode.

## Products

| Library           | Description                                                                     |
| ----------------- | ------------------------------------------------------------------------------- |
| `GhosttyKit`      | Re-exports the libghostty C API (`ghostty.h`)                                   |
| `GhosttyTerminal` | Swift wrapper — native views, SwiftUI integration, input handling, display link |
| `GhosttyTheme`    | 485 terminal color themes from [iTerm2-Color-Schemes](https://github.com/mbadolato/iTerm2-Color-Schemes) (MIT License) |
| `ShellCraftKit`   | Sandboxed shell emulation framework (depends on GhosttyTerminal)                |

## Installation

```swift
dependencies: [
    .package(url: "https://github.com/Lakr233/libghostty-spm.git", from: "1.5.2"),
]
```

Then add the product you need:

```swift
.target(
    name: "YourTarget",
    dependencies: [
        .product(name: "GhosttyTerminal", package: "libghostty-spm"),
    ]
)
```

## Usage

Start from the example apps:

- `Example/GhosttyTerminalApp/` — macOS AppKit demo with delegate callbacks
- `Example/MobileGhosttyApp/` — iOS UIKit demo with keyboard, safe area, themes, and text selection

### SwiftUI (iOS 15+ / macOS 13+ / Mac Catalyst 15+ / visionOS 1+)

```swift
import SwiftUI
import GhosttyTerminal

struct ContentView: View {
    @StateObject private var terminal = TerminalViewState()
    private let session = InMemoryTerminalSession(
        write: { data in
            // Handle bytes produced by the terminal.
        },
        resize: { viewport in
            // Keep your host backend in sync with the terminal grid.
        }
    )

    var body: some View {
        TerminalSurfaceView(context: terminal)
            .navigationTitle(terminal.title)
            .onAppear {
                terminal.configuration = TerminalSurfaceOptions(
                    backend: .inMemory(session)
                )
            }
    }
}
```

A host that keeps several surfaces mounted at once (tabs hidden behind
`opacity(0)`) sets `terminal.isSurfaceVisible = false` on the hidden ones.
The surface keeps its grid, scrollback, and session; only rendering stops.

### UIKit / AppKit

```swift
import GhosttyTerminal

let terminalView = TerminalView(frame: .zero)
terminalView.delegate = self
terminalView.controller = TerminalController(configFilePath: path)
terminalView.configuration = TerminalSurfaceOptions(
    backend: .inMemory(session)
)
```

`TerminalView` is a type alias that resolves to `UITerminalView` (iOS/Catalyst) or `AppTerminalView` (macOS).

### Keys and Pasted Text

`TerminalViewState` and `TerminalView` expose the same two input paths, and
they are not interchangeable:

```swift
terminal.sendKey(.enter)                         // Press and release a key.
terminal.sendKey(.c, modifiers: .ctrl)           // Ctrl+C.
terminal.sendKey(TerminalKeyPress(typing: "C")!) // c with Shift, from the US layout.
terminal.paste(text: "ls -la")                   // A paste, not keystrokes.
```

`sendKey(_:)` is the key path (also on `TerminalSurface`): `TerminalKey`
mirrors every libghostty key, the press is encoded the way the program's key
mode expects, and a release follows. `paste(text:)` is the text path: a
program that enabled bracketed paste receives it framed as a paste, so a `\r`
in it is a pasted character, not Enter. `paste(text:)` is the only name the
text path answers to on all three: 2.0.0 removed `TerminalViewState.send(_:)`,
`AppTerminalView.sendText(_:)` and the `TerminalSurface.sendText(_:)`
primitive, because none of them ever sent keystrokes and the names said
otherwise.

### Prompt and Scrollback Navigation

`TerminalViewState`, `TerminalView`, and `TerminalSurface` expose the same
programmatic navigation APIs:

```swift
terminal.jumpToPrompt(by: -1) // Previous prompt.
terminal.jumpToPrompt(by: 1)  // Next prompt.
terminal.scrollToRow(0)        // First absolute scrollback row.
```

Prompt navigation requires [shell integration](https://ghostty.org/docs/features/shell-integration),
which records prompt boundaries. The package bundles its own MIT-licensed
bash and zsh integration (OSC 133 prompt marks, OSC 7 working directory,
OSC 2 title, cursor shape) under `Resources/Ghostty/shell-integration`, and
the `.exec` backend injects it the way upstream Ghostty does; upstream's own
scripts are GPLv3 and are deliberately not shipped. Other shells get no
automatic integration. A host-managed backend must preserve or emit
equivalent OSC 133 prompt markers. Arbitrary Ghostty actions remain available
through `performBindingAction(_:)`.

### Pasting and Dropping Files

A paste reads the pasteboard the way Ghostty's macOS app does: URLs first —
a file URL as its shell-escaped path, any other URL verbatim — then the
string. A file copied in Finder or Files therefore pastes its path, never the
display name that sits beside it on the pasteboard. On iOS and Mac Catalyst,
image or document data with no path of its own (a screenshot, a photo, a file
copied out of Files) is written to a file first and the file's escaped path is
pasted.

Ghostty asks the host before a protected clipboard operation — a program
reading the clipboard through OSC 52, writing it when `clipboard-write = ask`,
or a paste that paste protection flagged — through
`TerminalViewState.onClipboardConfirmationRequest` (a delegate adopts
`TerminalSurfaceClipboardConfirmationDelegate`); the host presents the request
and answers `respond(allow:)`. While the hook is `nil`, a program's read or
write is denied silently and a paste the user started is allowed. A drop goes
through paste protection too, and `pasteWithProtection(text:)` gives a host's
own untrusted text the same check; `paste(text:)` sends without asking.

Dropping onto the terminal works the same way on iOS and Mac Catalyst: files
and images are copied into the staging directory and their escaped paths are
pasted; a dropped folder, link, or text pastes as text. Everything a drop
delivers travels the text path, like a paste — never as keystrokes.

Staged files live under `TerminalFileStaging.directory`, a `ghostty-paste`
folder in the app's temporary directory by default. A host whose shell cannot
read the app container points it somewhere both can reach before the first
paste or drop. Files stay until `TerminalFileStaging.staleFileAge` (24 hours)
has passed — swept whenever a new file is written, or on
`TerminalFileStaging.removeStaleFiles()`. A host calls
`TerminalFileStaging.removeAllFiles()` once no shell can reach the staged
files — its last shell ended, or the app is quitting together with its shells.

```swift
// A host that ends every shell when it quits.
func applicationWillTerminate(_: UIApplication) {
    endAllSessions()
    TerminalFileStaging.removeAllFiles()
}
```

### Opening Links

A cmd-click on a link reaches the host through
`TerminalViewState.onOpenURL` (a delegate adopts
`TerminalSurfaceOpenURLHandlingDelegate`). Return `true` when the host opened
the link, `false` to leave it to Ghostty's own opener. On macOS that opener
refuses every link found in the terminal — a URL detected in the text
(`kind == .unknown`) as much as an OSC 8 hyperlink (`.osc8`), the kind that
programs such as Claude Code print — and opens only the files Ghostty writes
itself (`.text`, `.html`); on iOS it opens nothing. So a host that wants links
to open sets the hook and applies its own policy to them. A `.unknown` link is
whatever the text matched, and may be a file path rather than a URL:

```swift
state.onOpenURL = { url, _ in
    guard let url = URL(string: url),
          ["http", "https", "mailto"].contains(url.scheme?.lowercased())
    else { return false }
    NSWorkspace.shared.open(url)
    return true
}
```

Hosts with their own interaction can call `readLink(at:)` on
`TerminalSurface`, `UITerminalView`, or `AppTerminalView`. The lookup
returns the OSC 8 destination or Ghostty's text match and its source.
It respects soft wraps and declines ambiguous text matches at a hard right
edge. It leaves selection and pointer state alone and sends no terminal
input. The host decides when to use the result, including while a program
is tracking the mouse, and validates the target before opening it.

On iOS a tap on an http or https link opens it without toggling the
keyboard; a tap elsewhere, a file path included, clicks and toggles the
keyboard as usual. Any link opens through the touch menu's Open Link, or
with a tap while ⌘ is armed on the keyboard bar or held on a hardware
keyboard. A tap finds a link's URL through Ghostty's link preview, so with
`link-previews = false` only the menu and ⌘ open links, and with
`link-previews = osc8` a tap opens only OSC 8 hyperlinks.
Hosts can override `UITerminalView.openWebLinkFromTap(at:)` to supply their
own policy for these taps. Returning false keeps the usual click and
keyboard behavior. Command taps and the Open Link menu use their usual paths.
The hook also receives eligible taps when a program tracks the mouse.
The default leaves those taps to the program.

`TerminalViewState.onHoverLink` hears the link before the click: the URL of
the highlighted link under the pointer (Cmd held, by default), an OSC 8
hyperlink's URI whatever text it shows, and `nil` as the pointer leaves it.
It is called before the `sendMousePos` that found the link returns, so a host
that moves the pointer itself can ask which link is under a point. Ghostty
calls it while it works on the surface: use the URL it hands over, and wait
for the next main-queue turn before reading the surface back.

### Searching Scrollback

Ghostty's own search covers the screen and the scrollback. Drive it with
binding actions — `search:<needle>` (an empty needle stops it),
`navigate_search:next` and `:previous`, `end_search` — and hear what it finds
through `TerminalViewState.onSearch` (a delegate adopts
`TerminalSurfaceSearchDelegate`). Matching is a substring that ignores ASCII
case. Ghostty's own bindings for `start_search`, `search_selection` and
`end_search` arrive as `.started` and `.ended`, for the host to show or put
away its find bar.

```swift
state.onSearch = { event in
    switch event {
    case let .started(needle): findBar.show(needle)
    case .ended: findBar.hide()
    case let .total(count): findBar.total = count
    case let .selected(index): findBar.selected = index
    }
}
_ = state.performBindingAction("search:\(query)")
_ = state.performBindingAction("navigate_search:next")
```

Counts and selections come from Ghostty's search thread, on a later
main-queue turn, one call per report. For a moment after a new `search:` they
can still belong to the previous needle; the new search reports
`.selected(nil)` before it counts again.

### Surface Snapshots and Host View Subclasses

`TerminalView.snapshotImage()` renders the surface's current on-screen
contents into a `UIImage`/`NSImage`, and
`TerminalViewState.attachedPlatformView` hands the presenting view to hosts
that hold only the state. On UIKit the snapshot is a render-server pass
(`drawHierarchy`), so the Metal layer's presented frame is included; on AppKit
it is `cacheDisplay`, best-effort for Metal content.

Hosts that need their own view behavior — an interaction lock, custom hit
testing, a keyboard policy — set `TerminalViewState.makePlatformView` to
return a `TerminalView` subclass before the surface first appears; the
SwiftUI representable instantiates it instead of the base class. Policy
belongs in such a subclass, never in the byte stream: output keeps flowing
and rendering regardless. The overridable seams are everything UIKit/AppKit
give a view (`hitTest`, `canBecomeFirstResponder`) plus
`UITerminalView.toggleSoftwareKeyboard()`, which a clean tap calls after its
click has been sent — override it to keep a tap from raising or dismissing
the software keyboard.

On iOS, inline touch selection is on by default (`usesInlineTextSelection`;
Mac Catalyst uses pointer selection instead). A single tap first clears an active selection
or dismisses an open edit menu. On an http or https link it opens the link.
Otherwise it sends the terminal click and toggles the software keyboard,
including in mouse-reporting applications.
Double/triple taps select a word/row. A long press selects the word under
the finger, a drag before the lift extends the selection and the lift opens
the edit menu; over blank cells a long press opens the edit menu alone.
Those gestures do not also toggle the keyboard. Pinch zoom stays available.
Hosts should not add a second tap-to-focus handler around the terminal view.
Set `usesInlineTextSelection = false` to turn touch selection off; a tap then
only opens a link, or clicks and toggles the keyboard. The long-press
viewport-snapshot sheet (`TerminalTextSelectionRequest`,
`TerminalSurfaceTextSelectionRequestDelegate`,
`TerminalViewState.onTextSelectionRequest`) has been removed.

On a Mac with a touch display (macOS 27, or a Sidecar iPad), one finger
scrolls with a glide after the lift and two fingers pinch the font size, in
both the AppKit view and the Mac Catalyst one. The mouse
and the trackpad behave as before, and a trackpad pinch is left to the host.

## Notes

- `TerminalViewState` is the SwiftUI state container.
- `TerminalView` is the UIKit/AppKit view typealias.
- `TerminalController` owns app lifecycle, config resolution, themes, and surface creation.
- `InMemoryTerminalSession` provides the host-managed backend used by the sandboxed example apps.
- `GhosttyThemeCatalog` exposes bundled iTerm2 color schemes.

## Building from Source

The package downloads a pre-built XCFramework. To rebuild libghostty from the Ghostty source:

```bash
# Requires: zig (CI builds with 0.17.1 — the pinned upstream's minimum_zig_version)
./build.sh
./build.sh --platforms macos,ios --source /path/to/ghostty --skip-tests
```

`build.sh` forwards to `Script/build.sh`. Without `--source` it clones Ghostty
into `References/ghostty-upstream`; `--ref` checks out a tag or commit there
(`Ghostty.ref` is the commit the shipped asset was built from). It applies the
patches in `Patches/ghostty/`, builds each platform group (`macos`, `ios`,
`maccatalyst`, `visionos` by default; macOS, Catalyst, and simulator slices
are arm64 and x86_64), assembles `BinaryTarget/GhosttyKit.xcframework` and
`build/GhosttyKit.xcframework.zip`, and runs `Script/test.sh` and `swift test`
against the result unless `--skip-tests` is given. `Package.local.swift`
points the binary target at that local `BinaryTarget/` build; `--download-url`
regenerates `Package.swift` from `Package.swift.template` for an uploaded zip.

The `ios` and `visionos` groups build against a patched copy of the Zig
standard library when `Patches/zig/` holds a patch for the Zig on PATH (staged
under `build/cache` by `Script/prepare-zig-lib.sh`; the toolchain itself is
never modified). Zig 0.17.1 needs none; 0.17.0 did. Xcode 27 needs the Metal toolchain
component installed (`xcodebuild -downloadComponent MetalToolchain`). An SDK
overlay script lived under `Script/support/` for Zig 0.15.2, which could not
link its build runner against that SDK; 0.16 does it unaided, so the script
was removed.

## Versions

Pin `1.5.2` or later (`from: "1.5.2"`). The `1.4.0` … `1.4.13` and `1.5.0`
tags and releases were withdrawn and no longer exist; `1.5.1` is the
oldest live tag on this track and the first with visionOS slices. Versions
since `2.2.2026100302` are `<major.minor>.<UTC YYYYMMDD><NN>`
(`2.2.2026100401`), where `NN` counts that day's releases from `01`;
from `1.5.2` through `2.2.20261003` the patch was the bare date
(`1.5.20260903`). In both, a
release lands every week with Ghostty pinned to upstream main's head of
that Monday (`Ghostty.ref`, a commit rather than a release, because
upstream tags rarely and main carries the fixes we need), the date leads the
patch number so a `from:` pin takes each one, and major.minor moves only
for a breaking change to this package's API. Package tags are cut by the
"Release Package" workflow only; `Script/audit-releases.sh` checks every
tag's manifest against the asset it downloads.

`upstream.<sha12>` releases carry the XCFramework built from that Ghostty
commit (`upstream.<sha12>-<N>` when the same commit was rebuilt with a
changed patch stack or target set — `Ghostty.build` holds `N`). The older
`upstream.1.3.1`, `upstream.1.3.1-2` (the first asset with visionOS slices)
and `upstream.1.3.1-3` were named after the upstream release instead; each
package tag's `Package.swift` downloads one of these. Those and the still
older `storage.*` tags are XCFramework assets, not package versions. SPM
should not depend on them.

## Trimmed Build

The bundled `libghostty` is a trimmed build optimized for sandboxed, embedded use on Apple platforms.

| Component                        | Upstream Ghostty | libghostty-spm   | Reason                                                                                                                                                |
| -------------------------------- | ---------------- | ---------------- | ----------------------------------------------------------------------------------------------------------------------------------------------------- |
| Terminal emulation core          | Yes              | Yes              | Full VT parser, state machine, grid — retained                                                                                                        |
| Metal renderer                   | Yes              | Yes              | GPU rendering via CAMetalLayer / IOSurface — retained                                                                                                 |
| Font rasterization & shaping     | Yes              | Yes              | CoreText font backend — retained                                                                                                                      |
| Configuration system             | Yes              | Yes              | All terminal config options — retained                                                                                                                |
| Input handling (key, mouse, IME) | Yes              | Yes              | Full keyboard/mouse/touch/IME pipeline — retained                                                                                                     |
| Text selection & clipboard       | Yes              | Yes              | Selection, copy/paste APIs — retained                                                                                                                 |
| Custom shaders (GLSL)            | Yes              | **No**           | `glslang` and `spirv-cross` removed (`-Dcustom-shaders=false`). Shadertoy/post-processing shaders are a desktop feature unnecessary for embedded use. |
| Terminal inspector (ImGui)       | Yes              | **No**           | `dcimgui` removed (`-Dinspector=false`). Debug inspector UI replaced with no-op stubs.                                                                |
| Sentry crash reporting           | Yes              | **No**           | Disabled (`-Dsentry=false`).                                                                                                                          |
| Native app runtime               | Yes              | **No**           | Cocoa/GTK/Wayland app shell disabled (`-Dapp-runtime=none`). The host app provides its own runtime.                                                   |
| Standalone executable            | Yes              | **No**           | No terminal `.app`, CLI binary, or upstream xcframework emitted (`-Demit-exe=false`, `-Demit-macos-app=false`, `-Demit-xcframework=false`).           |
| Documentation generation         | Yes              | **No**           | Skipped (`-Demit-docs=false`).                                                                                                                        |
| Frame data generator             | Build-time tool  | **Pre-compiled** | `framedata.compressed` shipped pre-built; framegen C tool dependency removed.                                                                         |
| Host-managed I/O backend         | No               | **Added**        | New `GHOSTTY_SURFACE_IO_BACKEND_HOST_MANAGED` for non-PTY, sandbox-safe terminal I/O.                                                                 |
| iOS Metal rendering fixes        | No               | **Added**        | IOSurface +1px tolerance, synchronous present, 64-byte row alignment for iOS.                                                                         |
| iOS platform fixes               | No               | **Added**        | Deployment target lowered to 15.0, private window blur API removed, kqueue fix for simulator.                                                        |
| macOS Metal texture storage      | No               | **Added**        | Shared textures on iOS and Apple GPUs, managed on Intel/AMD macOS GPUs.                                                                              |
| libc++ availability              | No               | **Added**        | Zig's libc++ headers built with Apple availability annotations; `__libcpp_verbose_abort` shipped in the archive so apps launch below iOS 16.3 / macOS 13.3. |
| Scroll remainder fix             | No               | **Added**        | Wheel scrolling keeps its sub-row remainder instead of zeroing it.                                                                                   |
| History replay                   | No               | **Added**        | `ghostty_surface_write_buffer_replay` feeds reconstructed history through the parser with terminal protocol responses suppressed.                     |
| Pixel smooth scrolling           | No               | **Added**        | Opt-in per surface: a precision scroll moves the picture by the pixel instead of a row at a time; the views settle on a whole row when it stops.      |

## License

MIT License. See [LICENSE](LICENSE) for details.

The bundled `libghostty` binary is built from [Ghostty](https://ghostty.org), MIT License, Copyright (c) 2024 Mitchell Hashimoto, Ghostty contributors.

XCFramework builds made with these scripts carry notices in each slice's
`Headers/Licenses/`: Ghostty's license and root notice files in `ghostty/`,
this package's MIT license in `libghostty-spm/`, and a `manifest.json` that
names each one's origin, commit, tree and file hashes. Assets published
before that are left as they are.

- `ghostty/source.patch` is the difference between the pinned commit and the
  Ghostty checkout that was compiled: the `Patches/ghostty` stack as applied,
  with added files, minus anything Ghostty's own `.gitignore` covers. That
  leaves out the edits `0017` makes to the Zig packages under `zig-pkg/`, and
  the std patch in `Patches/zig` is applied to a copy of Zig's library, not
  to Ghostty; both are in this repository at the commit the manifest names.
- This package is named by its commit alone. Nothing from its checkout is
  copied in.
- The notices cover Ghostty and this package. The libraries and fonts Ghostty
  itself bundles (`src/build/SharedDeps.zig` at the pinned commit) are not
  covered; see their own licenses.
- A build fails if the Ghostty checkout changes while it compiles, and
  assembly refuses slices whose notices differ. A build on GitHub Actions
  also requires a public GitHub origin and a commit for both; a local build
  from a mirror or an extracted tarball records `null` for what it cannot
  name.

`Sources/GhosttyTerminal/Resources/terminfo/` is the `xterm-ghostty` terminfo entry compiled from Ghostty's `src/terminfo/ghostty.zig` (same MIT License and copyright).

`Sources/GhosttyTerminal/Resources/Ghostty/shell-integration/` is this package's own bash and zsh integration, MIT License, written from scratch — Ghostty's own bash and zsh integration scripts are GPLv3 and are not shipped. `bash/bash-preexec.sh` is vendored from [bash-preexec](https://github.com/rcaloras/bash-preexec), MIT License; see [LICENSE-bash-preexec.md](Sources/GhosttyTerminal/Resources/Ghostty/shell-integration/bash/LICENSE-bash-preexec.md).

`GhosttyTheme` color data comes from [iTerm2-Color-Schemes](https://github.com/mbadolato/iTerm2-Color-Schemes), MIT License; see [Sources/GhosttyTheme/LICENSE](Sources/GhosttyTheme/LICENSE).

## Sponsor

- [LookInside](https://lookinside-app.com/) helps you inspect a running iOS or macOS app UI from your Mac.
- This project is sponsored by AFK AI, INC.
