#!/usr/bin/env bash
# iOS gallery test: the widgets of a messenger, page by page.
#
# Checks that a lazy column only has rows for what shows, and that one kept at
# its end shows the last item first. The screenshots are for looking at. What
# needs a finger is in GalleryUITests.swift.
#
# Required env vars (set by simulator-all.nix harness):
#   SIM_UDID, BUNDLE_ID, GALLERY_APP, WORK_DIR
set -euo pipefail
source "$(dirname "$0")/helpers.sh"

EXIT_CODE=0
started=$(date +%s)

for page in chats chat controls; do
    export SIMCTL_CHILD_GALLERY_PAGE="$page"
    start_app "$GALLERY_APP" "gallery-$page"
    wait_for_render "gallery-$page"
    sleep 3
    screenshot "gallery-$page"
    # Don't match our own filter in the first line of the log.
    assert_no_log "$STREAM_LOG" "passed an invalid numeric value" "no NaN in our drawing"
    case $page in
    chats)
        assert_log "$STREAM_LOG" "createNode\(type=11\)" "a lazy column"
        assert_log "$STREAM_LOG" 'text="Contact 1"' "its first row"
        assert_no_log "$STREAM_LOG" 'text="Contact 60"' "no row for an item far away"
        ;;
    chat)
        assert_log "$STREAM_LOG" 'text="Message 60\.' "the last message"
        assert_no_log "$STREAM_LOG" 'text="Message 1\.' "no row for the first message"
        xcrun simctl ui "$SIM_UDID" appearance dark
        sleep 3
        screenshot "gallery-$page-dark"
        xcrun simctl ui "$SIM_UDID" appearance light
        ;;
    esac
    cleanup_app
done

xcodebuild test -project "$WORK_DIR/gallery-proj/Hatter.xcodeproj" -scheme HatterUITests \
    -destination "platform=iOS Simulator,id=$SIM_UDID" -only-testing HatterUITests/GalleryUITests \
    CODE_SIGN_IDENTITY=- CODE_SIGNING_ALLOWED=NO || EXIT_CODE=1

# Check for crashes that the tests didn't notice.
python3 "$(dirname "$0")/crashes.py" "$started" || EXIT_CODE=1

exit $EXIT_CODE
