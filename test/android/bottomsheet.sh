#!/usr/bin/env bash
# Android bottom sheet test: install APK, tap Show Actions, tap Edit item,
# and assert that the callback fires correctly.
#
# Required env vars (set by emulator.nix harness):
#   ADB, EMULATOR_SERIAL, BOTTOM_SHEET_APK, PACKAGE, ACTIVITY, WORK_DIR
set -euo pipefail
source "$(dirname "$0")/helpers.sh"

EXIT_CODE=0

start_app "$BOTTOM_SHEET_APK" "bottomsheet"

wait_for_logcat "setRoot" 120 || true
wait_for_logcat "setHandler" 30 || true

# Count the windows of the app that ask for dark buttons in the bar at the bottom.
dark_buttons() {
    "$ADB" -s "$EMULATOR_SERIAL" shell dumpsys window windows \
        | awk -v app="$PACKAGE/" '/^  Window #/ {ours = index($0, app)}
                                  ours && /LIGHT_NAVIGATION_BARS/ {n++; ours = 0}
                                  END {print n + 0}'
}

# Tap the "Show Actions" button
tap_button "Show Actions" || { echo "FAIL: could not tap Show Actions"; EXIT_CODE=1; }
sleep 1

# The activity and the sheet continue under that bar. Both are light.
if [ "$(dark_buttons)" = 2 ]; then
    echo "PASS: the buttons under the bottom sheet are dark"
else
    echo "FAIL: the buttons under the bottom sheet are white"
    EXIT_CODE=1
fi

# Tap "Edit" in the bottom sheet
tap_button "Edit" || { echo "FAIL: could not tap Edit"; EXIT_CODE=1; }
wait_for_logcat "BottomSheet result" 15 || true

collect_logcat "bottomsheet"

assert_logcat "$LOGCAT_FILE" "BottomSheet result: BottomSheetItemSelected 0" "bottom sheet callback fires with BottomSheetItemSelected 0"

# "Edit" shows a field with the focus. The keyboard opens when the sheet is gone.
for _ in $(seq 10); do keyboard_shown && break; sleep 1; done
if keyboard_shown; then
    echo "PASS: the keyboard opens after the bottom sheet"
else
    echo "FAIL: the keyboard stays closed after the bottom sheet"
    EXIT_CODE=1
fi

# Turning the screen recreates the activity: the sheet stays and still answers.
"$ADB" -s "$EMULATOR_SERIAL" logcat -c
tap_button "Show Actions" || { echo "FAIL: could not tap Show Actions"; EXIT_CODE=1; }
sleep 1
turn_screen 1
wait_for_logcat "Android bottom sheet bridge initialized" 30 || { echo "FAIL: the activity was not recreated"; EXIT_CODE=1; }
sleep 2
# Check that the last entry is visible in landscape.
tap_button "Share" || { echo "FAIL: could not tap Share after turning"; EXIT_CODE=1; }
wait_for_logcat "BottomSheet result" 15 || true
turn_screen 0

LOGCAT_FILE2="$WORK_DIR/bottomsheet_logcat2.txt"
"$ADB" -s "$EMULATOR_SERIAL" logcat -d '*:I' > "$LOGCAT_FILE2" 2>&1

assert_logcat "$LOGCAT_FILE2" "BottomSheet result: BottomSheetItemSelected 2" "bottom sheet answers after the activity is recreated"

"$ADB" -s "$EMULATOR_SERIAL" uninstall "$PACKAGE" 2>/dev/null || true

exit $EXIT_CODE
