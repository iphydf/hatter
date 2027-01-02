#import "KeychainIOS.h"

NSMutableDictionary *keychain_item(NSString *service, NSString *name)
{
    NSMutableDictionary *item = [NSMutableDictionary dictionary];
    item[(__bridge id)kSecClass] = (__bridge id)kSecClassGenericPassword;
    item[(__bridge id)kSecAttrService] = service;
    item[(__bridge id)kSecAttrAccount] = name;
    return item;
}

id keychain_get(NSDictionary *item, CFStringRef what, OSStatus *status)
{
    NSMutableDictionary *query = [item mutableCopy];
    query[(__bridge id)what] = @YES;
    CFTypeRef found = NULL;
    *status = SecItemCopyMatching((__bridge CFDictionaryRef)query, &found);
    return CFBridgingRelease(found);
}

OSStatus keychain_add(NSDictionary *item, NSData *data, CFStringRef accessible)
{
    NSMutableDictionary *added = [item mutableCopy];
    added[(__bridge id)kSecValueData] = data;
    added[(__bridge id)kSecAttrAccessible] = (__bridge id)accessible;
    return SecItemAdd((__bridge CFDictionaryRef)added, NULL);
}

OSStatus keychain_set(NSDictionary *item, NSData *data, CFStringRef accessible)
{
    NSDictionary *change = @{ (__bridge id)kSecValueData: data };
    const OSStatus status = SecItemUpdate((__bridge CFDictionaryRef)item, (__bridge CFDictionaryRef)change);
    return status == errSecItemNotFound ? keychain_add(item, data, accessible) : status;
}
