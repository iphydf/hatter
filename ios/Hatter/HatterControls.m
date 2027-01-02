#import "HatterControls.h"

#include "UIBridge.h"

#include <math.h>

@implementation HatterButton

- (instancetype)initWithFrame:(CGRect)frame
{
    if ((self = [super initWithFrame:frame])) {
        _corner = NAN;
        [self style];
    }
    return self;
}

- (void)style
{
    UIButtonConfiguration *look;
    switch (_emphasis) {
    case UI_EMPHASIS_SECONDARY:
        look = [UIButtonConfiguration tintedButtonConfiguration];
        break;
    case UI_EMPHASIS_PLAIN:
        look = [UIButtonConfiguration plainButtonConfiguration];
        break;
    case UI_EMPHASIS_DESTRUCTIVE:
        look = [UIButtonConfiguration tintedButtonConfiguration];
        look.baseForegroundColor = UIColor.systemRedColor;
        look.baseBackgroundColor = UIColor.systemRedColor;
        break;
    default:
        look = [UIButtonConfiguration filledButtonConfiguration];
        break;
    }
    if (_ownBackground) {
        /* The other styles only draw a light tint of a colour. */
        UIButtonConfiguration *filled = [UIButtonConfiguration filledButtonConfiguration];
        filled.baseBackgroundColor = _ownBackground;
        if (_emphasis != UI_EMPHASIS_PRIMARY) {
            filled.baseForegroundColor = look.baseForegroundColor ?: self.tintColor;
        }
        look = filled;
    }
    look.title = _title;
    look.titleLineBreakMode = NSLineBreakByTruncatingTail;
    if (_titleFont) {
        UIFont *font = _titleFont;
        look.titleTextAttributesTransformer = ^(NSDictionary<NSAttributedStringKey, id> *attributes) {
            NSMutableDictionary<NSAttributedStringKey, id> *own = [attributes mutableCopy];
            own[NSFontAttributeName] = font;
            return own;
        };
    }
    if (_ownLabel) {
        look.baseForegroundColor = _ownLabel;
    }
    if (isnan(_corner)) {
        look.cornerStyle = UIButtonConfigurationCornerStyleCapsule;
    } else {
        look.cornerStyle = UIButtonConfigurationCornerStyleFixed;
        look.background.cornerRadius = _corner;
    }
    self.configuration = look;
}

SETTER(NSString *, Title, _title, style)
SETTER(UIFont *, TitleFont, _titleFont, style)
SETTER(int, Emphasis, _emphasis, style)
SETTER(UIColor *, OwnLabel, _ownLabel, style)
SETTER(UIColor *, OwnBackground, _ownBackground, style)
SETTER(CGFloat, Corner, _corner, style)

@end

/* Show larger counts as 999+, like on Android. */
static const NSInteger kMostCounted = 999;

@implementation HatterBadge

- (instancetype)initWithFrame:(CGRect)frame
{
    if ((self = [super initWithFrame:frame])) {
        self.textAlignment = NSTextAlignmentCenter;
        self.textColor = UIColor.whiteColor;
        self.font = [UIFont preferredFontForTextStyle:UIFontTextStyleCaption1];
        self.adjustsFontForContentSizeCategory = YES;
        self.clipsToBounds = YES;
        self.backgroundColor = self.tintColor;
    }
    return self;
}

- (void)setCount:(NSInteger)count
{
    _count = count;
    NSString *digits = [NSNumberFormatter localizedStringFromNumber:@(MIN(count, kMostCounted))
                                                        numberStyle:NSNumberFormatterNoStyle];
    self.text = count > kMostCounted ? [digits stringByAppendingString:@"+"] : digits;
}

- (void)setQuiet:(BOOL)quiet
{
    _quiet = quiet;
    self.backgroundColor = quiet ? UIColor.systemGrayColor : self.tintColor;
}

- (void)tintColorDidChange
{
    [super tintColorDidChange];
    self.quiet = _quiet;
}

/* Draw a circle around a single digit. */
- (CGSize)sizeThatFits:(CGSize)size
{
    const CGSize text = [super sizeThatFits:size];
    const CGFloat height = ceil(text.height) + 4;
    return CGSizeMake(MAX(height, ceil(text.width) + 12), height);
}

- (void)layoutSubviews
{
    [super layoutSubviews];
    self.layer.cornerRadius = self.bounds.size.height / 2;
}

@end
