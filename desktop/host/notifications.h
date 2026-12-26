#pragma once

#include <QObject>
#include <QString>

#include "NotificationBridge.h"

// The desktop's notifications, one for each of the app's keys, where
// clicking one opens the app at its key: org.freedesktop.Notifications's
// on Linux, the user notification centre's on macOS (only in an app's
// bundle, else logged), and toasts on Windows.
class Notifications : public QObject {
public:
    // Without alert, this quietly changes the one with the same key if it still
    // shows.
    virtual void show(const QString &key, const QString &title, const QString &text, int kind, bool alert) = 0;
    virtual void cancel(const QString &key) = 0;
};

// Create the notifications of this system. CMake picks the file with their code.
Notifications *systemNotifications();

// The window shown and the app told it was opened at a notification's
// key. On the window's thread.
void notificationOpened(const QString &key);
