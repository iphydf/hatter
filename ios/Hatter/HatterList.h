/*
 * Scrolling list that only creates rows for visible items.
 */

#pragma once

#import <UIKit/UIKit.h>

@class HatterNode;

@interface HatterList : UIScrollView

/* Total height of all items. We estimate the height of items that we haven't
 * shown yet. */
@property (nonatomic, readonly) CGFloat length;

- (instancetype)initWithNode:(HatterNode *)node;

/* Show the app's items after a render. Any of them may have changed. */
- (void)showItems:(int32_t)count;
/* Measure the rows again, because something in them changed. */
- (void)rowsChanged;
- (void)scrollToEnd;
/* Show the item in the middle of the list. */
- (void)scrollToItem:(int32_t)position;

@end
