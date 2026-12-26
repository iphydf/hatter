/*
 * Text field with an optional name and hint.
 */

#pragma once

#import <UIKit/UIKit.h>

@interface HatterField : UIView

@property (nonatomic, copy) NSString *text;
@property (nonatomic, strong) NSString *hint;
@property (nonatomic, strong) NSString *name;
@property (nonatomic, strong) UIFont *font;
@property (nonatomic, strong) UIColor *textColor;
/* The radius of the corners. NaN means the default. */
@property (nonatomic) CGFloat corner;
/* UI_INPUT_*. */
@property (nonatomic) int inputType;
/* Maximum number of lines to show before scrolling, or 0 for no limit. */
@property (nonatomic) NSInteger maxLines;
/* Called when the user edits the text. */
@property (nonatomic, copy) void (^edited)(NSString *text);

- (void)focus;
/* Scroll to the field with the keyboard. */
+ (void)scrollToFocused;

@end
