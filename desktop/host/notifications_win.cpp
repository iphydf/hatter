#include <QCryptographicHash>
#include <QGuiApplication>
#include <QRegularExpression>

#include "notifications.h"
#include "toasts_win.h"

namespace {

// Text in a toast's XML.
QString xml(const QString &text)
{
    return text.toHtmlEscaped();
}

// A toast's tag, at most 64 characters, for a key of any length.
std::wstring tag(const QString &key)
{
    const QByteArray hash = QCryptographicHash::hash(key.toUtf8(), QCryptographicHash::Sha1).toHex();
    return QString::fromLatin1(hash).toStdWString();
}

// The app's ID for Windows, from its name.
std::wstring appId()
{
    QString id = QStringLiteral("Hatter.") + QCoreApplication::applicationName();
    id.replace(QRegularExpression(QStringLiteral("[^A-Za-z0-9.-]")), QStringLiteral("-"));
    return id.left(128).toStdWString();
}

class ToastNotifications : public Notifications {
public:
    void show(const QString &key, const QString &title, const QString &text, int kind, bool alert) override;
    void cancel(const QString &key) override { toasts.remove(tag(key)); }

private:
    Toasts toasts{appId(), QGuiApplication::applicationDisplayName().toStdWString()};
};

// In place of the one with the same key. A ringing call stays on the
// screen until it's answered or cancelled.
void ToastNotifications::show(const QString &key, const QString &title, const QString &text, int kind, bool alert)
{
    const bool ringing = kind == NOTIFICATION_RINGING_CALL;
    const QString toast = QStringLiteral("<toast launch=\"%1\"%2><visual><binding template=\"ToastGeneric\">"
                                         "<text>%3</text><text>%4</text></binding></visual>%5</toast>")
                              .arg(xml(key), ringing ? QStringLiteral(" scenario=\"incomingCall\"") : QString(),
                                   xml(title), xml(text),
                                   ringing ? QStringLiteral("<actions><action content=\"Open\" arguments=\"%1\"/>"
                                                            "</actions>")
                                                 .arg(xml(key))
                                           : QString());
    // Clicked on a thread of Windows'.
    const std::string stopped = toasts.show(tag(key), toast.toStdWString(), alert, [key] {
        QMetaObject::invokeMethod(qApp, [key] { notificationOpened(key); });
    });
    if (!stopped.empty()) {
        qWarning("notification %s not shown: %s", qUtf8Printable(key), stopped.c_str());
    }
}

} // namespace

Notifications *systemNotifications()
{
    return new ToastNotifications;
}
