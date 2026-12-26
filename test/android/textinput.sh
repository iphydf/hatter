#!/usr/bin/env bash
# Android textinput test: install textinput APK, assert InputType is applied via setNumProp.
# Then end the app in the background, and check that it restores its views.
#
# Required env vars (set by emulator.nix harness):
#   ADB, EMULATOR_SERIAL, TEXTINPUT_APK, PACKAGE, ACTIVITY, WORK_DIR
set -euo pipefail
source "$(dirname "$0")/helpers.sh"

EXIT_CODE=0

start_app "$TEXTINPUT_APK" "textinput"
wait_for_render "textinput"
wait_for_logcat "setNumProp.*inputType" 30 || true
collect_logcat "textinput"

assert_logcat "$LOGCAT_FILE" "createNode.*type=4" "createNode(type=4) TextInput node"
assert_logcat "$LOGCAT_FILE" "setNumProp.*inputType=1\.0" "setNumProp InputNumber"

# Verify EditText in view hierarchy
TEXTINPUT_DUMP="$WORK_DIR/textinput_ui.xml"
dump_ok=0
for attempt in 1 2 3; do
    if "$ADB" -s "$EMULATOR_SERIAL" shell uiautomator dump /data/local/tmp/ui.xml 2>&1 | grep -q "dumped"; then
        "$ADB" -s "$EMULATOR_SERIAL" pull /data/local/tmp/ui.xml "$TEXTINPUT_DUMP" 2>/dev/null
        dump_ok=1
        break
    fi
    echo "  uiautomator dump attempt $attempt failed, retrying in 2s..."
    sleep 2
done

if [ $dump_ok -eq 1 ]; then
    if grep -q 'android.widget.EditText' "$TEXTINPUT_DUMP" 2>/dev/null; then
        echo "PASS: android.widget.EditText in view hierarchy"
    else
        echo "FAIL: android.widget.EditText not in view hierarchy"
        EXIT_CODE=1
    fi
    # Screen readers would read the description instead of the text.
    if grep -q 'text="Ada"[^>]*content-desc=""' "$TEXTINPUT_DUMP" 2>/dev/null; then
        echo "PASS: the label doesn't hide the text from screen readers"
    else
        echo "FAIL: the label hides the text from screen readers"
        EXIT_CODE=1
    fi
else
    echo "FAIL: Could not dump textinput view hierarchy"
    EXIT_CODE=1
fi

"$ADB" -s "$EMULATOR_SERIAL" shell input keyevent KEYCODE_HOME
# Android refuses this until the app is in the background.
for _ in $(seq 15); do
    "$ADB" -s "$EMULATOR_SERIAL" shell am kill "$PACKAGE"
    "$ADB" -s "$EMULATOR_SERIAL" shell pidof "$PACKAGE" || break
    sleep 1
done
"$ADB" -s "$EMULATOR_SERIAL" logcat -c
"$ADB" -s "$EMULATOR_SERIAL" shell am start -n "$PACKAGE/$ACTIVITY"
wait_for_render "textinput"
wait_for_ui_text "Ada" 30 || true
assert_ui_text "Ada" "the app comes back after Android ended it"
collect_logcat "textinput"
if grep "FATAL EXCEPTION" "$LOGCAT_FILE"; then
    echo "FAIL: the app crashed when it came back"
    EXIT_CODE=1
fi

"$ADB" -s "$EMULATOR_SERIAL" uninstall "$PACKAGE" 2>/dev/null || true

exit $EXIT_CODE
