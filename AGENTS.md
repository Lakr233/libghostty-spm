# libghostty-spm

Commands:
- `swift build` / `swift test`
- `./Script/test.sh` (multi-destination Apple build matrix)
- `./Script/check-licenses.sh`
- `./Script/check-conventions.sh`
- `./Script/generate-localizations.sh --check`

Hard constraints:
- MIT package: never add GPL/LGPL files, code, or dependencies (audit upstream `SharedDeps.zig` on Ghostty bumps).
- Never hand-push semver tags; cut releases only via `release.yml`.

UI tests (`Example/*UITests`):
- Wait with `waitFor(_:timeout:read:until:)`, never a predicate expectation or a fixed sleep before the next step.
- On the simulators, wait for the keyboard before typing, tapping or reading a position (`waitForKeyboardFocus`, `toggleKeyboard`); it reads `terminal.focus`, what the example app says of its scene, focus and keyboard.
- Make every drag and pinch in `makeDrag { }`, which waits for SpringBoard. Drag with `dragFinger` where a test asks what the drag moved.
- Long-press with `longPress(in:at:)`. It and `dragFinger` read `terminal.touches`, what the example app got of the finger, and make the gesture again only when the simulator did not deliver it. Never judge that by what the terminal did.
- Launch with `launchApp(_:)`, and never repeat an action to get past a failure.
