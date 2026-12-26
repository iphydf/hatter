#!/usr/bin/env bash
# Android notification test: show, cancel, change and tap a notification. Then
# call all other functions and check that Java has them and that none throws an
# exception. The app only logs those. In the end, stop the background service and
# check that it starts again after an update.
#
# Required env vars (set by emulator.nix harness):
#   ADB, EMULATOR_SERIAL, NOTIFICATION_APK, PACKAGE, ACTIVITY, WORK_DIR
set -euo pipefail
source "$(dirname "$0")/helpers.sh"

# The IDs of the notifications of the demo and of the background service.
MESSAGE=0
SERVICE=1

# wait_for_notification ID TEXT
# Waits until the notification shows TEXT. If TEXT is empty, waits until there
# is no notification.
wait_for_notification() {
    local shown
    for _ in $(seq 15); do
        shown=$("$ADB" -s "$EMULATOR_SERIAL" shell dumpsys notification --noredact \
            | sed -n "/NotificationRecord(.*pkg=$PACKAGE .* id=$1 /,/android\.text=/s/.*android\.text=String (\(.*\))/\1/p")
        if [ "$shown" = "$2" ]; then
            echo "PASS: notification $1 is '$2'"
            return 0
        fi
        sleep 1
    done
    echo "FAIL: notification $1 is '$shown', not '$2'"
    return 1
}

# tap TEXT
# Taps TEXT once it's on the screen.
tap() {
    wait_for_ui_text "$1" 30
    tap_button "$1"
}

# Turn off heads-up notifications. They cover the buttons.
"$ADB" -s "$EMULATOR_SERIAL" shell settings put global heads_up_notifications_enabled 0
install_apk "$NOTIFICATION_APK" || { echo "FAIL: install_apk"; exit 1; }
# Before Android 13, there is no such permission. Without it, the app would ask for it at
# the start because of the background service.
"$ADB" -s "$EMULATOR_SERIAL" shell pm grant "$PACKAGE" android.permission.POST_NOTIFICATIONS 2>/dev/null || true
"$ADB" -s "$EMULATOR_SERIAL" logcat -c
"$ADB" -s "$EMULATOR_SERIAL" shell am start -n "$PACKAGE/$ACTIVITY"
wait_for_render "notification"

tap "Show"
wait_for_notification $MESSAGE "First message"
tap "Cancel"
wait_for_notification $MESSAGE ""
tap "Show"
wait_for_notification $MESSAGE "First message"
tap "Change"
wait_for_notification $MESSAGE "Second message"

"$ADB" -s "$EMULATOR_SERIAL" shell cmd statusbar expand-notifications
tap "Hello"
wait_for_logcat "Notification opened: demo" 30

tap "Call the rest"
wait_for_logcat "Called the rest: (True" 30
wait_for_logcat "act=android.settings.APP_NOTIFICATION_SETTINGS" 30
wait_for_logcat "act=android.intent.action.VIEW dat=content://$PACKAGE.files/.* typ=text/plain" 30
wait_for_notification $SERVICE "Running"
# Android sets this flag in the next frame.
KEEPS_ON=0
for _ in $(seq 15); do
    if "$ADB" -s "$EMULATOR_SERIAL" shell dumpsys window windows \
        | sed -n "/Window{.*$PACKAGE/,/Window #/p" | grep "KEEP_SCREEN_ON"; then
        KEEPS_ON=1
        break
    fi
    sleep 1
done
[ $KEEPS_ON -eq 1 ] || { echo "FAIL: the window doesn't keep the screen on"; exit 1; }

APP_LOG="$WORK_DIR/notification_app.txt"
APP_PID=$("$ADB" -s "$EMULATOR_SERIAL" shell pidof "$PACKAGE")
"$ADB" -s "$EMULATOR_SERIAL" logcat -d --pid="$APP_PID" > "$APP_LOG"
if grep -E "Java exception thrown|System\.err" "$APP_LOG"; then
    echo "FAIL: a call failed in Java"
    exit 1
fi
echo "PASS: no call failed in Java"

# Go back from the settings. The service ends the app and removes the notification.
"$ADB" -s "$EMULATOR_SERIAL" shell am start -n "$PACKAGE/$ACTIVITY"
tap "Stop"
wait_for_notification $SERVICE ""
STOPPED=0
for _ in $(seq 15); do
    if ! "$ADB" -s "$EMULATOR_SERIAL" shell pidof "$PACKAGE"; then
        STOPPED=1
        break
    fi
    sleep 1
done
[ $STOPPED -eq 1 ] || { echo "FAIL: the app still runs"; exit 1; }
echo "PASS: the app doesn't run any more"

"$ADB" -s "$EMULATOR_SERIAL" install -r -t "$NOTIFICATION_APK"
wait_for_notification $SERVICE "Ready"

"$ADB" -s "$EMULATOR_SERIAL" uninstall "$PACKAGE" 2>/dev/null || true
