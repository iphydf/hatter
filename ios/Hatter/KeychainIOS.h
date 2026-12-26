/*
 * Items in the Keychain. They are all generic passwords.
 */

#pragma once

#import <Foundation/Foundation.h>
#import <Security/Security.h>

/* Describe the item with this name, or all items of the service for nil. The
 * caller can add more attributes. */
NSMutableDictionary *keychain_item(NSString *service, NSString *name);

/* Get the data (kSecReturnData) or the attributes (kSecReturnAttributes) of an
 * item. Returns nil on failure. The status says why. */
id keychain_get(NSDictionary *item, CFStringRef what, OSStatus *status);

/* Add an item. This fails if it already exists. */
OSStatus keychain_add(NSDictionary *item, NSData *data, CFStringRef accessible);

/* Change the data of an item, or add it if it doesn't exist yet. This only sets
 * the accessibility (kSecAttrAccessible) of new items. NULL means the
 * default. */
OSStatus keychain_set(NSDictionary *item, NSData *data, CFStringRef accessible);
