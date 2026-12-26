/*
 * Keep the database key in the Keychain.
 *
 * We generate it on the first start. It never leaves the device, not even in a
 * backup. cbits/database_key.c passes it to Haskell.
 */

#import "KeychainIOS.h"

#include "Hatter.h"

#define LOG_TAG "DatabaseKey"
#include "LogIOS.h"

static const NSUInteger kKeyBytes = 32;

static NSData *make_key(NSDictionary *item)
{
    NSMutableData *key = [NSMutableData dataWithLength:kKeyBytes];
    if (SecRandomCopyBytes(kSecRandomDefault, key.length, key.mutableBytes) != errSecSuccess) {
        return nil;
    }
    return keychain_add(item, key, kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly) == errSecSuccess ? key : nil;
}

static int ios_database_key(unsigned char *out)
{
    @autoreleasepool {
        NSDictionary *item = keychain_item(NSBundle.mainBundle.bundleIdentifier ?: @"hatter", @"database-key");
        OSStatus status;
        NSData *key = keychain_get(item, kSecReturnData, &status);
        if (status == errSecItemNotFound) {
            key = make_key(item);
        }
        if (key.length != kKeyBytes) {
            LOGE("no database key from the Keychain (%d)", (int)status);
            return 0;
        }
        [key getBytes:out length:kKeyBytes];
        return 1;
    }
}

void setup_ios_database_key(void)
{
    /* Backups don't contain the key. A restored app couldn't open its database,
     * so we keep the files out of backups as well. */
    NSURL *files = [NSFileManager.defaultManager URLsForDirectory:NSApplicationSupportDirectory
                                                        inDomains:NSUserDomainMask].firstObject;
    [files setResourceValue:@YES forKey:NSURLIsExcludedFromBackupKey error:nil];

    database_key_register_impl(ios_database_key);
}
