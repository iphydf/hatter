#!/usr/bin/env bash
# Android lifecycle test: install counter app, launch, assert lifecycle events.
#
# Required env vars (set by emulator.nix harness):
#   ADB, EMULATOR_SERIAL, COUNTER_APK, PACKAGE, ACTIVITY, WORK_DIR
set -euo pipefail
source "$(dirname "$0")/helpers.sh"

EXIT_CODE=0

start_app "$COUNTER_APK" "lifecycle"

# This is the last of the lines below.
wait_for_logcat "Lifecycle: Resume" 60
WAIT_RC=$?
if [ $WAIT_RC -eq 2 ]; then
    dump_logcat "lifecycle"
    echo "FATAL: Native library failed to load — aborting"
    exit 1
fi

# Dump final logcat for assertions
collect_logcat "lifecycle"

assert_logcat "$LOGCAT_FILE" "Lifecycle: Create" "Lifecycle: Create"
assert_logcat "$LOGCAT_FILE" "Lifecycle: Resume" "Lifecycle: Resume"
assert_logcat "$LOGCAT_FILE" "Android UI bridge initialized" "Android UI bridge initialized"
assert_logcat "$LOGCAT_FILE" "setRoot" "setRoot"
wait_for_ui_text "Counter: 0" 30 || true
assert_ui_text "Counter: 0" "Counter: 0 on screen"
assert_logcat "$LOGCAT_FILE" "setHandler.*click" "setHandler click"

# Reopen the app right after Back. Up to Android 11, this creates a new activity, and the old one
# may take 10 seconds to stop. The app must still render.
"$ADB" -s "$EMULATOR_SERIAL" logcat -c
"$ADB" -s "$EMULATOR_SERIAL" shell "input keyevent KEYCODE_BACK; am start -n $PACKAGE/$ACTIVITY"
sleep 12
LAST=$("$ADB" -s "$EMULATOR_SERIAL" logcat -d '*:I' | grep -o 'Lifecycle: [A-Za-z]*' | tail -1 || true)
if [ "$LAST" = "Lifecycle: Resume" ]; then
    echo "PASS: the reopened app is the last to say something"
else
    echo "FAIL: '$LAST' comes last after reopening the app"
    EXIT_CODE=1
fi
tap_button "+"
wait_for_ui_text "Counter: 1" 30 || true
assert_ui_text "Counter: 1" "The reopened app renders"

# Check that other apps can't answer a call. Any app can start our activity.
"$ADB" -s "$EMULATOR_SERIAL" shell am start -n "$PACKAGE/$ACTIVITY" \
    --es me.jappie.hatter.notification x --ez me.jappie.hatter.answer true
wait_for_logcat "Notification opened: x" 30 || true
collect_logcat "lifecycle"
assert_logcat "$LOGCAT_FILE" "Notification opened: x" "Another app can't answer a call"

"$ADB" -s "$EMULATOR_SERIAL" uninstall "$PACKAGE" 2>/dev/null || true

exit $EXIT_CODE
