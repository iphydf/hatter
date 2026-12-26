#!/usr/bin/env bash
# Node pool integration test (iOS Simulator).
#
# Verifies that all 300 nodes render.
# Requires NODEPOOL_APP to be set.
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "$0")" && pwd)"
source "$SCRIPT_DIR/helpers.sh"

EXIT_CODE=0

echo "=== Node Pool Test (iOS) ==="

start_app "$NODEPOOL_APP" "nodepool"
wait_for_log "$STREAM_LOG" "createNode.*-> 300" 60 || true

LOGFILE="$WORK_DIR/log_nodepool_ios.txt"
get_full_log "$APP_START_TIME" "$LOGFILE"

# Assert: setRoot was called (full UI rendered)
assert_log "$LOGFILE" "setRoot" "setRoot called — full UI rendered"

# Assert: node 300 was created
assert_log "$LOGFILE" "createNode.*-> 300" "All 300 nodes created"

cleanup_app

exit $EXIT_CODE
