#include "notifications.h"

#include "host.h"

void notificationOpened(const QString &key)
{
    if (host->window) {
        host->window->show();
        host->window->raise();
        host->window->requestActivate();
    }
    host->app.notified(host->app.ctx, key.toUtf8().constData());
}

// Any thread can call these functions. The work happens on the thread that
// owns the notifications.
extern "C" const NotificationBridge *hatter_qt_notifications(void)
{
    static NotificationBridge bridge{};
    bridge.show = [](const char *key, const char *, const char *, const char *title, const char *text, int kind,
                     int alert) {
        Notifications *const to = host->notifications;
        QMetaObject::invokeMethod(to, [to, key = QString::fromUtf8(key), title = QString::fromUtf8(title),
                                       text = QString::fromUtf8(text), kind, alert] {
            to->show(key, title, text, kind, alert != 0);
        });
    };
    bridge.cancel = [](const char *key) {
        Notifications *const to = host->notifications;
        QMetaObject::invokeMethod(to, [to, key = QString::fromUtf8(key)] { to->cancel(key); });
    };
    return &bridge;
}
