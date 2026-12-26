#!/usr/bin/env bash
# Common helper functions for iOS simulator test scripts.
# Source this file; do not run directly.
#
# Required env vars (set by simulator-all.nix harness):
#   SIM_UDID    — simulator UUID
#   BUNDLE_ID   — me.jappie.hatter
#   WORK_DIR    — temp dir for log files

# simctl gives this to the apps, which then log each change to a view.
export SIMCTL_CHILD_HATTER_LOG_CHANGES=1

# check_crashed
# Returns 0 if the app crashed, 1 if it still runs. We look for the process,
# because we only see the messages of the app itself in the log. The harness
# doesn't retry a test that prints "FATAL:".
check_crashed() {
    if pgrep -x Hatter > /dev/null; then
        return 1
    fi
    echo "FATAL: The app crashed"
}

# dump_ios_log LOGFILE LABEL
# Dumps recent log lines to stdout for CI visibility.
dump_ios_log() {
    local logfile="$1"
    local label="$2"
    echo ""
    echo "=== Log dump ($label) — last 40 lines ==="
    tail -40 "$logfile"
    echo "=== End log dump ==="
    echo ""
}

# wait_for_log LOGFILE PATTERN TIMEOUT_SECONDS
# Polls LOGFILE for PATTERN every 2s.
# Also checks for a crash each poll cycle.
# Returns 0 on success, 1 on timeout, 2 on fatal crash detected.
wait_for_log() {
    local logfile="$1"
    local pattern="$2"
    local timeout_seconds="$3"
    local elapsed=0
    while [ $elapsed -lt "$timeout_seconds" ]; do
        if grep -q "$pattern" "$logfile" 2>/dev/null; then
            echo "Found '$pattern' after ~${elapsed}s"
            return 0
        fi
        # Check for fatal errors every 10s
        if [ $((elapsed % 10)) -eq 0 ] && [ $elapsed -gt 0 ]; then
            if check_crashed; then
                echo "ERROR: Fatal crash detected while waiting for '$pattern'"
                return 2
            fi
        fi
        sleep 2
        elapsed=$((elapsed + 2))
    done
    echo "WARNING: '$pattern' not found after ${timeout_seconds}s"
    # One last check: was it a crash?
    if check_crashed; then
        return 2
    fi
    return 1
}

# assert_log LOGFILE PATTERN LABEL
# Greps LOGFILE for PATTERN, prints PASS/FAIL with LABEL.
# Sets EXIT_CODE=1 on failure (EXIT_CODE must be declared in caller).
assert_log() {
    local logfile="$1"
    local pattern="$2"
    local label="$3"
    if grep -qE "$pattern" "$logfile" 2>/dev/null; then
        echo "PASS: $label"
    else
        echo "FAIL: $label"
        # shellcheck disable=SC2034  # set for caller
        EXIT_CODE=1
    fi
}

# assert_no_log LOGFILE PATTERN LABEL
# As assert_log, for a pattern that must not appear.
assert_no_log() {
    if grep -qE "$2" "$1" 2>/dev/null; then
        echo "FAIL: $3"
        # shellcheck disable=SC2034  # set for caller
        EXIT_CODE=1
    else
        echo "PASS: $3"
    fi
}

# screenshot NAME
# Saves what the simulator shows as NAME.png in SCREENSHOT_DIR, if that's set.
screenshot() {
    if [ -n "${SCREENSHOT_DIR:-}" ]; then
        mkdir -p "$SCREENSHOT_DIR"
        xcrun simctl io "$SIM_UDID" screenshot "$SCREENSHOT_DIR/$1.png" >/dev/null 2>&1 || true
    fi
}

# get_full_log START_TIME OUTFILE
# Retrieves persistent log entries since START_TIME for BUNDLE_ID into OUTFILE.
get_full_log() {
    local start_time="$1"
    local outfile="$2"
    xcrun simctl spawn "$SIM_UDID" log show \
        --start "$start_time" \
        --predicate "subsystem == \"$BUNDLE_ID\"" \
        --style compact \
        --info \
        > "$outfile" 2>&1 || true
}

# start_app APP_PATH LABEL [LAUNCH_ARGS...]
# Installs app, starts log stream, launches.
# Sets: APP_START_TIME, STREAM_LOG, LOG_STREAM_PID.
start_app() {
    local app_path="$1"
    local label="$2"
    shift 2

    xcrun simctl install "$SIM_UDID" "$app_path"
    echo "App installed ($label)."

    APP_START_TIME=$(date "+%Y-%m-%d %H:%M:%S")

    STREAM_LOG="$WORK_DIR/${label}_stream.txt"
    : > "$STREAM_LOG"
    # Core Graphics complains if we draw with NaN.
    xcrun simctl spawn "$SIM_UDID" log stream \
        --level info \
        --predicate "subsystem == \"$BUNDLE_ID\" OR eventMessage CONTAINS \"invalid numeric value\"" \
        --style compact \
        > "$STREAM_LOG" 2>&1 &
    LOG_STREAM_PID=$!
    # Wait for the header of the log, so that we see how the app starts.
    for _ in {1..20}; do
        sleep 1
        if grep -q "^Timestamp" "$STREAM_LOG"; then break; fi
    done

    xcrun simctl launch "$SIM_UDID" "$BUNDLE_ID" "$@"
}

# wait_for_render LABEL [LAUNCH_ARGS...]
# Waits for "setRoot" with retry+relaunch. Aborts on fatal crash.
# Uses STREAM_LOG set by start_app.
wait_for_render() {
    local label="$1"
    shift

    local render_done=0
    local wait_rc=0
    wait_for_log "$STREAM_LOG" "setRoot" 60 || wait_rc=$?
    if [ $wait_rc -eq 2 ]; then
        dump_ios_log "$STREAM_LOG" "$label"
        echo "FATAL: Native library failed to load — aborting"
        exit 1
    fi
    if [ $wait_rc -eq 0 ]; then
        render_done=1
    fi

    if [ $render_done -eq 0 ]; then
        # Show whether the app hangs or only its log is missing.
        dump_ios_log "$STREAM_LOG" "$label"
        sample "$(pgrep -nx Hatter)" 1 -file "$WORK_DIR/sample.txt" || true
        head -150 "$WORK_DIR/sample.txt" || true
        screenshot "$label-no-render"
        echo "WARNING: setRoot not found — retrying with relaunch"
        xcrun simctl terminate "$SIM_UDID" "$BUNDLE_ID" 2>/dev/null || true
        sleep 1
        : > "$STREAM_LOG"
        xcrun simctl launch "$SIM_UDID" "$BUNDLE_ID" "$@"
        wait_for_log "$STREAM_LOG" "setRoot" 60 || true
    fi
}

# collect_logs LABEL
# Kills log stream, retrieves persistent log with fallback to stream log.
# Sets: FULL_LOG.
collect_logs() {
    local label="$1"

    kill "$LOG_STREAM_PID" 2>/dev/null || true
    sleep 1

    FULL_LOG="$WORK_DIR/${label}_full.txt"
    get_full_log "$APP_START_TIME" "$FULL_LOG"

    if ! grep -q "setRoot" "$FULL_LOG" 2>/dev/null; then
        echo "  'log show' empty/incomplete, using stream log"
        FULL_LOG="$STREAM_LOG"
    fi
}

# cleanup_app
# Takes a screenshot, terminates app, kills log stream, uninstalls.
cleanup_app() {
    screenshot "$(basename "$0" .sh)"
    xcrun simctl terminate "$SIM_UDID" "$BUNDLE_ID" 2>/dev/null || true
    kill "$LOG_STREAM_PID" 2>/dev/null || true
    xcrun simctl uninstall "$SIM_UDID" "$BUNDLE_ID" 2>/dev/null || true
}
