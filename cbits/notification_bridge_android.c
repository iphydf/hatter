/*
 * Android implementation of the notification bridge.
 *
 * We call static methods of HatterNotifications with the Application. This works in
 * any thread and without an activity.
 */

#include "NotificationBridge.h"
#include "jni_helpers.h"

static jclass g_class = NULL;

static void show(const char *key, const char *channel, const char *icon, const char *title, const char *text,
                 int kind, int alert)
{
    CALL_JAVA(g_class, "show", java_context(), java_text(key), java_text(channel), java_text(icon),
              java_text(title), java_text(text), java_int(kind), java_boolean(alert));
}

static void ongoing(const char *key, const char *title, long long since)
{
    CALL_JAVA(g_class, "setOngoing", java_text(key), java_text(title), java_long(since));
}

static void cancel(const char *key) { CALL_JAVA(g_class, "cancel", java_context(), java_text(key)); }
static void status(const char *text) { CALL_JAVA(g_class, "setStatus", java_text(text)); }
static void run_in_background(int on) { CALL_JAVA(g_class, "runInBackground", java_context(), java_boolean(on)); }
static void stop_background(void) { CALL_JAVA(g_class, "stopBackground"); }
static void over_lock_screen(int on) { CALL_JAVA(g_class, "overLockScreen", java_boolean(on)); }
static void keep_screen_on(int on) { CALL_JAVA(g_class, "keepScreenOn", java_boolean(on)); }
static void allow_full_screen(void) { CALL_JAVA(g_class, "allowFullScreen", java_context()); }
static void allow(void) { CALL_JAVA(g_class, "allow", java_context()); }

/* Whether the user allows something. If Java fails, we assume so. */
static int is_allowed(JavaResult result) { return result.failed || result.number; }

static int allowed(void)
{
    return is_allowed(CALL_JAVA_RETURNING(JAVA_BOOLEAN, g_class, "allowed", java_context()));
}

static int full_screen_allowed(void)
{
    return is_allowed(CALL_JAVA_RETURNING(JAVA_BOOLEAN, g_class, "fullScreenAllowed", java_context()));
}

/* Set up the bridge. Called from JNI_OnLoad. */
void setup_android_notification_bridge(JNIEnv *env)
{
    static const NotificationBridge bridge = {
        .show = show,
        .cancel = cancel,
        .ongoing = ongoing,
        .status = status,
        .run_in_background = run_in_background,
        .stop_background = stop_background,
        .over_lock_screen = over_lock_screen,
        .full_screen_allowed = full_screen_allowed,
        .allow_full_screen = allow_full_screen,
        .allowed = allowed,
        .allow = allow,
        .keep_screen_on = keep_screen_on,
    };
    g_class = hatter_java_class(env, "me/jappie/hatter/HatterNotifications");
    notification_register_impl(&bridge);
}
