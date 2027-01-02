/*
 * iOS implementation of the notification bridge, on the user notification
 * centre.
 *
 * Compiled by Xcode, not GHC. Hatter calls it from any thread.
 */

#import <UIKit/UIKit.h>
#import <UserNotifications/UserNotifications.h>

#import "NotificationsIOS.h"
#include "Hatter.h"
#include "NotificationBridge.h"

#define LOG_TAG "NotificationBridge"
#include "LogIOS.h"

/* ---- Notifications ---- */

/* The prefixes from notification_hide_pushes. We only use them on the main
 * thread. */
static NSMutableSet<NSString *> *g_hidden;

/* Whether this came through Apple and not from the app itself. */
static BOOL is_push(UNNotification *notification)
{
    return [notification.request.trigger isKindOfClass:UNPushNotificationTrigger.class];
}

/* The key of our own notifications is their identifier. An extension can set
 * "key" in userInfo for a push. */
static NSString *key_of(UNNotification *notification)
{
    if (!is_push(notification)) {
        return notification.request.identifier;
    }
    NSString *key = notification.request.content.userInfo[@"key"];
    return [key isKindOfClass:NSString.class] ? key : @"";
}

static BOOL has_prefix(NSString *key, NSString *prefix)
{
    return prefix.length == 0 || [key hasPrefix:prefix];
}

static BOOL is_hidden(UNNotification *notification)
{
    if (is_push(notification)) {
        for (NSString *prefix in g_hidden) {
            if (has_prefix(key_of(notification), prefix)) {
                return YES;
            }
        }
    }
    return NO;
}

@interface HatterNotificationDelegate : NSObject <UNUserNotificationCenterDelegate>
@end

@implementation HatterNotificationDelegate

/* The app is in front. A notification without a sound only changes the list.
 * Hidden pushes stay in the list. The app may not have the message yet. */
- (void)userNotificationCenter:(UNUserNotificationCenter *)center
       willPresentNotification:(UNNotification *)notification
         withCompletionHandler:(void (^)(UNNotificationPresentationOptions))completionHandler
{
    dispatch_async(dispatch_get_main_queue(), ^{
        completionHandler(notification.request.content.sound && !is_hidden(notification)
                              ? UNNotificationPresentationOptionBanner | UNNotificationPresentationOptionList
                                    | UNNotificationPresentationOptionSound
                              : UNNotificationPresentationOptionList);
    });
}

- (void)userNotificationCenter:(UNUserNotificationCenter *)center
    didReceiveNotificationResponse:(UNNotificationResponse *)response
             withCompletionHandler:(void (^)(void))completionHandler
{
    NSString *key = key_of(response.notification);
    dispatch_async(dispatch_get_main_queue(), ^{
        /* A push without a key only opens the app. */
        if (key.length > 0) {
            haskellOnNotificationOpened(hatter_context(), key.UTF8String);
        }
        completionHandler();
    });
}

@end

/* Retain the delegate, because the notification centre doesn't. */
static HatterNotificationDelegate *g_delegate;

/* When the app last alerted with each notification or cancelled it. Showing one
 * takes a moment, or longer while iOS asks the user, and only the last call
 * counts then. We count all calls, and only use this on the main thread. */
static NSMutableDictionary<NSString *, NSNumber *> *g_last;
static NSInteger g_calls;

/* Show a notification if there was no other alert and no cancelling after `call`. */
static void add(UNNotificationRequest *request, NSInteger call)
{
    if (g_last[request.identifier].integerValue > call) {
        return;
    }
    [UNUserNotificationCenter.currentNotificationCenter
        addNotificationRequest:request
         withCompletionHandler:^(NSError *error) {
             if (error) {
                 LOGE("notification not shown: %{public}@", error.localizedDescription);
             }
         }];
}

static void ios_notification_show(const char *key, const char *channel, const char *icon, const char *title,
                                  const char *text, int kind, int alert)
{
    UNMutableNotificationContent *content = [[UNMutableNotificationContent alloc] init];
    content.title = @(title);
    /* Put the newest line first. iOS doesn't show more than a few lines. */
    NSArray<NSString *> *lines = [@(text) componentsSeparatedByString:@"\n"];
    content.body = [lines.reverseObjectEnumerator.allObjects componentsJoinedByString:@"\n"];
    content.threadIdentifier = @(channel);
    if (alert) {
        content.sound = UNNotificationSound.defaultSound;
    } else {
        content.interruptionLevel = UNNotificationInterruptionLevelPassive;
    }
    UNNotificationRequest *request = [UNNotificationRequest requestWithIdentifier:@(key) content:content trigger:nil];
    UNUserNotificationCenter *centre = UNUserNotificationCenter.currentNotificationCenter;
    dispatch_async(dispatch_get_main_queue(), ^{
        const NSInteger call = ++g_calls;
        if (!alert) {
            [centre getDeliveredNotificationsWithCompletionHandler:^(NSArray<UNNotification *> *delivered) {
                for (UNNotification *shown in delivered) {
                    if ([shown.request.identifier isEqualToString:request.identifier]) {
                        dispatch_async(dispatch_get_main_queue(), ^{ add(request, call); });
                        return;
                    }
                }
            }];
            return;
        }
        g_last[request.identifier] = @(call);
        ask_for_notifications(^(BOOL allowed, NSError *error) {
            if (allowed) {
                add(request, call);
            } else {
                LOGI("the user doesn't allow notifications");
            }
        });
    });
}

/* Everyone who waits for the answer. We only use it on the main thread. */
static NSMutableArray<NotificationAnswer> *g_asking;

void ask_for_notifications(NotificationAnswer answer)
{
    [g_asking addObject:[answer copy]];
    /* Only ask iOS once. It answers all other requests with NO while the question
     * is open, even if the user then taps "Allow". */
    if (g_asking.count > 1) {
        return;
    }
    [UNUserNotificationCenter.currentNotificationCenter
        requestAuthorizationWithOptions:UNAuthorizationOptionAlert | UNAuthorizationOptionSound
                                            | UNAuthorizationOptionBadge
                      completionHandler:^(BOOL allowed, NSError *error) {
                          dispatch_async(dispatch_get_main_queue(), ^{
                              NSArray<NotificationAnswer> *waiting = [g_asking copy];
                              [g_asking removeAllObjects];
                              for (NotificationAnswer each in waiting) {
                                  each(allowed, error);
                              }
                          });
                      }];
}

static int ios_notification_allowed(void)
{
    __block BOOL denied = NO;
    dispatch_semaphore_t answered = dispatch_semaphore_create(0);
    /* iOS answers on a thread of its own. */
    [UNUserNotificationCenter.currentNotificationCenter
        getNotificationSettingsWithCompletionHandler:^(UNNotificationSettings *settings) {
            denied = settings.authorizationStatus == UNAuthorizationStatusDenied;
            dispatch_semaphore_signal(answered);
        }];
    dispatch_semaphore_wait(answered, DISPATCH_TIME_FOREVER);
    return !denied;
}

static void ios_notification_allow(void)
{
    /* Before iOS 16, we can only open the page with all settings of the app. */
    NSString *page = UIApplicationOpenSettingsURLString;
    if (@available(iOS 16.0, *)) {
        page = UIApplicationOpenNotificationSettingsURLString;
    }
    dispatch_async(dispatch_get_main_queue(), ^{
        [UIApplication.sharedApplication openURL:[NSURL URLWithString:page] options:@{} completionHandler:nil];
    });
}

static void ios_notification_cancel(const char *key)
{
    NSString *cancelled = @(key);
    dispatch_async(dispatch_get_main_queue(), ^{
        g_last[cancelled] = @(++g_calls);
        UNUserNotificationCenter *centre = UNUserNotificationCenter.currentNotificationCenter;
        [centre removeDeliveredNotificationsWithIdentifiers:@[ cancelled ]];
        [centre removePendingNotificationRequestsWithIdentifiers:@[ cancelled ]];
    });
}

static void ios_hide_pushes(const char *prefix)
{
    NSString *wanted = @(prefix);
    UNUserNotificationCenter *centre = UNUserNotificationCenter.currentNotificationCenter;
    dispatch_async(dispatch_get_main_queue(), ^{
        /* The user closed the app again, and may still want to read them. */
        if (UIApplication.sharedApplication.applicationState == UIApplicationStateBackground) {
            return;
        }
        [g_hidden addObject:wanted];
        [centre getDeliveredNotificationsWithCompletionHandler:^(NSArray<UNNotification *> *delivered) {
            NSMutableArray<NSString *> *pushes = [NSMutableArray array];
            for (UNNotification *shown in delivered) {
                if (is_push(shown) && has_prefix(key_of(shown), wanted)) {
                    [pushes addObject:shown.request.identifier];
                }
            }
            [centre removeDeliveredNotificationsWithIdentifiers:pushes];
        }];
    });
}

static void ios_badge(int count)
{
    if (@available(iOS 16.0, *)) {
        [UNUserNotificationCenter.currentNotificationCenter setBadgeCount:count withCompletionHandler:nil];
        return;
    }
    dispatch_async(dispatch_get_main_queue(), ^{ UIApplication.sharedApplication.applicationIconBadgeNumber = count; });
}

static void ios_keep_screen_on(int on)
{
    dispatch_async(dispatch_get_main_queue(), ^{ UIApplication.sharedApplication.idleTimerDisabled = on != 0; });
}

/* ---- Public API ---- */

/*
 * Set up the iOS notification bridge. Called from Swift during initialisation,
 * which is early enough to hear of the tap that starts the app.
 */
void setup_ios_notification_bridge(void)
{
    g_delegate = [[HatterNotificationDelegate alloc] init];
    UNUserNotificationCenter.currentNotificationCenter.delegate = g_delegate;
    g_hidden = [[NSMutableSet alloc] init];
    g_last = [[NSMutableDictionary alloc] init];
    g_asking = [[NSMutableArray alloc] init];
    [NSNotificationCenter.defaultCenter addObserverForName:UIApplicationDidEnterBackgroundNotification
                                                    object:nil
                                                     queue:NSOperationQueue.mainQueue
                                                usingBlock:^(NSNotification *notification) { [g_hidden removeAllObjects]; }];

    static const NotificationBridge bridge = {
        .show = ios_notification_show,
        .cancel = ios_notification_cancel,
        .allowed = ios_notification_allowed,
        .allow = ios_notification_allow,
        .keep_screen_on = ios_keep_screen_on,
        .hide_pushes = ios_hide_pushes,
        .badge = ios_badge,
    };
    notification_register_impl(&bridge);
}
