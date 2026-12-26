// The user notification centre's notifications, for an app in its bundle:
// macOS gives them to no other program, so outside one (as the host's
// tests are) they're only logged.

#include "notifications.h"

#include <QCoreApplication>
#include <QMetaObject>

#import <Foundation/Foundation.h>
#import <UserNotifications/UserNotifications.h>

// Shown while the app is in front too, as on the other desktops, and the
// app opened at the key of the one clicked.
@interface HatterNotificationDelegate : NSObject <UNUserNotificationCenterDelegate>
@end

@implementation HatterNotificationDelegate

- (void)userNotificationCenter:(UNUserNotificationCenter *)center
       willPresentNotification:(UNNotification *)notification
         withCompletionHandler:(void (^)(UNNotificationPresentationOptions))completionHandler
{
    // One without a sound only changes what's in the list.
    completionHandler(notification.request.content.sound
                          ? UNNotificationPresentationOptionBanner | UNNotificationPresentationOptionList
                                | UNNotificationPresentationOptionSound
                          : UNNotificationPresentationOptionList);
}

- (void)userNotificationCenter:(UNUserNotificationCenter *)center
    didReceiveNotificationResponse:(UNNotificationResponse *)response
             withCompletionHandler:(void (^)(void))completionHandler
{
    const QString key = QString::fromNSString(response.notification.request.identifier);
    QMetaObject::invokeMethod(qApp, [key] { notificationOpened(key); });
    completionHandler();
}

@end

namespace {

class CentreNotifications : public Notifications {
public:
    // Before the app has started, so a click that starts it reaches it too.
    CentreNotifications()
    {
        if (NSBundle.mainBundle.bundleIdentifier) {
            delegate = [[HatterNotificationDelegate alloc] init];
            UNUserNotificationCenter.currentNotificationCenter.delegate = delegate;
        }
    }
    void show(const QString &key, const QString &title, const QString &text, int kind, bool alert) override;
    void cancel(const QString &key) override;

private:
    // The centre doesn't keep it. This is null outside a bundle.
    HatterNotificationDelegate *delegate = nil;
};

// In place of the one with the same key, once the user lets the app
// notify, as macOS asks them the first time. A call as any other: banners
// go after a while, alerts (if the user chose those) stay until closed.
void CentreNotifications::show(const QString &key, const QString &title, const QString &text, int, bool alert)
{
    if (!delegate) {
        qInfo("notification %s: %s", qUtf8Printable(key), qUtf8Printable(title));
        return;
    }
    UNMutableNotificationContent *content = [[UNMutableNotificationContent alloc] init];
    content.title = title.toNSString();
    content.body = text.toNSString();
    if (alert) {
        content.sound = UNNotificationSound.defaultSound;
    } else if (@available(macOS 12.0, *)) {
        content.interruptionLevel = UNNotificationInterruptionLevelPassive;
    }
    UNNotificationRequest *request = [UNNotificationRequest requestWithIdentifier:key.toNSString()
                                                                          content:content
                                                                          trigger:nil];
    UNUserNotificationCenter *notifications = UNUserNotificationCenter.currentNotificationCenter;
    if (!alert) {
        [notifications getDeliveredNotificationsWithCompletionHandler:^(NSArray<UNNotification *> *delivered) {
            for (UNNotification *shown in delivered) {
                if ([shown.request.identifier isEqualToString:request.identifier]) {
                    [notifications addNotificationRequest:request withCompletionHandler:nil];
                    return;
                }
            }
        }];
        return;
    }
    // Answered later, when key is gone: the request has it.
    [notifications requestAuthorizationWithOptions:UNAuthorizationOptionAlert | UNAuthorizationOptionSound
                                 completionHandler:^(BOOL granted, NSError *error) {
                                     if (granted) {
                                         [notifications addNotificationRequest:request
                                                         withCompletionHandler:^(NSError *added) {
                                                             if (added) {
                                                                 qWarning("notification %s not shown: %s",
                                                                          request.identifier.UTF8String,
                                                                          added.localizedDescription.UTF8String);
                                                             }
                                                         }];
                                     } else {
                                         qInfo("notification %s: not allowed (%s)", request.identifier.UTF8String,
                                               error ? error.localizedDescription.UTF8String : "by the user");
                                     }
                                 }];
}

void CentreNotifications::cancel(const QString &key)
{
    if (delegate) {
        NSArray<NSString *> *keys = @[ key.toNSString() ];
        [UNUserNotificationCenter.currentNotificationCenter removeDeliveredNotificationsWithIdentifiers:keys];
        [UNUserNotificationCenter.currentNotificationCenter removePendingNotificationRequestsWithIdentifiers:keys];
    }
}

} // namespace

Notifications *systemNotifications()
{
    return new CentreNotifications;
}
