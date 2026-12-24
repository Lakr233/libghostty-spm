#!/bin/bash

# Runs the MobileGhosttyApp UI tests on a fresh, pinned simulator.
#
#   Script/test-ui-simulator.sh <iPhone|iPad> <result-bundle-prefix>
#
# The simulator is created for the run and deleted after it, and its system
# settings are pinned before the first test: English language and region, the
# US QWERTY keyboard alone, and no autocorrection, prediction, smart
# punctuation or slide-to-type tip, and the app may paste from other apps
# without asking. A host in another language (a Chinese
# system localizes the edit menu and the keyboard's keys) or a simulator left
# with a Pinyin keyboard would otherwise change what the tests type and tap.
#
# The suite runs twice, inline selection off and on. Tests that press keys on
# XCTest's simulated hardware keyboard run last, each on a fresh boot: once a
# hardware key has been pressed the software keyboard stays hidden for the
# rest of the boot, and the software-keyboard tests would find no keys.
#
# Each test may run for TEST_TIME_ALLOWANCE seconds, so a hung one fails by
# name instead of holding the job until its timeout. Nothing is retried.
#
# A failure does not collect a sysdiagnose: `simctl diagnose` takes many
# minutes and holds the result bundle open meanwhile. The simulator's log
# around each failed test, which the bundle lacks, is saved next to it instead.

set -euo pipefail

cd "$(dirname "$0")/.."

LABEL=${1:?Usage: test-ui-simulator.sh <iPhone|iPad> <result-bundle-prefix>}
RESULT_PREFIX=${2:?Usage: test-ui-simulator.sh <iPhone|iPad> <result-bundle-prefix>}
TEST_CLASS=MobileGhosttyAppUITests/MobileGhosttyAppUITests
# The longest healthy test seen on CI took 223 s. XCTest rounds up to whole
# minutes.
TEST_TIME_ALLOWANCE=300
# A simulator can stay booting for ever. On CI the slowest first boot, settings
# and second boot took 486 s together, and the slowest later boot 132 s.
BOOT_TIME_ALLOWANCE=600
# For any other simctl call.
SIMCTL_TIME_ALLOWANCE=120
DERIVED_DATA="${LIBGHOSTTY_DERIVED_DATA:-$(pwd)/build/UITestDerivedData}"
HARDWARE_KEY_TESTS=(
    testInlineLongPressSelectionCopiesWithKeyboard
    testInlineSelectionSwitchesBetweenTouchPointerAndKeyboard
    testHardwareControlChordsReachTheTerminal
)

case "$LABEL" in
iPhone) PATTERNS=("iPhone Air" "iPhone 16" "iPhone") ;;
iPad) PATTERNS=("iPad Air 13-inch (M3)" "iPad Air 13-inch" "iPad Pro 13-inch" "iPad") ;;
*)
    echo "[!] unknown device label: $LABEL"
    exit 1
    ;;
esac

# Runs a command, ending it once SECONDS reaches the deadline: macOS has no
# `timeout`. A process that outlives kill -9 is left behind, never waited for.
run_until() {
    local deadline=$1 pid killed=
    shift
    "$@" &
    pid=$!
    while kill -0 "$pid" 2>/dev/null; do
        if ((SECONDS >= deadline)); then
            [ -z "$killed" ] || return 1
            kill -9 "$pid" 2>/dev/null || true
            killed=1
            deadline=$((SECONDS + 5))
        fi
        sleep 0.2
    done
    wait "$pid" 2>/dev/null
}

# Runs a command for at most SECONDS.
bounded() {
    local limit=$1
    shift
    run_until $((SECONDS + limit)) "$@"
}

# LIBGHOSTTY_SIM_IOS=18 picks the newest iOS 18.x runtime; the default is the
# newest installed.
RUNTIME=$(bounded "$SIMCTL_TIME_ALLOWANCE" xcrun simctl list runtimes available | awk -v version="${LIBGHOSTTY_SIM_IOS:-}" '
    /^iOS .*com\.apple\.CoreSimulator\.SimRuntime\.iOS-[0-9]+(-[0-9]+)+$/ && index($2, version) == 1 { runtime=$NF }
    END { print runtime }')
[ -n "$RUNTIME" ] || { echo "[!] no available iOS ${LIBGHOSTTY_SIM_IOS:-} simulator runtime"; exit 1; }
# The first device type the runtime accepts: an older runtime cannot create
# the newest models.
UDID=
for pattern in "${PATTERNS[@]}"; do
    DEVICE=$(bounded "$SIMCTL_TIME_ALLOWANCE" xcrun simctl list devicetypes | sed -n "/$pattern/s/.*(\(com\.apple\.CoreSimulator\.SimDeviceType\.[^)]*\)).*/\1/p" | head -1)
    [ -n "$DEVICE" ] || continue
    UDID=$(bounded "$SIMCTL_TIME_ALLOWANCE" xcrun simctl create "libghostty-ui-$LABEL-$$" "$DEVICE" "$RUNTIME" 2>/dev/null) && break
done
[ -n "$UDID" ] || { echo "[!] no $LABEL simulator device type runs $RUNTIME"; exit 1; }
shutdown_simulator() {
    bounded "$SIMCTL_TIME_ALLOWANCE" xcrun simctl shutdown "$UDID" >/dev/null 2>&1 || true
}
trap 'shutdown_simulator; bounded "$SIMCTL_TIME_ALLOWANCE" xcrun simctl delete "$UDID" >/dev/null 2>&1 || true' EXIT
echo "[*] $LABEL simulator $UDID ($DEVICE, $RUNTIME)"

# A simulator that does not boot fails the run; nothing is retried.
boot_fresh() {
    shutdown_simulator
    local deadline=$((SECONDS + BOOT_TIME_ALLOWANCE))
    run_until "$deadline" xcrun simctl boot "$UDID" &&
        run_until "$deadline" xcrun simctl bootstatus "$UDID" -b >/dev/null || {
        if ((SECONDS >= deadline)); then
            echo "[!] the simulator did not boot within $BOOT_TIME_ALLOWANCE s"
        else
            echo "[!] the simulator failed to boot"
        fi
        exit 1
    }
}

pin_settings() {
    local defaults=(bounded "$SIMCTL_TIME_ALLOWANCE" xcrun simctl spawn "$UDID" defaults write)
    "${defaults[@]}" -g AppleLanguages -array en
    "${defaults[@]}" -g AppleLocale -string en_US
    "${defaults[@]}" -g AppleKeyboards -array "en_US@sw=QWERTY;hw=Automatic"
    "${defaults[@]}" -g AppleKeyboardsExpanded -int 1
    for key in KeyboardAutocorrection KeyboardPrediction KeyboardAutocapitalization \
        KeyboardCheckSpelling KeyboardPeriodShortcut SmartQuotesEnabled SmartDashesEnabled \
        KeyboardContinuousPathEnabled; do
        "${defaults[@]}" com.apple.Preferences "$key" -bool NO
    done
    "${defaults[@]}" com.apple.Preferences DidShowContinuousPathIntroduction -bool YES
}

# The suite pastes what XCTest's typing left on the pasteboard, and a paste
# from another app asks first, in a remote alert XCTest cannot reach. Grant
# the app "Paste from Other Apps" (Settings stores it in TCC) while shut down.
allow_paste() {
    shutdown_simulator
    sqlite3 "$HOME/Library/Developer/CoreSimulator/Devices/$UDID/data/Library/TCC/TCC.db" \
        "INSERT OR REPLACE INTO access (service, client, client_type, auth_value, auth_reason, auth_version, flags)
         VALUES ('kTCCServicePasteboard', 'wiki.qaq.MobileGhosttyApp', 0, 2, 2, 1, 0);"
}

# What the app, the runner and the services that launch them logged around the
# failed tests of a result bundle, compressed; the last ten minutes when the
# bundle does not say when they ran. At most 20 MB before compression, shared
# by the stretches, each keeping its end. Best effort: it changes no result.
save_simulator_log() {
    local bundle="$1" file="$2" process predicate= raw part windows
    local deadline=$((SECONDS + 120)) count start end names
    for process in MobileGhosttyApp MobileGhosttyAppUITests-Runner SpringBoard \
        backboardd runningboardd testmanagerd launchservicesd installd; do
        predicate="$predicate${predicate:+ OR }process == \"$process\""
    done
    # Nine tenths of a stretch, and it pushed the failure out: XCTest's own
    # notes in the app, one per accessibility read. testmanagerd's stay, they
    # say when a touch was synthesized.
    predicate="($predicate) AND NOT (process == \"MobileGhosttyApp\" AND subsystem == \"com.apple.dt.xctest\")"
    raw=$(mktemp) && part=$(mktemp) && windows=$(mktemp) || return 0
    run_until $((SECONDS + 45)) python3 -I Script/failed-test-windows.py "$bundle" >"$windows" ||
        echo "[*] cannot tell when the failed tests ran"
    [ -s "$windows" ] || printf -- '-\t-\tthe last ten minutes\n' >"$windows"
    count=$(($(wc -l <"$windows")))
    while IFS=$'\t' read -r start end names; do
        ((SECONDS < deadline)) || { echo "[*] the simulator log is incomplete"; break; }
        local range=(--start "$start" --end "$end")
        [ "$start" != - ] || range=(--last 10m)
        echo "=== $start to $end: $names" >>"$raw"
        run_until "$deadline" xcrun simctl spawn "$UDID" log show \
            "${range[@]}" --style compact --predicate "$predicate" >"$part" 2>/dev/null ||
            echo "[*] the simulator log is incomplete"
        tail -c $((20000000 / count)) "$part" >>"$raw" || true
    done <"$windows"
    gzip <"$raw" >"$file" || true
    rm -f "$raw" "$part" "$windows"
}

STATUS=0
run_tests() {
    local name="$1" inline="$2"
    shift 2
    echo "[*] $LABEL $name (inline selection $inline)"
    rm -rf "$RESULT_PREFIX-$name.xcresult" "$RESULT_PREFIX-$name.log.gz"
    # A test asked for by name has to have run.
    local argument required=() result=0
    for argument in "$@"; do
        [[ $argument != -only-testing:* ]] || required+=("${argument#*/}")
    done
    TEST_RUNNER_LIBGHOSTTY_INLINE_SELECTION="$inline" xcodebuild "${XCODEBUILD[@]}" \
        test-without-building \
        -testLanguage en \
        -testRegion US \
        -collect-test-diagnostics never \
        -test-timeouts-enabled YES \
        -default-test-execution-time-allowance "$TEST_TIME_ALLOWANCE" \
        -maximum-test-execution-time-allowance "$TEST_TIME_ALLOWANCE" \
        -resultBundlePath "$RESULT_PREFIX-$name.xcresult" \
        "$@" || result=1
    # ${required[@]+...}: an empty array is unbound to macOS's bash 3.2.
    ./Script/check-test-results.sh "$RESULT_PREFIX-$name.xcresult" ${required[@]+"${required[@]}"} || result=1
    ((result == 0)) || {
        echo "[!] $LABEL $name failed"
        STATUS=1
        save_simulator_log "$RESULT_PREFIX-$name.xcresult" "$RESULT_PREFIX-$name.log.gz" || true
    }
}

XCODEBUILD=(
    -project Example/MobileGhosttyApp.xcodeproj
    -scheme MobileGhosttyApp
    -destination "id=$UDID"
    -derivedDataPath "$DERIVED_DATA"
    CODE_SIGNING_ALLOWED=NO
    CODE_SIGNING_REQUIRED=NO
    CODE_SIGN_IDENTITY=
)
echo "[*] build for testing"
xcodebuild "${XCODEBUILD[@]}" build-for-testing

boot_fresh
pin_settings
allow_paste

SKIP=()
for test in "${HARDWARE_KEY_TESTS[@]}"; do
    SKIP+=("-skip-testing:$TEST_CLASS/$test")
done
for inline in 0 1; do
    boot_fresh
    run_tests "inline-$inline" "$inline" "${SKIP[@]}"
done
for test in "${HARDWARE_KEY_TESTS[@]}"; do
    # This one skips itself off the iPad: not worth a boot to hear it.
    if [ "$LABEL" != iPad ] && [ "$test" = testInlineSelectionSwitchesBetweenTouchPointerAndKeyboard ]; then
        continue
    fi
    boot_fresh
    run_tests "$test" 1 "-only-testing:$TEST_CLASS/$test"
done

exit "$STATUS"
