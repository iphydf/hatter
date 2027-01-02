/*
 * iOS implementation of the secure storage bridge callbacks.
 *
 * Uses the iOS Keychain (Security framework) for secure key-value storage.
 * Compiled by Xcode, not GHC.
 *
 * All functions run on the main thread.
 */

#import "KeychainIOS.h"
#include "Hatter.h"
#include "SecureStorageBridge.h"

#define LOG_TAG "SecureStorageBridge"
#include "LogIOS.h"

static NSString * const kServiceName = @"me.jappie.hatter";

/* ---- Secure storage implementations ---- */

static void ios_secure_storage_write(void *ctx, int32_t requestId,
                                      const char *key, const char *value)
{
    LOGI("secure_storage_write(key=\"%{public}s\", id=%d)", key, requestId);

    NSData *nsValue = [[NSString stringWithUTF8String:value] dataUsingEncoding:NSUTF8StringEncoding];
    OSStatus status = keychain_set(keychain_item(kServiceName, @(key)), nsValue, NULL);

    if (status == errSecSuccess) {
        LOGI("secure_storage_write: SUCCESS");
        haskellOnSecureStorageResult(ctx, requestId, SECURE_STORAGE_SUCCESS, NULL);
    } else {
        LOGE("secure_storage_write: error %d", (int)status);
        haskellOnSecureStorageResult(ctx, requestId, SECURE_STORAGE_ERROR, NULL);
    }
}

static void ios_secure_storage_read(void *ctx, int32_t requestId,
                                     const char *key)
{
    LOGI("secure_storage_read(key=\"%{public}s\", id=%d)", key, requestId);

    NSMutableDictionary *item = keychain_item(kServiceName, @(key));
    item[(__bridge id)kSecMatchLimit] = (__bridge id)kSecMatchLimitOne;
    OSStatus status;
    NSData *data = keychain_get(item, kSecReturnData, &status);

    if (data) {
        NSString *valueStr = [[NSString alloc] initWithData:data encoding:NSUTF8StringEncoding];
        const char *cvalue = [valueStr UTF8String];
        LOGI("secure_storage_read: SUCCESS value=\"%{public}s\"", cvalue);
        haskellOnSecureStorageResult(ctx, requestId, SECURE_STORAGE_SUCCESS, cvalue);
    } else if (status == errSecItemNotFound) {
        LOGI("secure_storage_read: NOT_FOUND");
        haskellOnSecureStorageResult(ctx, requestId, SECURE_STORAGE_NOT_FOUND, NULL);
    } else {
        LOGE("secure_storage_read: error %d", (int)status);
        haskellOnSecureStorageResult(ctx, requestId, SECURE_STORAGE_ERROR, NULL);
    }
}

static void ios_secure_storage_delete(void *ctx, int32_t requestId,
                                       const char *key)
{
    LOGI("secure_storage_delete(key=\"%{public}s\", id=%d)", key, requestId);

    OSStatus status = SecItemDelete((__bridge CFDictionaryRef)keychain_item(kServiceName, @(key)));

    if (status == errSecSuccess || status == errSecItemNotFound) {
        LOGI("secure_storage_delete: SUCCESS");
        haskellOnSecureStorageResult(ctx, requestId, SECURE_STORAGE_SUCCESS, NULL);
    } else {
        LOGE("secure_storage_delete: error %d", (int)status);
        haskellOnSecureStorageResult(ctx, requestId, SECURE_STORAGE_ERROR, NULL);
    }
}

/* ---- Public API ---- */

/*
 * Set up the iOS secure storage bridge. Called from Swift during initialisation.
 * Registers callbacks with the platform-agnostic dispatcher.
 */
void setup_ios_secure_storage_bridge(void *haskellCtx)
{
    secure_storage_register_impl(ios_secure_storage_write,
                                  ios_secure_storage_read,
                                  ios_secure_storage_delete);

    LOGI("iOS secure storage bridge initialized");
}
