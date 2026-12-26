#!/usr/bin/env bash
# Android textinput_rerender test: verify that typing in a TextInput
# triggers a re-render so that a dependent Text widget updates.
#
# Reproduces jappeace/prrrrrrrrr#47.
#
# The demo app has a TextInput + a Text showing "Typed: <value>".
# After typing text via adb, the logcat should show setStrProp
# updating the Text to "Typed: hello".
#
# Required env vars (set by emulator.nix harness):
#   ADB, EMULATOR_SERIAL, TEXTINPUT_RERENDER_APK, PACKAGE, ACTIVITY, WORK_DIR
set -euo pipefail
source "$(dirname "$0")/helpers.sh"

EXIT_CODE=0

start_app "$TEXTINPUT_RERENDER_APK" "textinput-rerender"
wait_for_render "textinput-rerender"

# Verify initial state: "Typed: " (empty)
collect_logcat "textinput-rerender"
assert_logcat "$LOGCAT_FILE" 'view rebuilt: Typed:' "Initial render shows empty Typed label"

# Tap the TextInput to focus it — use uiautomator to find coordinates
TAP_DUMP="$WORK_DIR/textinput_rerender_ui.xml"
for attempt in 1 2 3; do
    if "$ADB" -s "$EMULATOR_SERIAL" shell uiautomator dump /data/local/tmp/ui.xml 2>&1 | grep -q "dumped"; then
        "$ADB" -s "$EMULATOR_SERIAL" pull /data/local/tmp/ui.xml "$TAP_DUMP" 2>/dev/null
        break
    fi
    sleep 2
done

# Find and tap the EditText
EDIT_BOUNDS=$(grep -o 'class="android.widget.EditText"[^>]*bounds="\[[0-9]*,[0-9]*\]\[[0-9]*,[0-9]*\]"' "$TAP_DUMP" 2>/dev/null | head -1 || echo "")
if [ -n "$EDIT_BOUNDS" ]; then
    COORDS=$(echo "$EDIT_BOUNDS" | grep -o '\[[0-9]*,[0-9]*\]\[[0-9]*,[0-9]*\]')
    LEFT=$(echo "$COORDS" | sed 's/^\[//;s/,.*//')
    TOP=$(echo "$COORDS" | sed 's/^\[[0-9]*,//;s/\].*//')
    RIGHT=$(echo "$COORDS" | sed 's/.*\]\[//;s/,.*//')
    BOTTOM=$(echo "$COORDS" | sed 's/.*,//;s/\]//')
    TAP_X=$(( (LEFT + RIGHT) / 2 ))
    TAP_Y=$(( (TOP + BOTTOM) / 2 ))
    echo "Tapping EditText at ($TAP_X, $TAP_Y)"
    "$ADB" -s "$EMULATOR_SERIAL" shell input tap "$TAP_X" "$TAP_Y"
else
    echo "WARNING: Could not find EditText, tapping center of screen"
    "$ADB" -s "$EMULATOR_SERIAL" shell input tap 540 400
fi
# Wait for keyboard to fully settle
sleep 2

# Type "hello" character by character using keyevent.
# Individual KEYCODE_* events are more reliable than "input text"
# on CI emulators where the soft keyboard may deactivate.
echo "Typing 'hello' via individual keyevents..."
"$ADB" -s "$EMULATOR_SERIAL" shell input keyevent KEYCODE_H
sleep 1
"$ADB" -s "$EMULATOR_SERIAL" shell input keyevent KEYCODE_E
sleep 1
"$ADB" -s "$EMULATOR_SERIAL" shell input keyevent KEYCODE_L
sleep 1
"$ADB" -s "$EMULATOR_SERIAL" shell input keyevent KEYCODE_L
sleep 1
"$ADB" -s "$EMULATOR_SERIAL" shell input keyevent KEYCODE_O
echo "Done typing."

# Wait for all key events to be processed and render to complete
wait_for_logcat "view rebuilt: Typed: hello" 15 || true
collect_logcat "textinput-rerender"

# Diagnostic: show app-specific logcat lines
echo "=== App logcat ==="
grep -i "UIBridge\|Hatter\|TextChange\|text change" "$LOGCAT_FILE" 2>/dev/null | tail -20 || echo "(no app lines)"
echo "==="

# The key assertion: after typing, the view function should have been
# called with the updated state, producing a logcat line like:
#   view rebuilt: Typed: hello
# AND the Text widget showing it on screen.
#
# On master (broken): neither of these appear because OnChange
# does not trigger renderView.
#
# This also needs the focus to stay in the field when another Text comes
# in above it.
assert_logcat "$LOGCAT_FILE" 'view rebuilt: Typed: hello' "View rebuilt with typed text after OnChange"
wait_for_ui_text "Typed: hello" 15 || true
assert_ui_text "Typed: hello" "Text widget updated to show typed text"

CHANGES=$(grep -c "Text change dispatched" "$LOGCAT_FILE" || true)
if [ "$CHANGES" -eq 5 ]; then
    echo "PASS: the app hears of each letter once"
else
    echo "FAIL: the app hears of 5 letters $CHANGES times"
    EXIT_CODE=1
fi

"$ADB" -s "$EMULATOR_SERIAL" uninstall "$PACKAGE" 2>/dev/null || true

exit $EXIT_CODE
