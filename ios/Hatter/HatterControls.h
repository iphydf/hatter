/*
 * Button and badge views.
 */

#pragma once

#import <UIKit/UIKit.h>

/* Define the setter of a property. It also updates the view. */
#define SETTER(Type, Name, field, update) \
    - (void)set##Name:(Type)value \
    { \
        field = value; \
        [self update]; \
    }

/* Button with a style for each emphasis. The app can override the colours. */
@interface HatterButton : UIButton

@property (nonatomic, strong) NSString *title;
@property (nonatomic, strong) UIFont *titleFont;
/* UI_EMPHASIS_*. */
@property (nonatomic) int emphasis;
@property (nonatomic, strong) UIColor *ownLabel;
@property (nonatomic, strong) UIColor *ownBackground;
/* The radius of the corners. NaN means round ends. */
@property (nonatomic) CGFloat corner;

@end

/* A count in a pill. */
@interface HatterBadge : UILabel

@property (nonatomic) NSInteger count;
@property (nonatomic) BOOL quiet;

@end
