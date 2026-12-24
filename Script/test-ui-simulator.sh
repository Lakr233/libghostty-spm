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
# A new simulator's first app launch is far slower than any later one, and has
# timed out the first test. Once per run, before any test, the app is
# installed, launched until it has the keyboard's focus, and uninstalled. This
# is best effort: it logs how long each step took, and a failure only warns.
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
# minutes and holds the result bundle open meanwhile. The last ten minutes of
# the simulator's log, which the bundle lacks, are saved next to it instead.

set -euo pipefail

cd "$(dirname "$0")/.."

LABEL=${1:?Usage: test-ui-simulator.sh <iPhone|iPad> <result-bundle-prefix>}
RESULT_PREFIX=${2:?Usage: test-ui-simulator.sh <iPhone|iPad> <result-bundle-prefix>}
TEST_CLASS=MobileGhosttyAppUITests/MobileGhosttyAppUITests
# The longest healthy test seen on CI took 223 s. XCTest rounds up to whole
# minutes.
TEST_TIME_ALLOWANCE=300
FIRST_LAUNCH_LIMIT=180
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

# LIBGHOSTTY_SIM_IOS=18 picks the newest iOS 18.x runtime; the default is the
# newest installed.
RUNTIME=$(xcrun simctl list runtimes available | awk -v version="${LIBGHOSTTY_SIM_IOS:-}" '
    /^iOS .*com\.apple\.CoreSimulator\.SimRuntime\.iOS-[0-9]+(-[0-9]+)+$/ && index($2, version) == 1 { runtime=$NF }
    END { print runtime }')
[ -n "$RUNTIME" ] || { echo "[!] no available iOS ${LIBGHOSTTY_SIM_IOS:-} simulator runtime"; exit 1; }
# The first device type the runtime accepts: an older runtime cannot create
# the newest models.
UDID=
for pattern in "${PATTERNS[@]}"; do
    DEVICE=$(xcrun simctl list devicetypes | sed -n "/$pattern/s/.*(\(com\.apple\.CoreSimulator\.SimDeviceType\.[^)]*\)).*/\1/p" | head -1)
    [ -n "$DEVICE" ] || continue
    UDID=$(xcrun simctl create "libghostty-ui-$LABEL-$$" "$DEVICE" "$RUNTIME" 2>/dev/null) && break
done
[ -n "$UDID" ] || { echo "[!] no $LABEL simulator device type runs $RUNTIME"; exit 1; }
trap 'xcrun simctl shutdown "$UDID" >/dev/null 2>&1 || true; xcrun simctl delete "$UDID" >/dev/null 2>&1 || true' EXIT
echo "[*] $LABEL simulator $UDID ($DEVICE, $RUNTIME)"

boot_fresh() {
    xcrun simctl shutdown "$UDID" >/dev/null 2>&1 || true
    xcrun simctl boot "$UDID"
    xcrun simctl bootstatus "$UDID" -b >/dev/null
}

pin_settings() {
    local defaults=(xcrun simctl spawn "$UDID" defaults write)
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
    xcrun simctl shutdown "$UDID" >/dev/null 2>&1 || true
    sqlite3 "$HOME/Library/Developer/CoreSimulator/Devices/$UDID/data/Library/TCC/TCC.db" \
        "INSERT OR REPLACE INTO access (service, client, client_type, auth_value, auth_reason, auth_version, flags)
         VALUES ('kTCCServicePasteboard', 'wiki.qaq.MobileGhosttyApp', 0, 2, 2, 1, 0);"
}

# Runs a command, ending it once SECONDS reaches the deadline: macOS has no
# `timeout`.
run_until() {
    local deadline=$1 pid
    shift
    "$@" &
    pid=$!
    while kill -0 "$pid" 2>/dev/null; do
        if ((SECONDS >= deadline)); then
            kill -9 "$pid" 2>/dev/null || true
            break
        fi
        sleep 1
    done
    wait "$pid" 2>/dev/null
}

# What the app, the runner and the services that launch them logged, compressed
# and cut to the last 20 MB. Best effort: it changes no result.
save_simulator_log() {
    local file="$1" raw process predicate=
    for process in MobileGhosttyApp MobileGhosttyAppUITests-Runner SpringBoard \
        runningboardd testmanagerd launchservicesd installd; do
        predicate="$predicate${predicate:+ OR }process == \"$process\""
    done
    raw=$(mktemp) || return 0
    run_until $((SECONDS + 60)) xcrun simctl spawn "$UDID" log show \
        --last 10m --style compact --predicate "$predicate" >"$raw" 2>/dev/null ||
        echo "[*] the simulator log is incomplete"
    tail -c 20000000 "$raw" | gzip >"$file" || true
    rm -f "$raw"
}

# Echoes a step of the first launch with how long it took.
step() {
    local name="$1" started=$SECONDS result=0
    shift
    "$@" || result=$?
    echo "[*] first launch: $name $([ "$result" = 0 ] && echo took || echo "failed after") $((SECONDS - started))s"
    return "$result"
}

# Launches the app with the first test run's arguments and waits for its debug
# log to say the terminal has the keyboard's focus.
launch_until_focused() {
    local deadline=$1 log pid focused=1
    log=$(mktemp) || return 1
    xcrun simctl launch --console --terminate-running-process "$UDID" wiki.qaq.MobileGhosttyApp \
        --ui-testing --no-inline-selection -AppleLanguages "(en)" -AppleLocale en_US >"$log" 2>&1 &
    pid=$!
    while ((SECONDS < deadline)); do
        if grep -qF '[lifecycle] focus=true' "$log"; then
            focused=0
            break
        fi
        kill -0 "$pid" 2>/dev/null || break
        sleep 1
    done
    ((focused == 0)) || tail -5 "$log"
    run_until $((SECONDS + 30)) xcrun simctl terminate "$UDID" wiki.qaq.MobileGhosttyApp >/dev/null 2>&1 || true
    kill "$pid" 2>/dev/null || true
    wait "$pid" 2>/dev/null || true
    rm -f "$log"
    return "$focused"
}

# Uninstalled again, so that the tests find the simulator as they would have:
# the pasteboard grant outlives an uninstall.
first_launch() {
    local deadline=$((SECONDS + FIRST_LAUNCH_LIMIT)) result=0
    local app="$DERIVED_DATA/Build/Products/Debug-iphonesimulator/MobileGhosttyApp.app"
    step install run_until "$deadline" xcrun simctl install "$UDID" "$app" || return 1
    step launch launch_until_focused "$deadline" || result=1
    step uninstall run_until $((SECONDS + 30)) xcrun simctl uninstall "$UDID" wiki.qaq.MobileGhosttyApp || result=1
    return "$result"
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
        save_simulator_log "$RESULT_PREFIX-$name.log.gz"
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
    if ((inline == 0)); then
        step total first_launch || echo "[!] warning: the first launch before the tests did not finish"
    fi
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
