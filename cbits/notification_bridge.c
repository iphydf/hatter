/*
 * Platform-agnostic notification bridge dispatcher.
 *
 * Without a platform, the calls are logged so tests can see them.
 */

#include "NotificationBridge.h"
#include "bridge.h"

#define BRIDGE "NotificationBridge"

static const NotificationBridge *g_impl = NULL;

void notification_register_impl(const NotificationBridge *impl)
{
    g_impl = impl;
}

void notification_show(const char *key, const char *channel, const char *icon,
                       const char *title, const char *text, int kind, int alert)
{
    CALL_PLATFORM_OR_LOG(show, (key, channel, icon, title, text, kind, alert),
                         "show %s: %s%s%s\n%s", key, title,
                         kind == NOTIFICATION_RINGING_CALL ? " (ringing)" :
                         kind == NOTIFICATION_MISSED_CALL ? " (missed call)" : "",
                         alert ? "" : " (quietly)", text);
}

void notification_cancel(const char *key) { CALL_PLATFORM_OR_LOG(cancel, (key), "cancel %s", key); }

void notification_ongoing(const char *key, const char *title, long long since)
{
    CALL_PLATFORM_OR_LOG(ongoing, (key, title, since), "ongoing %s: %s", key, title);
}

void notification_status(const char *text) { CALL_PLATFORM_OR_LOG(status, (text), "status %s", text); }
void notification_run_in_background(int on) { CALL_PLATFORM_OR_LOG(run_in_background, (on), "in background: %d", on); }
void notification_stop_background(void) { CALL_PLATFORM_OR_LOG(stop_background, (), "stop background"); }
void notification_over_lock_screen(int on) { CALL_PLATFORM_OR_LOG(over_lock_screen, (on), "over lock screen: %d", on); }
int notification_full_screen_allowed(void) { return CALL_PLATFORM_OR_DEFAULT(full_screen_allowed, (), 1); }
void notification_allow_full_screen(void) { CALL_PLATFORM_OR_LOG(allow_full_screen, (), "allow full screen"); }
int notification_allowed(void) { return CALL_PLATFORM_OR_DEFAULT(allowed, (), 1); }
void notification_allow(void) { CALL_PLATFORM_OR_LOG(allow, (), "allow notifications"); }
void notification_keep_screen_on(int on) { CALL_PLATFORM_OR_LOG(keep_screen_on, (on), "keep screen on: %d", on); }
void notification_hide_pushes(const char *prefix) { CALL_PLATFORM(hide_pushes, (prefix)); }
void notification_badge(int count) { CALL_PLATFORM(badge, (count)); }
