#import "HatterNode.h"
#import "HatterList.h"

#import <QuartzCore/QuartzCore.h>

#include <algorithm>
#include <cmath>

extern "C" {
#include "Hatter.h"
}

namespace {

/* Create a rounded rectangle. The radii start at the top left and go
 * clockwise. */
CGPathRef rounded(CGRect box, const CGFloat radii[4]) CF_RETURNS_RETAINED;
CGPathRef rounded(CGRect box, const CGFloat radii[4])
{
    const CGFloat most = std::min(box.size.width, box.size.height) / 2;
    CGFloat r[4];
    for (int i = 0; i < 4; ++i) {
        r[i] = std::clamp<CGFloat>(radii[i], 0, most);
    }
    const CGFloat left = CGRectGetMinX(box), top = CGRectGetMinY(box);
    const CGFloat right = CGRectGetMaxX(box), bottom = CGRectGetMaxY(box);
    CGMutablePathRef path = CGPathCreateMutable();
    CGPathMoveToPoint(path, NULL, left + r[0], top);
    CGPathAddArcToPoint(path, NULL, right, top, right, bottom, r[1]);
    CGPathAddArcToPoint(path, NULL, right, bottom, left, bottom, r[2]);
    CGPathAddArcToPoint(path, NULL, left, bottom, left, top, r[3]);
    CGPathAddArcToPoint(path, NULL, left, top, right, top, r[0]);
    CGPathCloseSubpath(path);
    return path;
}

/* Maximum swipe offset and minimum distance to trigger the event. */
constexpr CGFloat swipeDistance = 72, swipeEnough = 56;

} // namespace

int NodeLayout::type() const { return node->type; }
size_t NodeLayout::count() const { return node->kids.size(); }
hatter::Layout &NodeLayout::child(size_t i) { return node->kids[i]->layout; }
hatter::Size NodeLayout::leaf(const hatter::Spec &spec) { return [node leaf:spec]; }

@implementation HatterPicture
@end

@interface HatterNode () <UIGestureRecognizerDelegate>
@end

@implementation HatterNode {
    CGPoint _origin;
    /* Last position that we sent to the app, or -1. */
    int32_t _position;
    /* Cached content size. It's only valid for the same available space. */
    BOOL _measured;
    CGSize _room, _natural;

    CAShapeLayer *_shape;
    UIColor *_fill, *_border;
    CGFloat _radius, _corners[4];

    NSString *_label;
    UITapGestureRecognizer *_tap;
    UILongPressGestureRecognizer *_hold;
    UIPanGestureRecognizer *_swipe;
}

- (instancetype)initWithType:(int)nodeType nodeId:(int32_t)identifier
{
    if ((self = [super initWithFrame:CGRectZero])) {
        type = nodeType;
        nodeId = identifier;
        layout.node = self;
        fontSize = NAN;
        mapRegion.span = MKCoordinateSpanMake(1, 1);
        _position = -1;
        for (int32_t &handler : handlers) {
            handler = -1;
        }
        for (CGFloat &corner : _corners) {
            corner = NAN;
        }
    }
    return self;
}

- (BOOL)scrolling
{
    return type == UI_NODE_SCROLL_VIEW || type == UI_NODE_HORIZONTAL_SCROLL_VIEW || type == UI_NODE_LAZY_COLUMN;
}

- (UIView *)slot
{
    return self.scrolling && self.content ? self.content : self;
}

- (void)setContent:(UIView *)content
{
    [_content removeFromSuperview];
    _content = content;
    if (content) {
        [self addSubview:content];
    }
    [self changed];
}

/* ---- Background ---- */

/* Get the space from our edges to the edges of the screen. This is 0 for edges
 * that aren't at the edge of the app's part of the screen. */
- (UIEdgeInsets)beyond
{
    UIView *top = self;
    while ([top isKindOfClass:[HatterNode class]]) {
        top = top.superview;
    }
    /* We can't do this in a list, because the user can scroll it. */
    if (!top || top != hatter_area()) {
        return UIEdgeInsetsZero;
    }
    const CGRect here = [self convertRect:self.bounds toView:top], room = top.bounds;
    const UIEdgeInsets bars = top.superview.safeAreaInsets;
    const auto space = [](CGFloat distance, CGFloat bar) { return distance < 0.5 ? bar : 0; };
    return UIEdgeInsetsMake(
        space(CGRectGetMinY(here), bars.top),
        space(CGRectGetMinX(here), bars.left),
        space(CGRectGetMaxY(room) - CGRectGetMaxY(here), bars.bottom),
        space(CGRectGetMaxX(room) - CGRectGetMaxX(here), bars.right));
}

/* Get the box to fill. It continues to the edge of the screen, like the bars of
 * other apps. */
- (CGRect)filled:(const CGFloat[4])radii
{
    const UIEdgeInsets beyond = self.beyond;
    /* The edge goes from this corner to the next one. We keep round corners. */
    const auto more = [&](int corner, CGFloat size) {
        return radii[corner] <= 0 && radii[(corner + 1) % 4] <= 0 ? -size : 0;
    };
    return UIEdgeInsetsInsetRect(self.bounds, UIEdgeInsetsMake(
        more(0, beyond.top), more(3, beyond.left), more(2, beyond.bottom), more(1, beyond.right)));
}

- (void)draw
{
    if (!_shape) {
        if (!_fill && !_border) {
            return;
        }
        _shape = [CAShapeLayer layer];
        _shape.lineWidth = 1;
        [self.layer insertSublayer:_shape atIndex:0];
    }
    CGFloat radii[4];
    for (int i = 0; i < 4; ++i) {
        radii[i] = std::isnan(_corners[i]) ? _radius : _corners[i];
    }
    /* Don't animate, because we change these as the app renders. */
    [CATransaction begin];
    [CATransaction setDisableActions:YES];
    _shape.frame = self.bounds;
    const CGRect box = [self filled:radii];
    /* Core Animation draws half of the line outside of the path. If we made a box
     * smaller than nothing, we'd get infinite numbers. */
    const CGFloat half = _border ? std::min<CGFloat>(0.5, std::min(box.size.width, box.size.height) / 2) : 0;
    CGPathRef path = rounded(CGRectInset(box, half, half), radii);
    _shape.path = path;
    CGPathRelease(path);
    _shape.fillColor = _fill.CGColor;
    _shape.strokeColor = _border.CGColor;
    [CATransaction commit];
}

/* Cut off what's outside of the round corners. If the corners are different, we
 * only do this for pictures. */
- (void)clipContent
{
    const bool same = std::all_of(_corners, _corners + 4, [](CGFloat corner) { return std::isnan(corner); });
    const CGSize box = self.bounds.size;
    self.layer.cornerRadius = same ? std::min(_radius, std::min(box.width, box.height) / 2) : 0;
    /* With round corners, the background never goes beyond our bounds. */
    self.clipsToBounds = self.layer.cornerRadius > 0;
    if (![self.content isKindOfClass:[UIImageView class]]) {
        return;
    }
    self.content.clipsToBounds = YES;
    self.content.layer.mask = nil;
    if (same) {
        return;
    }
    CGFloat radii[4];
    for (int i = 0; i < 4; ++i) {
        radii[i] = std::isnan(_corners[i]) ? _radius : _corners[i];
    }
    CAShapeLayer *mask = [CAShapeLayer layer];
    CGPathRef path = rounded(self.content.bounds, radii);
    mask.path = path;
    CGPathRelease(path);
    self.content.layer.mask = mask;
}

- (void)setFill:(UIColor *)colour
{
    _fill = colour;
    [self draw];
}

- (void)setBorder:(UIColor *)colour
{
    _border = colour;
    [self draw];
}

- (void)setRadius:(CGFloat)radius
{
    _radius = radius;
    [self draw];
    [self clipContent];
}

- (void)setCorner:(int)corner radius:(CGFloat)radius
{
    _corners[corner] = radius;
    [self draw];
    [self clipContent];
}

/* ---- Touches ---- */

- (void)setHandler:(int)event callback:(int32_t)callback
{
    handlers[event] = callback;
    /* Taps on buttons and switches are handled by UIKit. A web page sends this
     * event after loading. */
    const BOOL control = type == UI_NODE_BUTTON || type == UI_NODE_SWITCH || type == UI_NODE_WEBVIEW;
    if (event == UI_EVENT_CLICK && !control && !_tap) {
        _tap = [[UITapGestureRecognizer alloc] initWithTarget:self action:@selector(tapped)];
        [self addGestureRecognizer:_tap];
    } else if (event == UI_EVENT_LONG_PRESS && !_hold) {
        _hold = [[UILongPressGestureRecognizer alloc] initWithTarget:self action:@selector(held:)];
        [self addGestureRecognizer:_hold];
    } else if (event == UI_EVENT_SWIPE && !_swipe) {
        _swipe = [[UIPanGestureRecognizer alloc] initWithTarget:self action:@selector(swiped:)];
        _swipe.delegate = self;
        [self addGestureRecognizer:_swipe];
    }
}

/* Let touches through to views below if we don't handle them. Android does the
 * same. */
- (UIView *)hitTest:(CGPoint)point withEvent:(UIEvent *)event
{
    UIView *hit = [super hitTest:point withEvent:event];
    return hit == self && !self.tappable && !_swipe ? nil : hit;
}

/* Only the app can change the switch, so we undo the change here. */
- (void)flipped:(UISwitch *)control
{
    [control setOn:!control.on animated:YES];
    hatter_click(handlers[UI_EVENT_CLICK]);
}

- (void)tapped
{
    hatter_click(handlers[UI_EVENT_CLICK]);
}

- (void)typed:(NSString *)text
{
    if (handlers[UI_EVENT_TEXT_CHANGE] >= 0) {
        haskellOnUITextChange(hatter_context(), handlers[UI_EVENT_TEXT_CHANGE], text.UTF8String);
    }
}

- (void)webView:(WKWebView *)web didFinishNavigation:(WKNavigation *)navigation
{
    [self tapped];
}

- (void)mapView:(MKMapView *)map regionDidChangeAnimated:(BOOL)animated
{
    const MKCoordinateRegion region = map.region;
    const double zoom = std::clamp(std::log2(360.0 / region.span.longitudeDelta), 1.0, 20.0);
    [self typed:[NSString stringWithFormat:@"%.6f,%.6f,%.1f", region.center.latitude, region.center.longitude, zoom]];
}

- (void)held:(UILongPressGestureRecognizer *)hold
{
    if (hold.state == UIGestureRecognizerStateBegan) {
        [[[UIImpactFeedbackGenerator alloc] initWithStyle:UIImpactFeedbackStyleMedium] impactOccurred];
        hatter_click(handlers[UI_EVENT_LONG_PRESS]);
    }
}

/* Only swipe to the right. The list takes everything else. */
- (BOOL)gestureRecognizerShouldBegin:(UIGestureRecognizer *)recognizer
{
    if (recognizer != _swipe) {
        return [super gestureRecognizerShouldBegin:recognizer];
    }
    const CGPoint speed = [_swipe velocityInView:self];
    return speed.x > 2 * std::abs(speed.y);
}

/* Give priority to the back gesture at the edge of the screen. */
- (BOOL)gestureRecognizer:(UIGestureRecognizer *)recognizer
    shouldRequireFailureOfGestureRecognizer:(UIGestureRecognizer *)other
{
    return [other isKindOfClass:[UIScreenEdgePanGestureRecognizer class]];
}

- (void)swiped:(UIPanGestureRecognizer *)swipe
{
    const CGFloat moved = [swipe translationInView:self.superview].x;
    if (swipe.state == UIGestureRecognizerStateChanged) {
        self.transform = CGAffineTransformMakeTranslation(std::clamp<CGFloat>(moved, 0, swipeDistance), 0);
    } else if (swipe.state >= UIGestureRecognizerStateEnded) {
        [UIView animateWithDuration:0.2 animations:^{ self.transform = CGAffineTransformIdentity; }];
        if (swipe.state == UIGestureRecognizerStateEnded && moved >= swipeEnough) {
            hatter_click(handlers[UI_EVENT_SWIPE]);
        }
    }
}

- (BOOL)tappable
{
    return _tap || _hold;
}

/* Fade what the finger is on. The innermost view that takes taps does it. */
- (void)touchesBegan:(NSSet<UITouch *> *)touches withEvent:(UIEvent *)event
{
    if (self.tappable) {
        self.alpha = 0.6;
    } else {
        [super touchesBegan:touches withEvent:event];
    }
}

- (void)unfade
{
    [UIView animateWithDuration:0.2 animations:^{ self.alpha = 1; }];
}

- (void)touchesEnded:(NSSet<UITouch *> *)touches withEvent:(UIEvent *)event
{
    if (self.tappable) {
        [self unfade];
    } else {
        [super touchesEnded:touches withEvent:event];
    }
}

- (void)touchesCancelled:(NSSet<UITouch *> *)touches withEvent:(UIEvent *)event
{
    if (self.tappable) {
        [self unfade];
    } else {
        [super touchesCancelled:touches withEvent:event];
    }
}

/* ---- Accessibility ---- */

- (void)setLabel:(NSString *)label
{
    _label = label;
    if (self.tappable) {
        return;
    }
    self.content.accessibilityLabel = label;
    if (type == UI_NODE_TEXT || type == UI_NODE_IMAGE) {
        self.content.isAccessibilityElement = YES;
    } else {
        /* VoiceOver doesn't find what's inside of an element. */
        self.content.accessibilityContainerType = UIAccessibilityContainerTypeSemanticGroup;
    }
}

- (BOOL)holdsTappable
{
    for (HatterNode *kid : kids) {
        if (kid.tappable || kid->type == UI_NODE_BUTTON || kid->type == UI_NODE_SWITCH || [kid holdsTappable]) {
            return YES;
        }
    }
    return NO;
}

/* If there are no other controls inside, read a tappable view as a single
 * button. */
- (BOOL)isAccessibilityElement
{
    return self.tappable && (_label.length > 0 || ![self holdsTappable]);
}

- (UIAccessibilityTraits)accessibilityTraits
{
    return self.tappable ? UIAccessibilityTraitButton : UIAccessibilityTraitNone;
}

- (void)collectTexts:(NSMutableArray<NSString *> *)texts
{
    if (_label.length > 0) {
        [texts addObject:_label];
        return;
    }
    if ([self.content isKindOfClass:[UILabel class]] && ((UILabel *)self.content).text.length > 0) {
        [texts addObject:((UILabel *)self.content).text];
    }
    for (HatterNode *kid : kids) {
        [kid collectTexts:texts];
    }
}

- (NSString *)accessibilityLabel
{
    NSMutableArray<NSString *> *texts = [NSMutableArray array];
    [self collectTexts:texts];
    return [texts componentsJoinedByString:@", "];
}

- (BOOL)accessibilityActivate
{
    if (handlers[UI_EVENT_CLICK] < 0) {
        return NO;
    }
    [self tapped];
    return YES;
}

- (NSArray<UIAccessibilityCustomAction *> *)accessibilityCustomActions
{
    if (handlers[UI_EVENT_LONG_PRESS] < 0) {
        return nil;
    }
    return @[[[UIAccessibilityCustomAction alloc] initWithName:@"More" actionHandler:^BOOL(UIAccessibilityCustomAction *) {
        hatter_click(self->handlers[UI_EVENT_LONG_PRESS]);
        return YES;
    }]];
}

/* ---- Layout ---- */

- (void)changed
{
    _measured = NO;
}

/* Measure the UIKit view of a leaf. */
- (hatter::Size)leaf:(const hatter::Spec &)spec
{
    if (type == UI_NODE_LAZY_COLUMN) {
        return {std::isinf(spec.w.size) ? 0 : spec.w.size, spec.h.resolve(((HatterList *)self.content).length)};
    }
    const CGSize room = CGSizeMake(std::min(spec.w.size, CGFLOAT_MAX), std::min(spec.h.size, CGFLOAT_MAX));
    if (!_measured || !CGSizeEqualToSize(room, _room)) {
        _natural = [self naturalIn:room];
        _room = room;
        _measured = YES;
    }
    return {spec.w.resolve(_natural.width), spec.h.resolve(_natural.height)};
}

- (CGSize)naturalIn:(CGSize)room
{
    switch (type) {
    case UI_NODE_IMAGE:
        return ((UIImageView *)self.content).image.size;
    case UI_NODE_MAP_VIEW:
    case UI_NODE_WEBVIEW:
        return CGSizeMake(room.width == CGFLOAT_MAX ? 200 : room.width, room.height == CGFLOAT_MAX ? 200 : room.height);
    default:
        return self.content ? [self.content sizeThatFits:room] : CGSizeZero;
    }
}

- (void)placeAt:(CGPoint)origin
{
    if (layout.hidden) {
        return;
    }
    /* Set the bounds and centre, because a frame doesn't mean anything while
     * a swipe moves the view. */
    self.bounds = CGRectMake(0, 0, layout.size.width, layout.size.height);
    _origin = origin;
    [self shift];
    [self draw];
    const hatter::Size inside = layout.inside();
    const CGRect inner = CGRectMake(layout.paddingX, layout.paddingY, inside.width, inside.height);
    if (self.content) {
        CGRect frame = inner;
        /* UILabel centres its text. We start at the top. */
        if (type == UI_NODE_TEXT && _measured) {
            frame.size.height = std::min(frame.size.height, _natural.height);
        }
        if (type == UI_NODE_SCROLL_VIEW || type == UI_NODE_LAZY_COLUMN) {
            /* Show items under the bar of the system too. The last one ends above it. */
            const CGFloat below = layout.paddingY > 0 ? 0 : self.beyond.bottom;
            UIScrollView *scroll = (UIScrollView *)self.content;
            frame.size.height += below;
            scroll.contentInset = UIEdgeInsetsMake(0, 0, below, 0);
            scroll.verticalScrollIndicatorInsets = scroll.contentInset;
        }
        self.content.frame = frame;
        hatter_fit_picture(self);
    }
    [self clipContent];
    const CGPoint start = self.scrolling ? CGPointZero : inner.origin;
    for (size_t i = 0; i < kids.size() && i < layout.offsets.size(); ++i) {
        [kids[i] placeAt:CGPointMake(start.x + layout.offsets[i].x, start.y + layout.offsets[i].y)];
    }
    if (type == UI_NODE_SCROLL_VIEW || type == UI_NODE_HORIZONTAL_SCROLL_VIEW) {
        UIScrollView *scroll = (UIScrollView *)self.content;
        const BOOL vertical = type == UI_NODE_SCROLL_VIEW;
        const CGFloat length = layout.contentLength;
        scroll.contentSize = vertical ? CGSizeMake(inner.size.width, length) : CGSizeMake(length, inner.size.height);
    }
}

- (void)shift
{
    self.center = CGPointMake(_origin.x + translateX + layout.size.width / 2,
                              _origin.y + translateY + layout.size.height / 2);
}

- (void)scrolledTo:(CGFloat)offset room:(CGFloat)room length:(CGFloat)length renewed:(BOOL)renewed
{
    const int32_t callback = handlers[UI_EVENT_SCROLLED];
    if (callback < 0) {
        return;
    }
    const BOOL start = offset <= room, end = offset + room >= length - 1;
    const int32_t now = start && end ? UI_LIST_BOTH : end ? UI_LIST_END : start ? UI_LIST_START : UI_LIST_MIDDLE;
    /* Say it again if there are new items and we're still near the start. */
    if (now == _position && !(renewed && start)) {
        return;
    }
    _position = now;
    /* Defer this until after the layout pass, because the app renders again. */
    dispatch_async(dispatch_get_main_queue(), ^{ haskellOnUIScroll(hatter_context(), callback, now); });
}

@end
