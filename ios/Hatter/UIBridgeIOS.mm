/*
 * iOS implementation of the UI bridge callbacks.
 *
 * Each node is a HatterNode. It contains a UIKit view and lays out its
 * children. Xcode compiles this file, not GHC.
 *
 * Only call these functions on the main thread. Swift calls haskellRenderUI
 * there.
 */

#import <MapKit/MapKit.h>
#import <UIKit/UIKit.h>
#import <WebKit/WebKit.h>

#include <sys/utsname.h>

#include <algorithm>
#include <cmath>
#include <cstdlib>
#include <cstring>
#include <iterator>
#include <unordered_map>

#import "FilesIOS.h"
#import "HatterControls.h"
#import "HatterField.h"
#import "HatterList.h"
#import "HatterNode.h"
#import "PictureBridgeIOS.h"
#import "PresentIOS.h"

extern "C" {
#include "Hatter.h"

void setup_ios_platform_globals(void);
void setup_ios_ui_bridge(void *viewController, void *haskellCtx);
}

#define LOG_TAG "UIBridge"
#include "LogIOS.h"

@class HatterArea;

namespace {

__weak UIViewController *controller = nil;
HatterArea *area = nil;

std::unordered_map<int32_t, HatterNode *> nodes;
int32_t nextId = 1;

UITraitCollection *traits()
{
    /* Use the settings of the screen until the view is in a window. */
    UIView *view = controller.view;
    return view.window ? view.traitCollection : UIScreen.mainScreen.traitCollection;
}

} // namespace

HatterNode *hatter_node(int32_t nodeId)
{
    const auto found = nodes.find(nodeId);
    return found == nodes.end() ? nil : found->second;
}

void hatter_click(int32_t callback)
{
    if (callback >= 0) {
        LOGI("Click dispatched: callbackId=%d", callback);
        haskellOnUIEvent(hatter_context(), callback);
    }
}

/* A decoded picture file. */
@interface HatterDecoded : NSObject
@property (nonatomic, strong) UIImage *image;
/* The file doesn't have more pixels. */
@property (nonatomic, assign) BOOL whole;
@end

@implementation HatterDecoded
@end

/* From CallVideoBridgeIOS.mm. */
void hatter_show_frame(NSString *stream, UIImage *frame);

/* ---- Colours and fonts ---- */

namespace {

/* Parse a colour (#RGB, #RRGGBB or #AARRGGBB). Returns nil if it isn't one. */
UIColor *parseColour(const char *hex)
{
    if (!hex || hex[0] != '#') {
        return nil;
    }
    char *end = nullptr;
    unsigned long raw = std::strtoul(hex + 1, &end, 16);
    if (*end != '\0') {
        return nil;
    }
    unsigned long alpha = 0xFF;
    switch (end - (hex + 1)) {
    case 3:
        raw = (raw >> 8 & 0xF) * 0x110000 | (raw >> 4 & 0xF) * 0x1100 | (raw & 0xF) * 0x11;
        break;
    case 6:
        break;
    case 8:
        alpha = raw >> 24 & 0xFF;
        break;
    default:
        return nil;
    }
    return [UIColor colorWithRed:(raw >> 16 & 0xFF) / 255.0
                           green:(raw >> 8 & 0xFF) / 255.0
                            blue:(raw & 0xFF) / 255.0
                           alpha:alpha / 255.0];
}

struct Rgba {
    CGFloat red, green, blue, alpha;

    explicit Rgba(UIColor *colour)
    {
        [[colour resolvedColorWithTraitCollection:traits()] getRed:&red green:&green blue:&blue alpha:&alpha];
    }

    /* This colour with a share of another over it. */
    Rgba under(const Rgba &over, CGFloat share) const
    {
        Rgba mixed = *this;
        mixed.red += (over.red - red) * share;
        mixed.green += (over.green - green) * share;
        mixed.blue += (over.blue - blue) * share;
        return mixed;
    }

    uint32_t argb() const
    {
        const auto byte = [](CGFloat part) { return uint32_t(std::lround(std::clamp<CGFloat>(part, 0, 1) * 255)); };
        return byte(alpha) << 24 | byte(red) << 16 | byte(green) << 8 | byte(blue);
    }
};

int32_t systemColours(uint32_t *colours)
{
    /* Amount of accent colour in the soft accent. */
    constexpr CGFloat softAccent = 0.24;
    const Rgba accent(controller.view.tintColor), background(UIColor.systemBackgroundColor);
    colours[UI_COLOR_ACCENT] = accent.argb();
    colours[UI_COLOR_TEXT_ON_ACCENT] = Rgba(UIColor.whiteColor).argb();
    colours[UI_COLOR_ACCENT_SOFT] = background.under(accent, softAccent).argb();
    colours[UI_COLOR_TEXT_ON_ACCENT_SOFT] = Rgba(UIColor.labelColor).argb();
    colours[UI_COLOR_BACKGROUND] = background.argb();
    colours[UI_COLOR_SURFACE] = Rgba(UIColor.secondarySystemBackgroundColor).argb();
    colours[UI_COLOR_TEXT] = Rgba(UIColor.labelColor).argb();
    colours[UI_COLOR_SECONDARY_TEXT] = Rgba(UIColor.secondaryLabelColor).argb();
    colours[UI_COLOR_SEPARATOR] = Rgba(UIColor.separatorColor).argb();
    colours[UI_COLOR_ERROR] = Rgba(UIColor.systemRedColor).argb();
    return 1;
}

/* Get the default size of a text style. We apply the text size setting to all
 * fonts later. */
CGFloat styleSize(UIFontTextStyle style)
{
    UITraitCollection *normal =
        [UITraitCollection traitCollectionWithPreferredContentSizeCategory:UIContentSizeCategoryLarge];
    return [UIFont preferredFontForTextStyle:style compatibleWithTraitCollection:normal].pointSize;
}

int32_t systemFonts(double *sizes)
{
    sizes[UI_FONT_TITLE] = styleSize(UIFontTextStyleTitle3);
    sizes[UI_FONT_HEADING] = styleSize(UIFontTextStyleHeadline);
    sizes[UI_FONT_BODY] = styleSize(UIFontTextStyleBody);
    sizes[UI_FONT_SECONDARY] = styleSize(UIFontTextStyleSubheadline);
    sizes[UI_FONT_LABEL] = styleSize(UIFontTextStyleSubheadline);
    sizes[UI_FONT_CAPTION] = styleSize(UIFontTextStyleCaption1);
    return 1;
}

/* Create the font of a node and apply the text size setting. */
UIFont *fontOf(HatterNode *node)
{
    const CGFloat plain = std::isnan(node->fontSize) ? styleSize(UIFontTextStyleBody) : node->fontSize;
    const CGFloat size = [UIFontMetrics.defaultMetrics scaledValueForValue:plain compatibleWithTraitCollection:traits()];
    const int style = node->fontStyle;
    const UIFontWeight weight =
        style & UI_STYLE_BOLD ? UIFontWeightBold : style & UI_STYLE_MEDIUM ? UIFontWeightMedium : UIFontWeightRegular;
    UIFont *font = style & UI_STYLE_MONOSPACE ? [UIFont monospacedSystemFontOfSize:size weight:weight]
                                              : [UIFont systemFontOfSize:size weight:weight];
    if (style & UI_STYLE_ITALIC) {
        UIFontDescriptor *italic = [font.fontDescriptor
            fontDescriptorWithSymbolicTraits:font.fontDescriptor.symbolicTraits | UIFontDescriptorTraitItalic];
        font = italic ? [UIFont fontWithDescriptor:italic size:size] : font;
    }
    return font;
}

void applyFont(HatterNode *node)
{
    UIView *content = node.content;
    if (node->type == UI_NODE_TEXT) {
        ((UILabel *)content).font = fontOf(node);
    } else if (node->type == UI_NODE_TEXT_INPUT) {
        ((HatterField *)content).font = fontOf(node);
    } else if (node->type == UI_NODE_BUTTON) {
        ((HatterButton *)content).titleFont = fontOf(node);
    }
    [node changed];
}

} // namespace

/* ---- The part of the screen for the app ---- */

/* Tell the app how large the window is. Returns whether that changed. */
static BOOL noteSize(CGSize size)
{
    static CGSize noted;
    if (CGSizeEqualToSize(size, noted)) {
        return NO;
    }
    noted = size;
    const CGFloat scale = UIScreen.mainScreen.scale;
    setDeviceScreenWidth(strdup(@(std::lround(size.width * scale)).stringValue.UTF8String));
    setDeviceScreenHeight(strdup(@(std::lround(size.height * scale)).stringValue.UTF8String));
    return YES;
}

@interface HatterArea : UIView
@property (nonatomic, strong) HatterNode *root;
/* Where we end while there's a keyboard, and while there's none. */
@property (nonatomic, strong) NSLayoutConstraint *aboveKeyboard, *atBottom;
@end

@implementation HatterArea

- (void)setRoot:(HatterNode *)root
{
    if (root != _root) {
        [_root removeFromSuperview];
        _root = root;
        [self addSubview:root];
    }
    [self setNeedsLayout];
}

- (void)render
{
    dispatch_async(dispatch_get_main_queue(), ^{ haskellRenderUI(hatter_context()); });
}

- (void)layoutSubviews
{
    [super layoutSubviews];
    const CGSize size = self.bounds.size;
    if (size.width <= 0 || size.height <= 0) {
        return;
    }
    if (self.window && noteSize(self.window.bounds.size)) {
        [self render];
    }
    if (HatterNode *root = self.root) {
        root->layout.measure({hatter::exactly(size.width), hatter::exactly(size.height)});
        [root placeAt:CGPointZero];
    }
}

/* The user changed the colours or the text size. */
- (void)traitCollectionDidChange:(UITraitCollection *)previous
{
    [super traitCollectionDidChange:previous];
    UITraitCollection *now = self.traitCollection;
    const BOOL resized = ![now.preferredContentSizeCategory isEqualToString:previous.preferredContentSizeCategory];
    if (resized) {
        for (const auto &[identifier, node] : nodes) {
            applyFont(node);
            hatter_relayout(node);
        }
    }
    if (resized || [now hasDifferentColorAppearanceComparedToTraitCollection:previous]) {
        [self render];
    }
}

/* We don't use the keyboard's guide without a keyboard. In iOS 26, the guide is in the
 * wrong place if the keyboard went away while the user turned the phone. */
- (void)keyboardChanges:(NSNotification *)change
{
    const BOOL shows = [change.name isEqualToString:UIKeyboardWillShowNotification];
    (shows ? self.atBottom : self.aboveKeyboard).active = NO;
    (shows ? self.aboveKeyboard : self.atBottom).active = YES;
    NSDictionary *how = change.userInfo;
    [UIView animateWithDuration:[how[UIKeyboardAnimationDurationUserInfoKey] doubleValue]
                          delay:0
                        options:[how[UIKeyboardAnimationCurveUserInfoKey] unsignedIntegerValue] << 16
                     animations:^{
                         [self.superview layoutIfNeeded];
                         if (shows) {
                             [HatterField scrollToFocused];
                         }
                     }
                     completion:nil];
}

/* Handle the back gesture. */
- (void)wentBack:(UIScreenEdgePanGestureRecognizer *)edge
{
    constexpr CGFloat enough = 56;
    if (edge.state == UIGestureRecognizerStateEnded && [edge translationInView:self].x >= enough) {
        haskellOnBack(hatter_context());
    }
}

@end

UIView *hatter_area(void)
{
    return area;
}

void hatter_relayout(HatterNode *node)
{
    /* Lists measure their rows themselves. */
    for (UIView *view = node; view; view = view.superview) {
        if ([view isKindOfClass:[HatterList class]]) {
            [(HatterList *)view rowsChanged];
        }
    }
    [area setNeedsLayout];
}

/* ---- Callback implementations ---- */

namespace {

UIView *makeContent(HatterNode *node)
{
    switch (node->type) {
    case UI_NODE_TEXT: {
        UILabel *label = [[UILabel alloc] init];
        label.numberOfLines = 0;
        label.textAlignment = NSTextAlignmentNatural;
        return label;
    }
    case UI_NODE_BUTTON: {
        HatterButton *button = [[HatterButton alloc] init];
        [button addTarget:node action:@selector(tapped) forControlEvents:UIControlEventTouchUpInside];
        return button;
    }
    case UI_NODE_SWITCH: {
        UISwitch *control = [[UISwitch alloc] init];
        [control addTarget:node action:@selector(flipped:) forControlEvents:UIControlEventValueChanged];
        return control;
    }
    case UI_NODE_BADGE:
        return [[HatterBadge alloc] init];
    case UI_NODE_TEXT_INPUT: {
        HatterField *field = [[HatterField alloc] init];
        __weak HatterNode *weak = node;
        field.edited = ^(NSString *text) {
            HatterNode *edited = weak;
            /* Multi-line fields grow with their text. */
            [edited changed];
            hatter_relayout(edited);
            [edited typed:text];
        };
        return field;
    }
    case UI_NODE_IMAGE: {
        UIImageView *image = [[UIImageView alloc] init];
        image.contentMode = UIViewContentModeScaleAspectFit;
        /* Icons have the colour of text. */
        image.tintColor = UIColor.labelColor;
        return image;
    }
    case UI_NODE_MAP_VIEW: {
        MKMapView *map = [[MKMapView alloc] init];
        map.delegate = node;
        return map;
    }
    case UI_NODE_WEBVIEW: {
        WKWebView *web = [[WKWebView alloc] init];
        web.navigationDelegate = node;
        return web;
    }
    case UI_NODE_SCROLL_VIEW:
    case UI_NODE_HORIZONTAL_SCROLL_VIEW: {
        UIScrollView *scroll = [[UIScrollView alloc] init];
        scroll.contentInsetAdjustmentBehavior = UIScrollViewContentInsetAdjustmentNever;
        scroll.keyboardDismissMode = UIScrollViewKeyboardDismissModeInteractive;
        return scroll;
    }
    case UI_NODE_LAZY_COLUMN:
        return [[HatterList alloc] initWithNode:node];
    default:
        return nil;
    }
}

int32_t createNode(int32_t type)
{
    if (type < UI_NODE_TEXT || type > UI_NODE_BADGE) {
        LOGE("Unknown node type: %d", type);
        return 0;
    }
    const int32_t nodeId = nextId++;
    HatterNode *node = [[HatterNode alloc] initWithType:type nodeId:nodeId];
    nodes[nodeId] = node;
    node.content = makeContent(node);
    applyFont(node);
    return nodeId;
}

void showPicture(HatterNode *node, UIImage *image)
{
    if (node->type == UI_NODE_IMAGE) {
        node.picture.gone = YES;
        node.picture = nil;
        node.stream = nil;
        ((UIImageView *)node.content).image = image;
        [node changed];
    }
}

/* The pictures that we showed last. Any thread can use them. */
NSCache<id, HatterDecoded *> *shownPictures()
{
    static NSCache<id, HatterDecoded *> *const shown = [] {
        NSCache *cache = [[NSCache alloc] init];
        cache.totalCostLimit = NSProcessInfo.processInfo.physicalMemory / 32;
        return cache;
    }();
    return shown;
}

/* Show the cached pixels of a picture first. After the layout, we know how many
 * the view needs. */
void showSource(HatterNode *node, id source)
{
    showPicture(node, [shownPictures() objectForKey:source].image);
    node.picture = [[HatterPicture alloc] init];
    node.picture.source = source;
    node.picture.room = CGSizeMake(-1, -1);
}

/* How long the longer side of a picture must be to fill a view. */
CGFloat sideFor(CGSize view, CGSize picture, CGFloat most)
{
    /* An empty view takes the size of the picture. */
    if (view.width <= 0 || view.height <= 0 || picture.width <= 0 || picture.height <= 0) {
        return most;
    }
    const CGFloat scale = std::max(view.width / picture.width, view.height / picture.height);
    return std::min(most, scale * std::max(picture.width, picture.height));
}

/* Get a picture from the cache if it has enough pixels for a view. */
HatterDecoded *knownPicture(id source, CGSize view, CGFloat most)
{
    HatterDecoded *known = [shownPictures() objectForKey:source];
    const CGSize size = known.image.size;
    /* The decoder rounds the sides. */
    return known.whole || std::max(size.width, size.height) + 2 >= sideFor(view, size, most) ? known : nil;
}

/* Decode a picture for a view. Returns nil if we can't show it. */
HatterDecoded *decodePicture(id source, CGSize view, CGFloat most)
{
    int32_t width, height;
    if (!hatter_picture_size(source, &width, &height) || int64_t(width) * height > UI_PICTURE_MAX_PIXELS) {
        return nil;
    }
    const CGFloat side = sideFor(view, CGSizeMake(width, height), most);
    UIImage *image = hatter_picture(source, side);
    if (!image) {
        return nil;
    }
    HatterDecoded *decoded = [[HatterDecoded alloc] init];
    decoded.image = image;
    decoded.whole = side >= std::max(width, height);
    const size_t pixels = CGImageGetBytesPerRow(image.CGImage) * CGImageGetHeight(image.CGImage);
    const size_t key = [source isKindOfClass:NSData.class] ? [source length] : 0;
    [shownPictures() setObject:decoded forKey:source cost:pixels + key];
    return decoded;
}

void showDecoded(HatterNode *node, HatterDecoded *decoded)
{
    UIImageView *view = (UIImageView *)node.content;
    if (view.image != decoded.image) {
        view.image = decoded.image;
        [node changed];
        hatter_relayout(node);
    }
}

void setStrProp(int32_t nodeId, int32_t prop, const char *value)
{
    HatterNode *node = hatter_node(nodeId);
    if (!node) {
        return;
    }
    UIView *content = node.content;
    NSString *text = @(value) ?: @"";
    HatterField *field = node->type == UI_NODE_TEXT_INPUT ? (HatterField *)content : nil;
    HatterButton *button = node->type == UI_NODE_BUTTON ? (HatterButton *)content : nil;
    switch (prop) {
    case UI_PROP_TEXT:
        if (node->type == UI_NODE_TEXT) {
            ((UILabel *)content).text = text;
        }
        button.title = text;
        field.text = text;
        [node changed];
        break;
    case UI_PROP_HINT:
        field.hint = text;
        break;
    case UI_PROP_FIELD_LABEL:
        field.name = text;
        [node changed];
        break;
    case UI_PROP_COLOR: {
        UIColor *colour = parseColour(value);
        if (node->type == UI_NODE_TEXT) {
            ((UILabel *)content).textColor = colour ?: UIColor.labelColor;
        } else if (node->type == UI_NODE_IMAGE) {
            content.tintColor = colour ?: UIColor.labelColor;
        }
        button.ownLabel = colour;
        field.textColor = colour;
        break;
    }
    case UI_PROP_BG_COLOR: {
        UIColor *colour = parseColour(value);
        if (button) {
            button.ownBackground = colour;
        } else if (field) {
            /* The field draws it in the shape of its border. */
            field.backgroundColor = colour;
        } else {
            [node setFill:colour];
        }
        break;
    }
    case UI_PROP_BORDER_COLOR:
        [node setBorder:parseColour(value)];
        break;
    case UI_PROP_IMAGE_RESOURCE: {
        UIImage *image = [UIImage imageNamed:text];
        if (!image) {
            LOGE("Image resource not found: %{public}s", value);
        }
        showPicture(node, image);
        break;
    }
    case UI_PROP_IMAGE_FILE:
        showSource(node, text);
        break;
    case UI_PROP_IMAGE_STREAM:
        showPicture(node, nil);
        node.stream = text;
        break;
    case UI_PROP_WEBVIEW_URL: {
        NSURL *url = [NSURL URLWithString:text];
        if (!url) {
            LOGE("Invalid URL: %{public}s", value);
        } else if (node->type == UI_NODE_WEBVIEW) {
            [(WKWebView *)content loadRequest:[NSURLRequest requestWithURL:url]];
        }
        break;
    }
    case UI_PROP_LABEL:
        [node setLabel:text];
        break;
    default:
        LOGI("setStrProp: unknown propId %d", prop);
        break;
    }
    hatter_relayout(node);
}

void setGravity(HatterNode *node, int gravity)
{
    node->layout.gravity = gravity;
    if (node->type == UI_NODE_TEXT) {
        const bool leftToRight = node.effectiveUserInterfaceLayoutDirection == UIUserInterfaceLayoutDirectionLeftToRight;
        ((UILabel *)node.content).textAlignment = gravity == UI_ALIGN_CENTER ? NSTextAlignmentCenter
            : gravity == UI_ALIGN_START                                      ? NSTextAlignmentNatural
            : leftToRight                                                    ? NSTextAlignmentRight
                                                                             : NSTextAlignmentLeft;
    } else if (node->type == UI_NODE_BUTTON) {
        ((UIButton *)node.content).contentHorizontalAlignment = gravity == UI_ALIGN_CENTER
            ? UIControlContentHorizontalAlignmentCenter
            : gravity == UI_ALIGN_END ? UIControlContentHorizontalAlignmentTrailing
                                      : UIControlContentHorizontalAlignmentLeading;
    }
}

/* Set the visible region of a map. We keep it in the node, because the map
 * returns its own region until the first layout. */
void setMapProp(HatterNode *node, int32_t prop, double value)
{
    MKCoordinateRegion &region = node->mapRegion;
    if (prop == UI_PROP_MAP_LAT) {
        region.center.latitude = value;
    } else if (prop == UI_PROP_MAP_LON) {
        region.center.longitude = value;
    } else {
        const double span = 360.0 / std::pow(2.0, value);
        region.span = MKCoordinateSpanMake(span, span);
    }
    [(MKMapView *)node.content setRegion:region animated:NO];
}

void setNumProp(int32_t nodeId, int32_t prop, double value)
{
    HatterNode *node = hatter_node(nodeId);
    if (!node) {
        return;
    }
    if (node->layout.set(prop, value)) {
        hatter_relayout(node);
        return;
    }
    UIView *content = node.content;
    HatterField *field = node->type == UI_NODE_TEXT_INPUT ? (HatterField *)content : nil;
    HatterButton *button = node->type == UI_NODE_BUTTON ? (HatterButton *)content : nil;
    HatterList *list = node->type == UI_NODE_LAZY_COLUMN ? (HatterList *)content : nil;
    HatterBadge *badge = node->type == UI_NODE_BADGE ? (HatterBadge *)content : nil;
    MKMapView *map = node->type == UI_NODE_MAP_VIEW ? (MKMapView *)content : nil;
    switch (prop) {
    case UI_PROP_FONT_SIZE:
        node->fontSize = value;
        if (std::isnan(value)) {
            node->fontStyle = 0;
        }
        applyFont(node);
        break;
    case UI_PROP_FONT_STYLE:
        node->fontStyle = int(value);
        applyFont(node);
        break;
    case UI_PROP_INPUT_TYPE:
        field.inputType = int(value);
        [node changed];
        break;
    case UI_PROP_GRAVITY:
        setGravity(node, int(value));
        break;
    case UI_PROP_SCALE_TYPE:
        if (node->type == UI_NODE_IMAGE) {
            content.contentMode = value == UI_SCALE_FILL ? UIViewContentModeScaleAspectFill
                : value == UI_SCALE_NONE                 ? UIViewContentModeCenter
                                                         : UIViewContentModeScaleAspectFit;
        }
        break;
    case UI_PROP_MAP_LAT:
    case UI_PROP_MAP_LON:
    case UI_PROP_MAP_ZOOM:
        setMapProp(node, prop, value);
        break;
    case UI_PROP_MAP_SHOW_USER_LOC:
        map.showsUserLocation = value > 0.5;
        break;
    case UI_PROP_TRANSLATE_X:
        node->translateX = value;
        [node shift];
        return;
    case UI_PROP_TRANSLATE_Y:
        node->translateY = value;
        [node shift];
        return;
    case UI_PROP_AUTO_FOCUS:
        if (value == 1) {
            /* Focusing only works after the field was added to the window. */
            dispatch_async(dispatch_get_main_queue(), ^{ [field focus]; });
        }
        break;
    case UI_PROP_TOUCH_PASSTHROUGH:
        node.userInteractionEnabled = value != 1;
        break;
    case UI_PROP_CORNER_RADIUS:
        if (field || button) {
            /* 0 means that the app doesn't set them any more. */
            field.corner = button.corner = value > 0 ? value : NAN;
        } else {
            [node setRadius:value];
        }
        break;
    case UI_PROP_CORNER_TOP_LEFT:
    case UI_PROP_CORNER_TOP_RIGHT:
    case UI_PROP_CORNER_BOTTOM_RIGHT:
    case UI_PROP_CORNER_BOTTOM_LEFT:
        [node setCorner:prop - UI_PROP_CORNER_TOP_LEFT radius:value];
        break;
    case UI_PROP_MAX_LINES: {
        const NSInteger lines = value >= UI_LIMIT_NONE ? 0 : NSInteger(value);
        if (node->type == UI_NODE_TEXT) {
            ((UILabel *)content).numberOfLines = lines;
            ((UILabel *)content).lineBreakMode = lines > 0 ? NSLineBreakByTruncatingTail : NSLineBreakByWordWrapping;
        }
        field.maxLines = lines;
        [node changed];
        break;
    }
    case UI_PROP_ITEM_COUNT:
        [list showItems:int32_t(value)];
        break;
    case UI_PROP_SCROLL_TO_END:
        [list scrollToEnd];
        break;
    case UI_PROP_SCROLL_TO_ITEM:
        [list scrollToItem:int32_t(value)];
        break;
    case UI_PROP_CHECKED:
        if (node->type == UI_NODE_SWITCH) {
            [(UISwitch *)content setOn:value != 0 animated:content.window != nil];
        }
        break;
    case UI_PROP_EMPHASIS:
        button.emphasis = int(value);
        [node changed];
        break;
    case UI_PROP_ENABLED:
        button.enabled = value != 0;
        break;
    case UI_PROP_COUNT:
        badge.count = NSInteger(value);
        [node changed];
        break;
    case UI_PROP_QUIET:
        badge.quiet = value != 0;
        break;
    case UI_PROP_COVERED:
        node.accessibilityElementsHidden = value != 0;
        /* Make VoiceOver leave the elements that we hide. */
        UIAccessibilityPostNotification(UIAccessibilityLayoutChangedNotification, nil);
        break;
    case UI_PROP_HIDDEN:
        /* A hidden field would keep the keyboard open. */
        [node endEditing:YES];
        node.hidden = node->layout.hidden = value != 0;
        UIAccessibilityPostNotification(UIAccessibilityLayoutChangedNotification, nil);
        break;
    default:
        LOGI("setNumProp: unknown propId %d", prop);
        break;
    }
    hatter_relayout(node);
}

void setImageData(int32_t nodeId, const uint8_t *data, int32_t length)
{
    if (HatterNode *node = hatter_node(nodeId)) {
        showSource(node, [NSData dataWithBytes:data length:NSUInteger(length)]);
        hatter_relayout(node);
    }
}

void setHandler(int32_t nodeId, int32_t event, int32_t callback)
{
    HatterNode *node = hatter_node(nodeId);
    if (node && event >= 0 && event < int32_t(std::size(node->handlers))) {
        [node setHandler:event callback:callback];
    }
}

void detach(HatterNode *child)
{
    if (HatterNode *parent = child.parentNode) {
        std::vector<HatterNode *> &kids = parent->kids;
        kids.erase(std::remove(kids.begin(), kids.end(), child), kids.end());
        child.parentNode = nil;
    }
    [child removeFromSuperview];
}

void addChild(int32_t parentId, int32_t childId, int32_t index)
{
    HatterNode *parent = hatter_node(parentId), *child = hatter_node(childId);
    if (!parent || !child) {
        return;
    }
    child.parentNode = parent;
    const auto next = parent->kids.begin() + index;
    if (next == parent->kids.end()) {
        [parent.slot addSubview:child];
    } else {
        [parent.slot insertSubview:child belowSubview:*next];
    }
    parent->kids.insert(next, child);
    hatter_relayout(parent);
}

void removeChild(int32_t parentId, int32_t childId)
{
    HatterNode *parent = hatter_node(parentId), *child = hatter_node(childId);
    if (parent && child && child.parentNode == parent) {
        detach(child);
        hatter_relayout(parent);
    }
}

void destroyNode(int32_t nodeId)
{
    HatterNode *node = hatter_node(nodeId);
    if (!node) {
        return;
    }
    HatterNode *parent = node.parentNode;
    detach(node);
    if (area.root == node) {
        area.root = nil;
    }
    node.picture.gone = YES;
    nodes.erase(nodeId);
    hatter_relayout(parent);
}

void setRoot(int32_t nodeId)
{
    if (HatterNode *node = hatter_node(nodeId)) {
        area.root = node;
        LOGI("setRoot(node=%d)", nodeId);
    }
}

void clear()
{
    area.root = nil;
    nodes.clear();
    LOGI("clear()");
}

} // namespace

void hatter_fit_picture(HatterNode *node)
{
    HatterPicture *wanted = node.picture;
    const CGFloat scale = UIScreen.mainScreen.scale;
    const CGSize view = node.content.bounds.size, room = CGSizeMake(view.width * scale, view.height * scale);
    if (!wanted || (room.width <= wanted.room.width && room.height <= wanted.room.height)) {
        return;
    }
    wanted.room = room;
    const CGSize screen = UIScreen.mainScreen.nativeBounds.size;
    const CGFloat most = std::max(screen.width, screen.height);
    if (HatterDecoded *known = knownPicture(wanted.source, room, most)) {
        showDecoded(node, known);
        return;
    }
    static const dispatch_queue_t decoder = dispatch_queue_create(
        "hatter.pictures", dispatch_queue_attr_make_with_qos_class(DISPATCH_QUEUE_SERIAL, QOS_CLASS_USER_INITIATED, 0));
    __weak HatterNode *weak = node;
    /* A photo takes longer than a frame. */
    dispatch_async(decoder, ^{
        if (wanted.gone) {
            return;
        }
        /* Another view may have used the same picture meanwhile. */
        HatterDecoded *decoded = knownPicture(wanted.source, room, most) ?: decodePicture(wanted.source, room, most);
        dispatch_async(dispatch_get_main_queue(), ^{
            HatterNode *shown = weak;
            if (!decoded) {
                LOGE("Failed to load image: %{public}@", wanted.source);
            } else if (shown.picture == wanted) {
                showDecoded(shown, decoded);
            }
        });
    });
}

void hatter_show_frame(NSString *stream, UIImage *frame)
{
    for (const auto &[identifier, node] : nodes) {
        if ([node.stream isEqualToString:stream]) {
            UIImageView *view = (UIImageView *)node.content;
            const bool resized = !CGSizeEqualToSize(view.image.size, frame.size);
            view.image = frame;
            if (resized) {
                [node changed];
                hatter_relayout(node);
            }
        }
    }
}

BOOL hatter_present(UIViewController *shown)
{
    UIViewController *top = controller;
    while (top.presentedViewController && !top.presentedViewController.beingDismissed) {
        top = top.presentedViewController;
    }
    if (top.traitCollection.userInterfaceIdiom == UIUserInterfaceIdiomPad) {
        /* Menus are popovers here. UIKit throws if we don't say where to show
         * them. */
        UIPopoverPresentationController *popover = shown.popoverPresentationController;
        popover.sourceView = top.view;
        popover.sourceRect = CGRectMake(CGRectGetMidX(top.view.bounds), CGRectGetMidY(top.view.bounds), 0, 0);
        popover.permittedArrowDirections = UIPopoverArrowDirection(0);
    }
    [top presentViewController:shown animated:YES completion:nil];
    return top != nil;
}

/* Show a short message over the app for a moment. */
void hatter_toast(NSString *text)
{
    UIView *view = controller.view;
    UILabel *label = [[UILabel alloc] init];
    label.text = text;
    label.font = [UIFont preferredFontForTextStyle:UIFontTextStyleSubheadline];
    label.textAlignment = NSTextAlignmentCenter;
    label.textColor = UIColor.systemBackgroundColor;
    label.backgroundColor = [UIColor.labelColor colorWithAlphaComponent:0.85];
    label.clipsToBounds = YES;
    const CGSize size = [label sizeThatFits:view.bounds.size];
    const CGFloat width = std::ceil(size.width) + 32, height = std::ceil(size.height) + 16;
    label.frame = CGRectMake((view.bounds.size.width - width) / 2, CGRectGetMaxY(area.frame) - height - 32, width, height);
    label.layer.cornerRadius = height / 2;
    [view addSubview:label];
    UIAccessibilityPostNotification(UIAccessibilityAnnouncementNotification, text);
    [UIView animateWithDuration:0.3
        delay:1.5
        options:0
        animations:^{ label.alpha = 0; }
        completion:^(BOOL) { [label removeFromSuperview]; }];
}

namespace {

/* Show a message, because iOS doesn't. */
void copyText(const char *text)
{
    UIPasteboard.generalPasteboard.string = @(text);
    hatter_toast(@"Copied");
}

void openUri(const char *uri)
{
    NSURL *url = [NSURL URLWithString:@(uri) ?: @""];
    if (!url) {
        hatter_toast(@"No app opens this link");
        return;
    }
    [UIApplication.sharedApplication openURL:url options:@{} completionHandler:^(BOOL opened) {
        if (!opened) {
            hatter_toast(@"No app opens this link");
        }
    }];
}

int32_t darkMode()
{
    return traits().userInterfaceStyle == UIUserInterfaceStyleDark;
}

/* Check if the locale uses a 24-hour clock. Its time format has no AM/PM
 * marker. */
int32_t clock24()
{
    NSString *format = [NSDateFormatter dateFormatFromTemplate:@"j" options:0 locale:NSLocale.currentLocale];
    return ![format containsString:@"a"];
}

UIBridgeCallbacks *uiCallbacks()
{
    static UIBridgeCallbacks callbacks{};
    callbacks.createNode = createNode;
    callbacks.setStrProp = setStrProp;
    callbacks.setNumProp = setNumProp;
    callbacks.setImageData = setImageData;
    callbacks.setHandler = setHandler;
    callbacks.addChild = addChild;
    callbacks.removeChild = removeChild;
    callbacks.destroyNode = destroyNode;
    callbacks.setRoot = setRoot;
    callbacks.clear = clear;
    callbacks.darkMode = darkMode;
    callbacks.systemColors = systemColours;
    callbacks.systemFonts = systemFonts;
    callbacks.clock24 = clock24;
    callbacks.copyText = copyText;
    callbacks.openUri = openUri;
    hatter_add_files(&callbacks);
    return &callbacks;
}

} // namespace

/* ---- Public API ---- */

/*
 * Set platform globals (locale, files dir) that Haskell code may read
 * immediately during startMobileApp.  Called from Swift's
 * HaskellBridge.initialize() BEFORE haskellRunMain().
 */
void setup_ios_platform_globals(void)
{
    /* Cache the system locale from NSLocale.currentLocale */
    {
        NSString *lang = NSLocale.currentLocale.languageCode;
        NSString *region = NSLocale.currentLocale.countryCode;
        NSString *tag = region ? [NSString stringWithFormat:@"%@-%@", lang, region] : lang;
        setSystemLocale(strdup(tag.UTF8String));
    }

    /* Cache the app files directory (Application Support) */
    {
        NSString *appSupport = NSSearchPathForDirectoriesInDomains(
            NSApplicationSupportDirectory, NSUserDomainMask, YES).firstObject;
        if (appSupport) {
            /* Ensure the directory exists */
            [NSFileManager.defaultManager createDirectoryAtPath:appSupport
                                    withIntermediateDirectories:YES
                                                     attributes:nil
                                                          error:nil];
            setAppFilesDir(strdup(appSupport.UTF8String));
        }
    }

    /* Device info */
    {
        struct utsname systemInfo;
        uname(&systemInfo);
        setDeviceModel(strdup(systemInfo.machine));

        UIDevice *device = UIDevice.currentDevice;
        setDeviceName(strdup(device.name.UTF8String));
        setDeviceSystem(strdup(device.systemName.UTF8String));
        setDeviceOsVersion(strdup(device.systemVersion.UTF8String));

        setDeviceScreenDensity(strdup([NSString stringWithFormat:@"%.1f", UIScreen.mainScreen.scale].UTF8String));
        /* Layout units are points. */
        setDeviceLayoutDensity("1");
        /* Use the size of the screen until there's a window. */
        noteSize(UIScreen.mainScreen.bounds.size);
    }
}

/*
 * Set up the iOS UI bridge. Called from Swift before haskellRenderUI.
 * Registers callbacks with the platform-agnostic dispatcher.
 *
 * viewController: opaque pointer to the UIViewController (cast from Swift)
 * haskellCtx:     opaque Haskell context pointer
 */
void setup_ios_ui_bridge(void *viewController, void *haskellCtx)
{
    clear();
    /* iOS can remove our views while the app is in the background. We then have
     * to create all views again. */
    haskellResetUI(haskellCtx);
    controller = (__bridge UIViewController *)viewController;

    UIView *view = controller.view;
    area = [[HatterArea alloc] init];
    area.translatesAutoresizingMaskIntoConstraints = NO;
    [view addSubview:area];
    [NSLayoutConstraint activateConstraints:@[
        [area.topAnchor constraintEqualToAnchor:view.safeAreaLayoutGuide.topAnchor],
        [area.leadingAnchor constraintEqualToAnchor:view.safeAreaLayoutGuide.leadingAnchor],
        [area.trailingAnchor constraintEqualToAnchor:view.safeAreaLayoutGuide.trailingAnchor],
    ]];
    area.aboveKeyboard = [area.bottomAnchor constraintEqualToAnchor:view.keyboardLayoutGuide.topAnchor];
    area.atBottom = [area.bottomAnchor constraintEqualToAnchor:view.safeAreaLayoutGuide.bottomAnchor];
    area.atBottom.active = YES;
    for (NSNotificationName name in @[UIKeyboardWillShowNotification, UIKeyboardWillHideNotification]) {
        [NSNotificationCenter.defaultCenter addObserver:area selector:@selector(keyboardChanges:) name:name object:nil];
    }

    UIScreenEdgePanGestureRecognizer *edge =
        [[UIScreenEdgePanGestureRecognizer alloc] initWithTarget:area action:@selector(wentBack:)];
    edge.edges = UIRectEdgeLeft;
    [view addGestureRecognizer:edge];

    ui_register_callbacks(uiCallbacks());
    LOGI("iOS UI bridge initialized");
}
