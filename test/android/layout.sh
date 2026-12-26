#!/usr/bin/env bash
# Android layout test: install layout APK, assert each box is where its label
# says (see Hatter.LayoutCases).
#
# Required env vars (set by emulator.nix harness):
#   ADB, EMULATOR_SERIAL, LAYOUT_APK, PACKAGE, ACTIVITY, WORK_DIR
set -euo pipefail
source "$(dirname "$0")/helpers.sh"

EXIT_CODE=0

start_app "$LAYOUT_APK" "layout"
wait_for_render "layout"
sleep 3

DUMP="$WORK_DIR/layout_ui.xml"
dump_ok=0
for attempt in 1 2 3; do
    if "$ADB" -s "$EMULATOR_SERIAL" shell uiautomator dump /data/local/tmp/ui.xml 2>&1 | grep -q "dumped"; then
        "$ADB" -s "$EMULATOR_SERIAL" pull /data/local/tmp/ui.xml "$DUMP" 2>/dev/null
        dump_ok=1
        break
    fi
    sleep 5
done
if [ $dump_ok -eq 0 ]; then
    echo "FAIL: Could not dump layout view hierarchy"
    exit 1
fi

# We get "label|x1|y1|x2|y2" for all views with a label. A screen comes before
# its boxes.
BOXES=0
while IFS='|' read -r LABEL x1 y1 x2 y2; do
    if [ "$LABEL" = screen ]; then
        LEFT=$x1
        TOP=$y1
        continue
    fi
    BOXES=$((BOXES + 1))
    PLACE="$((x1 - LEFT)) $((y1 - TOP)) $((x2 - x1)) $((y2 - y1))"
    if [ "$PLACE" = "$LABEL" ]; then
        echo "PASS: a box is at $LABEL"
    else
        echo "FAIL: a box is at $PLACE, not at $LABEL"
        EXIT_CODE=1
    fi
done < <(grep -oE 'content-desc="(screen|[0-9 ]+)"[^>]*bounds="[^"]*"' "$DUMP" \
    | sed -E 's/content-desc="([^"]*)".*bounds="\[([0-9]+),([0-9]+)\]\[([0-9]+),([0-9]+)\]"/\1|\2|\3|\4|\5/')
if [ $BOXES -lt 38 ]; then
    echo "FAIL: found only $BOXES boxes"
    EXIT_CODE=1
fi

"$ADB" -s "$EMULATOR_SERIAL" uninstall "$PACKAGE" 2>/dev/null || true

exit $EXIT_CODE
