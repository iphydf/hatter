#include <QDBusConnection>
#include <QDBusMessage>
#include <QDBusReply>
#include <QGuiApplication>
#include <QHash>
#include <QThread>

#include "notifications.h"

namespace {

const QString notifier = QStringLiteral("org.freedesktop.Notifications");
const QString notifierPath = QStringLiteral("/org/freedesktop/Notifications");

class DBusNotifications : public Notifications {
    Q_OBJECT

public:
    DBusNotifications();
    void show(const QString &key, const QString &title, const QString &text, int kind, bool alert) override;
    void cancel(const QString &key) override;

private slots:
    void activation(uint id, const QString &token);
    void invoked(uint id, const QString &action);
    void closed(uint id, uint reason);

private:
    QHash<QString, uint> ids;
};

// We use a separate thread because each call waits for the reply. It contains
// the ID that we need to replace or close the notification.
DBusNotifications::DBusNotifications()
{
    auto *thread = new QThread;
    thread->setObjectName(QStringLiteral("hatter notifications"));
    thread->start();
    moveToThread(thread);
    QDBusConnection bus = QDBusConnection::sessionBus();
    bus.connect(notifier, notifierPath, notifier, QStringLiteral("ActivationToken"), this,
                SLOT(activation(uint, QString)));
    bus.connect(notifier, notifierPath, notifier, QStringLiteral("ActionInvoked"), this, SLOT(invoked(uint, QString)));
    bus.connect(notifier, notifierPath, notifier, QStringLiteral("NotificationClosed"), this, SLOT(closed(uint, uint)));
}

// In place of the one with the same key. A ringing call stays until it's
// answered or cancelled.
void DBusNotifications::show(const QString &key, const QString &title, const QString &text, int kind, bool alert)
{
    if (!alert && !ids.contains(key)) {
        return;
    }
    QDBusMessage notify = QDBusMessage::createMethodCall(notifier, notifierPath, notifier, QStringLiteral("Notify"));
    const QVariantMap hints{
        {QStringLiteral("category"), kind == NOTIFICATION_RINGING_CALL ? QStringLiteral("call.incoming")
                                     : kind == NOTIFICATION_MISSED_CALL ? QStringLiteral("call.unanswered")
                                                                        : QStringLiteral("im.received")},
        {QStringLiteral("urgency"), QVariant::fromValue<uchar>(kind == NOTIFICATION_RINGING_CALL ? 2 : 1)},
        {QStringLiteral("suppress-sound"), !alert},
    };
    // Escape the text because servers show markup in it. Some of them don't say
    // so, such as dunst.
    notify << QGuiApplication::applicationDisplayName() << ids.value(key) << QString() << title
           << text.toHtmlEscaped() << QStringList{QStringLiteral("default"), QStringLiteral("Open")} << hints
           << (kind == NOTIFICATION_RINGING_CALL ? 0 : -1);
    const QDBusReply<uint> id = QDBusConnection::sessionBus().call(notify);
    if (id.isValid()) {
        ids.insert(key, id);
    }
}

void DBusNotifications::cancel(const QString &key)
{
    const uint id = ids.take(key);
    if (id) {
        QDBusMessage close =
            QDBusMessage::createMethodCall(notifier, notifierPath, notifier, QStringLiteral("CloseNotification"));
        close << id;
        QDBusConnection::sessionBus().asyncCall(close);
    }
}

// The server sends this just before ActionInvoked. On Wayland, we can only
// raise the window with this token. Qt reads it from the environment.
void DBusNotifications::activation(uint id, const QString &token)
{
    if (!ids.key(id).isEmpty() && QGuiApplication::platformName().startsWith(QLatin1String("wayland"))) {
        QMetaObject::invokeMethod(qApp, [token] { qputenv("XDG_ACTIVATION_TOKEN", token.toUtf8()); });
    }
}

void DBusNotifications::invoked(uint id, const QString &)
{
    const QString key = ids.key(id);
    if (!key.isEmpty()) {
        QMetaObject::invokeMethod(qApp, [key] { notificationOpened(key); });
    }
}

void DBusNotifications::closed(uint id, uint)
{
    ids.remove(ids.key(id));
}

} // namespace

Notifications *systemNotifications()
{
    return new DBusNotifications;
}

#include "notifications_dbus.moc"
