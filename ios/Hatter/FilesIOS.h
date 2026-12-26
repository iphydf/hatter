/*
 * File and photo pickers.
 */

#pragma once

#import <UIKit/UIKit.h>

extern "C" {
#include "UIBridge.h"
}

/* Set the callbacks for picking, saving, and opening files. */
void hatter_add_files(UIBridgeCallbacks *callbacks);

/* From UIBridgeIOS.mm. */
void hatter_toast(NSString *text);
