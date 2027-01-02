#!/usr/bin/env bash
# Node pool integration test (Android).
#
# Verifies that all 300 nodes render.
# Requires NODEPOOL_APK to be set.
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "$0")" && pwd)"
source "$SCRIPT_DIR/helpers.sh"

EXIT_CODE=0

echo "=== Node Pool Test ==="

start_app "$NODEPOOL_APK" "nodepool"

wait_for_ui_text "Item 1" 120 || EXIT_CODE=1

# Assert: the window has all 299 texts. We don't look for the nodes in the log,
# because Android drops lines if an app logs hundreds of them at once.
TEXTS=$("$ADB" -s "$EMULATOR_SERIAL" shell dumpsys activity top | grep -c "TextView{" || true)
if [ "$TEXTS" -ge 299 ]; then
    echo "PASS: All 300 nodes rendered"
else
    echo "FAIL: Only $TEXTS of 299 texts rendered"
    EXIT_CODE=1
fi

# Uninstall
"$ADB" -s "$EMULATOR_SERIAL" uninstall "$PACKAGE" 2>/dev/null || true

exit $EXIT_CODE
