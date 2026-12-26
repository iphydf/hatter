#!/usr/bin/env bash
# Android image test: install image APK, assert all 3 ImageSource paths are exercised.
#
# Required env vars (set by emulator.nix harness):
#   ADB, EMULATOR_SERIAL, IMAGE_APK, PACKAGE, ACTIVITY, WORK_DIR
set -euo pipefail
source "$(dirname "$0")/helpers.sh"

EXIT_CODE=0

# We decode more pixels on larger screens.
"$ADB" -s "$EMULATOR_SERIAL" shell wm size 1440x3200
trap '"$ADB" -s "$EMULATOR_SERIAL" shell wm size reset' EXIT

start_app "$IMAGE_APK" "image"
wait_for_render "image"
wait_for_logcat "setImageData" 30 || true
collect_logcat "image"

# All 3 Image nodes created (type=6)
assert_logcat "$LOGCAT_FILE" "createNode.*type=6" "createNode(type=6) Image node"

# Test case 1: ImageResource — setStrProp with imageResource
assert_logcat "$LOGCAT_FILE" "setStrProp.*imageResource.*ic_launcher" "ImageResource: setStrProp with resource name"

# Test case 2: ImageData — setImageData called
assert_logcat "$LOGCAT_FILE" "setImageData.*node=.*bytes" "ImageData: setImageData called"

# Test case 3: ImageFile — setStrProp with imageFile
assert_logcat "$LOGCAT_FILE" "setStrProp.*imageFile" "ImageFile: setStrProp with file path"

# ScaleType set on image nodes
assert_logcat "$LOGCAT_FILE" "setNumProp.*scaleType" "ScaleType: setNumProp called"

# Android throws an exception if a view draws more than 100 MiB.
sleep 3
assert_ui_text "Image Demo" "the huge picture doesn't crash the app"

"$ADB" -s "$EMULATOR_SERIAL" uninstall "$PACKAGE" 2>/dev/null || true

exit $EXIT_CODE
