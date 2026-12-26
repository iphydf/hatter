/*
 * iOS implementation of the push bridge. Apple is the only push app.
 *
 * Apple only accepts pushes from the publisher of an app. Servers send them to
 * a relay with the publisher's key instead. An app sets the URL of its relay as
 * HatterPushRelay in Info.plist, and needs the aps-environment entitlement. The
 * endpoint is <relay>/<bundle ID>/<sandbox or production>/<device token>.
 *
 * The app can have a notification service extension, whose bundle ID is the one
 * of the app with ".push" at the end. The app must have a Keychain group of that
 * name after its own group. It keeps the shared values there.
 *
 * Compiled by Xcode, not GHC.
 */

#import <UIKit/UIKit.h>
#include <string.h>

#import "HatterAppDelegate.h"
#import "KeychainIOS.h"
#import "NotificationsIOS.h"
#include "Hatter.h"
#include "PushBridge.h"

#define LOG_TAG "PushBridge"
#include "LogIOS.h"

/* The app's registrations. We only use them on the main thread. */
static NSMutableOrderedSet<NSString *> *g_tokens;

static NSString *relay(void)
{
    return [NSBundle.mainBundle objectForInfoDictionaryKey:@"HatterPushRelay"];
}

/* All registrations share the device token, so they all get the answer. */
static void answer(int kind, NSString *text)
{
    for (NSString *token in g_tokens.array) {
        haskellOnPush(hatter_context(), kind, token.UTF8String, text.UTF8String, NULL, 0);
    }
}

/* ---- Device token ---- */

/*
 * Get the Apple server for this build. Only development builds use the sandbox.
 * Builds from the App Store and TestFlight don't contain a provisioning profile.
 */
static NSString *server(void)
{
#if TARGET_OS_SIMULATOR
    return @"sandbox";
#else
    NSString *path = [NSBundle.mainBundle pathForResource:@"embedded" ofType:@"mobileprovision"];
    NSData *profile = path ? [NSData dataWithContentsOfFile:path] : nil;
    if (!profile) {
        return @"production";
    }
    /* The profile is a signed message with a property list in it. */
    const NSRange whole = NSMakeRange(0, profile.length);
    const NSRange start = [profile rangeOfData:[@"<?xml" dataUsingEncoding:NSUTF8StringEncoding] options:0 range:whole];
    const NSRange end = [profile rangeOfData:[@"</plist>" dataUsingEncoding:NSUTF8StringEncoding]
                                     options:NSDataSearchBackwards
                                       range:whole];
    if (start.location == NSNotFound || end.location == NSNotFound || end.location < start.location) {
        return @"production";
    }
    NSData *xml = [profile subdataWithRange:NSMakeRange(start.location, NSMaxRange(end) - start.location)];
    NSDictionary *plist = [NSPropertyListSerialization propertyListWithData:xml
                                                                    options:NSPropertyListImmutable
                                                                     format:NULL
                                                                      error:NULL];
    return [plist[@"Entitlements"][@"aps-environment"] isEqual:@"development"] ? @"sandbox" : @"production";
#endif
}

@implementation HatterAppDelegate

- (void)application:(UIApplication *)application
    didRegisterForRemoteNotificationsWithDeviceToken:(NSData *)deviceToken
{
    NSMutableString *hex = [NSMutableString string];
    const uint8_t *bytes = deviceToken.bytes;
    for (NSUInteger i = 0; i < deviceToken.length; i++) {
        [hex appendFormat:@"%02x", bytes[i]];
    }
    answer(PUSH_ENDPOINT,
           [NSString stringWithFormat:@"%@/%@/%@/%@", relay(), NSBundle.mainBundle.bundleIdentifier, server(), hex]);
}

- (void)application:(UIApplication *)application didFailToRegisterForRemoteNotificationsWithError:(NSError *)error
{
    answer(PUSH_FAILED, error.localizedDescription);
}

@end

/* ---- Registering ---- */

/*
 * Ask Apple for the device token. We do this for every registration and
 * whenever the app comes to the front. The token may be a new one, and the user
 * may have allowed notifications in the settings.
 */
static void ask_apple(void)
{
    if (g_tokens.count == 0) {
        return;
    }
    ask_for_notifications(^(BOOL allowed, NSError *error) {
        dispatch_async(dispatch_get_main_queue(), ^{
            if (allowed) {
                [UIApplication.sharedApplication registerForRemoteNotifications];
            } else if (error) {
                answer(PUSH_FAILED, error.localizedDescription);
            } else {
                answer(PUSH_NOT_ALLOWED, @"");
            }
        });
    });
}

static char *ios_push_distributors(void)
{
    return strdup("apple\tApple\n");
}

static void ios_push_register(const char *distributor, const char *token)
{
    NSString *registration = @(token);
    dispatch_async(dispatch_get_main_queue(), ^{
        [g_tokens addObject:registration];
        ask_apple();
    });
}

/* Apple only knows the app, not its registrations. */
static void ios_push_unregister(const char *distributor, const char *token)
{
    NSString *registration = @(token);
    dispatch_async(dispatch_get_main_queue(), ^{
        [g_tokens removeObject:registration];
        if (g_tokens.count == 0) {
            [UIApplication.sharedApplication unregisterForRemoteNotifications];
        }
    });
}

/* ---- Values for the extension ---- */

/*
 * Get the Keychain group of the extension. Its name starts with the ID of the
 * team that signed the app. We take that from the group of the database key.
 */
static NSString *extension_group(void)
{
    static NSString *group;
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        OSStatus status;
        NSDictionary *key = keychain_get(keychain_item(NSBundle.mainBundle.bundleIdentifier, @"database-key"),
                                         kSecReturnAttributes, &status);
        group = [key[(__bridge id)kSecAttrAccessGroup] stringByAppendingString:@".push"];
        /* It's wrong if the app was signed with other groups. */
        LOGI("the extension's Keychain group is %{public}@", group);
    });
    return group;
}

/* Describe the item with this name, or all of them for nil. */
static NSMutableDictionary *shared_item(NSString *name)
{
    NSMutableDictionary *item = keychain_item(@"extension", name);
    item[(__bridge id)kSecAttrAccessGroup] = extension_group();
    return item;
}

static void ios_push_share(const char *name, const uint8_t *value, int length)
{
    if (!extension_group()) {
        return;
    }
    const OSStatus status = keychain_set(shared_item(@(name)), [NSData dataWithBytes:value length:(NSUInteger)length],
                                         kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly);
    if (status != errSecSuccess) {
        LOGE("can't share a value with the extension (%d)", (int)status);
    }
}

static void ios_push_unshare(const char *name)
{
    if (extension_group()) {
        SecItemDelete((__bridge CFDictionaryRef)shared_item(@(name)));
    }
}

static char *ios_push_shared(void)
{
    if (!extension_group()) {
        return NULL;
    }
    NSMutableDictionary *query = shared_item(nil);
    query[(__bridge id)kSecMatchLimit] = (__bridge id)kSecMatchLimitAll;
    OSStatus status;
    NSArray<NSDictionary *> *items = keychain_get(query, kSecReturnAttributes, &status);
    NSArray<NSString *> *names = [items valueForKey:(__bridge id)kSecAttrAccount];
    return names ? strdup([names componentsJoinedByString:@"\n"].UTF8String) : NULL;
}

/* ---- Public API ---- */

/*
 * Set up the iOS push bridge. Called from Swift before haskellRunMain, because
 * the app may register while it starts. Without a relay, there are no push apps.
 */
void setup_ios_push_bridge(void)
{
    if (!relay()) {
        return;
    }
    g_tokens = [[NSMutableOrderedSet alloc] init];
    static const PushBridge bridge = {
        .distributors = ios_push_distributors,
        .register_with = ios_push_register,
        .unregister_from = ios_push_unregister,
        .share = ios_push_share,
        .unshare = ios_push_unshare,
        .shared = ios_push_shared,
    };
    push_register_impl(&bridge);
    [NSNotificationCenter.defaultCenter addObserverForName:UIApplicationWillEnterForegroundNotification
                                                    object:nil
                                                     queue:NSOperationQueue.mainQueue
                                                usingBlock:^(NSNotification *notification) { ask_apple(); }];
}
