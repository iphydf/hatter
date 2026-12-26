#!/usr/bin/env bash
# Android system style test: the app gets the theme's colours, a primary
# button shows the accent, and both follow dark mode. Clearing the
# background of a button restores the default.
#
# Required env vars (set by emulator.nix harness):
#   ADB, EMULATOR_SERIAL, SYSTEM_STYLE_APK, PACKAGE, ACTIVITY, WORK_DIR
set -euo pipefail
source "$(dirname "$0")/helpers.sh"

EXIT_CODE=0

"$ADB" -s "$EMULATOR_SERIAL" shell cmd uimode night no
start_app "$SYSTEM_STYLE_APK" "system-style"
wait_for_render "system-style"

# The accent the app logged last, as #aarrggbb.
logged_accent() {
    "$ADB" -s "$EMULATOR_SERIAL" logcat -d '*:I' | grep -o 'system style: #[0-9a-f]*' | tail -1 | sed 's/.* //'
}

# Read the colour near the left end of a button (the middle has the label),
# as #aarrggbb.
colour_of() {
    local dump="$WORK_DIR/system_style_ui.xml" raw="$WORK_DIR/system_style.raw"
    "$ADB" -s "$EMULATOR_SERIAL" shell uiautomator dump /data/local/tmp/ui.xml > /dev/null
    "$ADB" -s "$EMULATOR_SERIAL" pull /data/local/tmp/ui.xml "$dump" > /dev/null 2>&1
    local bounds
    bounds=$(grep -o "text=\"$1\"[^>]*bounds=\"[^\"]*\"" "$dump" | grep -o '\[[0-9]*,[0-9]*\]\[[0-9]*,[0-9]*\]')
    read -r left top _right bottom <<< "$(echo "$bounds" | tr '[],' '   ')"
    local x=$((left + bottom - top)) y=$(((top + bottom) / 2))
    # Raw RGBA after a header: width, height, format and, on newer
    # systems, colour space.
    "$ADB" -s "$EMULATOR_SERIAL" exec-out screencap > "$raw"
    local width height header
    width=$(od -An -tu4 -j0 -N4 "$raw" | tr -d ' ')
    height=$(od -An -tu4 -j4 -N4 "$raw" | tr -d ' ')
    header=$(($(stat -c %s "$raw") - width * height * 4))
    od -An -tx1 -j $((header + (y * width + x) * 4)) -N4 "$raw" | awk '{ print "#" $4 $1 $2 $3 }'
}

# check MODE: the Primary button shows the accent logged in that mode.
check() {
    wait_for_logcat "system style:" 30 || true
    sleep 2
    local accent shown
    accent=$(logged_accent)
    shown=$(colour_of Primary)
    echo "$1: accent $accent, Primary button $shown"
    if [ -n "$accent" ] && [ "$accent" = "$shown" ]; then
        echo "PASS: the Primary button shows the accent in $1 mode"
    else
        echo "FAIL: the Primary button shows the accent in $1 mode"
        EXIT_CODE=1
    fi
    ACCENT=$accent
}

check light
LIGHT=$ACCENT

OWN=$(colour_of Secondary)
tap_button Secondary
sleep 2
RED=$(colour_of Secondary)
tap_button Secondary
sleep 2
BACK=$(colour_of Secondary)
echo "Secondary button: $OWN, then $RED, then $BACK"
if [ "$RED" = "#ffff0000" ] && [ "$BACK" = "$OWN" ]; then
    echo "PASS: a button's own background comes back after the app's"
else
    echo "FAIL: a button's own background comes back after the app's"
    EXIT_CODE=1
fi

"$ADB" -s "$EMULATOR_SERIAL" logcat -c
"$ADB" -s "$EMULATOR_SERIAL" shell cmd uimode night yes
check dark
if [ "$ACCENT" != "$LIGHT" ]; then
    echo "PASS: the accent follows dark mode"
else
    echo "FAIL: the accent follows dark mode"
    EXIT_CODE=1
fi
"$ADB" -s "$EMULATOR_SERIAL" shell cmd uimode night no

collect_logcat "system_style"
if grep -qE "$FATAL_PATTERNS" "$LOGCAT_FILE" 2>/dev/null; then
    echo "FAIL: Fatal crash detected during system style test"
    EXIT_CODE=1
fi

"$ADB" -s "$EMULATOR_SERIAL" uninstall "$PACKAGE" 2>/dev/null || true

exit $EXIT_CODE
