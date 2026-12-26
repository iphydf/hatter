/*
 * Show view controllers over the app.
 */

#pragma once

#import <UIKit/UIKit.h>

/* Present a view controller on top of all others. Returns NO if there's none to
 * present it from. */
FOUNDATION_EXPORT BOOL hatter_present(UIViewController *shown);
