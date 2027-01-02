/*
 * View for a Hatter node.
 *
 * It draws the background, contains a UIKit view for leaves such as text and
 * buttons, and lays out child nodes like Android does. We can't use
 * UIStackView, because it doesn't support weights or margins.
 */

#pragma once

#import <MapKit/MapKit.h>
#import <UIKit/UIKit.h>
#import <WebKit/WebKit.h>

#include <vector>

#include "HatterLayout.h"

@class HatterNode;

struct NodeLayout : hatter::Layout {
    __unsafe_unretained HatterNode *node = nil;

    int type() const override;
    size_t count() const override;
    Layout &child(size_t i) override;
    hatter::Size leaf(const hatter::Spec &spec) override;
};

/* A picture that a node shows. We decode it on another thread. */
@interface HatterPicture : NSObject
/* The path of a file or NSData. */
@property (nonatomic, strong) id source;
/* View size in pixels for the last decoding. */
@property (nonatomic, assign) CGSize room;
/* The node shows something else now. */
@property (atomic, assign) BOOL gone;
@end

@interface HatterNode : UIView <MKMapViewDelegate, WKNavigationDelegate> {
@public
    int32_t nodeId;
    int type;
    NodeLayout layout;
    std::vector<HatterNode *> kids;
    /* Font size and style bits from UI_PROP_FONT_STYLE. A NaN size selects the
     * default. */
    CGFloat fontSize;
    int fontStyle;
    /* Callback IDs by event type, or -1 if unset. */
    int32_t handlers[5];
    CGFloat translateX, translateY;
    /* The app chooses this region for a map. */
    MKCoordinateRegion mapRegion;
}

/* UIKit view of a leaf, or the scroll view of a scrolling node. */
@property (nonatomic, strong) UIView *content;
@property (nonatomic, weak) HatterNode *parentNode;
@property (nonatomic, strong) HatterPicture *picture;
/* The video stream that this node shows. */
@property (nonatomic, copy) NSString *stream;

- (instancetype)initWithType:(int)type nodeId:(int32_t)nodeId;

/* Get the view that contains the child nodes. */
- (UIView *)slot;

- (void)setFill:(UIColor *)colour;
- (void)setBorder:(UIColor *)colour;
- (void)setRadius:(CGFloat)radius;
/* Set a corner's radius, clockwise from the top left. NaN means the radius of
 * all corners. */
- (void)setCorner:(int)corner radius:(CGFloat)radius;
- (void)setHandler:(int)event callback:(int32_t)callback;
- (void)setLabel:(NSString *)label;
/* Handle events from buttons, switches and text fields. */
- (void)tapped;
- (void)flipped:(UISwitch *)control;
- (void)typed:(NSString *)text;

/* Forget the size of the content, because it changed. */
- (void)changed;
- (hatter::Size)leaf:(const hatter::Spec &)spec;
/* Set the position of the node and its children. Measure the layout first. */
- (void)placeAt:(CGPoint)origin;
/* Apply the translation without a layout pass. */
- (void)shift;
/* Report the scroll position if it changed. If there are new items, we also
 * repeat a position near the start. */
- (void)scrolledTo:(CGFloat)offset room:(CGFloat)room length:(CGFloat)length renewed:(BOOL)renewed;

@end

/* From UIBridgeIOS.mm. */
HatterNode *hatter_node(int32_t nodeId);
/* The part of the screen for the app. It contains the root node. */
UIView *hatter_area(void);
void hatter_click(int32_t callback);
/* Decode the picture of a node if its view needs more pixels. */
void hatter_fit_picture(HatterNode *node);
/* Lay out again before the next frame because something in the node changed. */
void hatter_relayout(HatterNode *node);
