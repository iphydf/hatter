#ifndef NOTIFICATION_BRIDGE_H
#define NOTIFICATION_BRIDGE_H

/*
 * Platform-agnostic notification bridge.
 *
 * Shows and cancels notifications from any thread, also while no screen
 * is open. A notification replaces the earlier one with the same key, and
 * tapping it reports the key to the app.
 *
 * Without a platform's implementation, the calls are logged.
 */

/* What a notification is about. A ringing one is a call, whose channel plays the ringtone
 * until it is cancelled or tapped. */
enum {
    NOTIFICATION_MESSAGE = 0,
    NOTIFICATION_RINGING_CALL = 1,
    NOTIFICATION_MISSED_CALL = 2,
};

/* Haskell calls these functions of the platform as notification_show and so on. If
 * a platform leaves one out, calls to it do nothing. */
typedef struct NotificationBridge {
    /* Show a notification. text can have several lines, and the newest is the last one.
     * kind is one of the above. Without alert, we quietly change the notification with
     * the same key. This does nothing if the user dismissed it. */
    void (*show)(const char *key, const char *channel, const char *icon,
                 const char *title, const char *text, int kind, int alert);

    void (*cancel)(const char *key);

    /* Tell the foreground service of the app to show the current call. The buttons use
     * key. title is the name of the other person. The call started at since, in Unix
     * milliseconds. If title is empty, there is no call. */
    void (*ongoing)(const char *key, const char *title, long long since);

    /* Set the status text of the background service. */
    void (*status)(const char *text);

    /* Set whether the app runs in the background (1) or not (0). This also applies when
     * the phone starts. */
    void (*run_in_background)(int on);

    /* Ask the background service of the app to stop. This ends the process. */
    void (*stop_background)(void);

    /* Show the app over the lock screen and turn the screen on (1), or stop doing that
     * (0). This is for calls, also while they ring. */
    void (*over_lock_screen)(int on);

    /* Check if a call can ring over the lock screen. The user can forbid this. */
    int (*full_screen_allowed)(void);

    /* Open the setting that lets calls ring over the lock screen. */
    void (*allow_full_screen)(void);

    /* Check if the user lets the app show notifications. On iOS, this is also true if
     * iOS hasn't asked the user yet. */
    int (*allowed)(void);

    /* Open the setting that lets the app show notifications. */
    void (*allow)(void);

    /* Keep the screen on while the app is visible (1), or let it turn off by itself (0).
     * This is for calls. */
    void (*keep_screen_on)(int on);

    /* Remove all pushes with a key prefix, and hide new ones until the app is closed.
     * This does nothing in the background. Only iOS shows pushes without the app. An
     * extension can give them a key. */
    void (*hide_pushes)(const char *prefix);

    /* Show a number on the app icon, or none for 0. Only iOS has this. */
    void (*badge)(int count);
} NotificationBridge;

/* Register the functions of the platform. The struct must stay valid. */
void notification_register_impl(const NotificationBridge *impl);

#endif /* NOTIFICATION_BRIDGE_H */
