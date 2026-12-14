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
