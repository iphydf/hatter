#!/usr/bin/env bash
# Android gallery test: scroll a lazy column from the first item to the last
# and tap that. The column has to reuse its rows. The screenshots of each page
# are for looking at.
#
# Required env vars (set by emulator.nix harness):
#   ADB, EMULATOR_SERIAL, GALLERY_APK, PACKAGE, ACTIVITY, WORK_DIR
set -euo pipefail
source "$(dirname "$0")/helpers.sh"

start_app "$GALLERY_APK" "gallery"
wait_for_render "gallery"

wait_for_ui_text "Contact 1" 30
screenshot "gallery-chats"

# Our bar at the top should continue under the status bar.
TITLE_TOP=$(grep -o 'text="Chats"[^>]*' "$WORK_DIR/ui_wait.xml" | grep -o 'bounds="\[[0-9]*,[0-9]*' | sed 's/.*,//')
BAR=$(pixel 540 $((TITLE_TOP - 5)))
EDGE=$(pixel 540 5)
if [ "$EDGE" = "$BAR" ]; then
    echo "PASS: the bar fills the screen up to its edge"
else
    echo "FAIL: the bar is #$BAR, but the edge of the screen is #$EDGE"
    exit 1
fi

TITLE_END=$(grep -o 'text="Chats"[^>]*' "$WORK_DIR/ui_wait.xml" | sed 's/.*,\([0-9]*\)\]".*/\1/')
TITLE=$(lines "$TITLE_TOP" "$TITLE_END")
for _ in 1 2 3 4 5 6 7 8; do
    "$ADB" -s "$EMULATOR_SERIAL" shell input swipe 540 1800 540 500 150
done
wait_for_ui_text "Contact 60" 30
echo "PASS: the first and the last row show"
if [ "$(lines "$TITLE_TOP" "$TITLE_END")" = "$TITLE" ]; then
    echo "PASS: no row covers our bar at the top"
else
    echo "FAIL: a row covers our bar at the top"
    exit 1
fi

# The list should continue under the bar at the bottom. The last row ends above the bar. On Android 11, uiautomator cuts
# off what's under the bar, so we ask dumpsys. It prints positions relative to the parent.
HEIGHT=$("$ADB" -s "$EMULATOR_SERIAL" shell wm size | tail -1 | tr -d '\r' | sed 's/.*x//')
LIST_END=$("$ADB" -s "$EMULATOR_SERIAL" shell dumpsys activity top | tr -d '\r' | awk '
    match($0, /[0-9]+,[0-9]+-[0-9]+,[0-9]+/) {
        split(substr($0, RSTART), at, /[,-]/)
        depth = match($0, /[^ ]/)
        tops[depth] = at[2]
        if (/HatterList\{/) { for (d in tops) if (d + 0 < depth) at[4] += tops[d]; print at[4] }
    }')
ROW_END=$(grep -o ' clickable="true"[^>]*' "$WORK_DIR/ui_wait.xml" | tail -1 | sed 's/.*,\([0-9]*\)\]".*/\1/')
if [ "$LIST_END" = "$HEIGHT" ] && [ "$ROW_END" -lt "$HEIGHT" ]; then
    echo "PASS: the list ends at $LIST_END, and its last row at $ROW_END"
else
    echo "FAIL: the list ends at $LIST_END, and its last row at $ROW_END. The screen ends at $HEIGHT."
    exit 1
fi

tap_button "Contact 60"
wait_for_logcat "tapped" 15
echo "PASS: a row takes a tap"

# A column with all 60 rows has more than 500 nodes.
collect_logcat "gallery"
NODES=$(grep -c "createNode" "$LOGCAT_FILE")
if [ "$NODES" -lt 400 ]; then
    echo "PASS: $NODES nodes for the rows that show"
else
    echo "FAIL: $NODES nodes for the rows that show"
    exit 1
fi

tap_button "Chats"
wait_for_ui_text "Secondary" 30
screenshot "gallery-controls"
# Get the nodes that screen readers can find.
"$ADB" -s "$EMULATOR_SERIAL" shell uiautomator dump --compressed /data/local/tmp/ui.xml
CONTROLS=$("$ADB" -s "$EMULATOR_SERIAL" shell cat /data/local/tmp/ui.xml)
if [[ "$CONTROLS" == *'"A border and an error"'* && "$CONTROLS" != *'"Covered"'* ]]; then
    echo "PASS: screen readers skip what something covers"
else
    echo "FAIL: screen readers skip what something covers"
    exit 1
fi
"$ADB" -s "$EMULATOR_SERIAL" shell input keyevent KEYCODE_BACK
wait_for_ui_text "Contact 60" 30
echo "PASS: the list is still at its end after we hid it"
tap_button "Chats"
wait_for_ui_text "Secondary" 30
tap_button "Controls"
wait_for_ui_text "Alice" 30
screenshot "gallery-chat"
"$ADB" -s "$EMULATOR_SERIAL" shell input swipe 540 900 540 1700 150
wait_for_logcat "ListMiddle" 15
"$ADB" -s "$EMULATOR_SERIAL" shell cmd uimode night yes || true
wait_for_logcat "ListEnd" 15
echo "PASS: the app hears that the list in the new activity is at its end"
sleep 3
screenshot "gallery-chat-dark"
"$ADB" -s "$EMULATOR_SERIAL" shell cmd uimode night no || true
sleep 3
tap_button "Send"
wait_for_ui_text "Line 8" 30
echo "PASS: the list stays at its end when the last row grows"

"$ADB" -s "$EMULATOR_SERIAL" shell input keyevent KEYCODE_BACK
wait_for_ui_text "Contact 1" 30
echo "PASS: Back goes to the first page"
"$ADB" -s "$EMULATOR_SERIAL" logcat -c
"$ADB" -s "$EMULATOR_SERIAL" shell input keyevent KEYCODE_BACK
wait_for_logcat "Lifecycle: Stop" 30
echo "PASS: and from there out of the app"

"$ADB" -s "$EMULATOR_SERIAL" uninstall "$PACKAGE" 2>/dev/null || true
