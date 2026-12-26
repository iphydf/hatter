#import "HatterList.h"
#import "HatterNode.h"

#include <algorithm>
#include <cmath>
#include <map>
#include <unordered_map>
#include <vector>

extern "C" {
#include "Hatter.h"
}

namespace {

/* Native node of a row. We can reuse it for any item with the same shape. */
struct Row {
    int32_t node;
    int64_t shape;
};

/* The height we expect of an item before we have seen any. */
constexpr CGFloat unknownHeight = 60;

} // namespace

@implementation HatterList {
    __weak HatterNode *_node;
    std::vector<int64_t> _keys;
    /* Known item heights by key. */
    std::unordered_map<int64_t, CGFloat> _heights;
    /* Vertical position of each item, followed by the total height. */
    std::vector<CGFloat> _tops;
    std::map<int32_t, Row> _rows;
    std::unordered_map<int64_t, std::vector<int32_t>> _spare;
    /* Size, scroll offset and maximum scroll offset after the last layout. */
    CGSize _room;
    CGFloat _offset, _end;
    /* Index and position of the item that stays where it is on screen (-1 for
     * none). */
    int32_t _held;
    CGFloat _top;
    /* How far short content is pushed to the end. */
    CGFloat _pushed;
    BOOL _laying;
    /* Whether the row heights, the item positions and the row positions are
     * outdated. */
    BOOL _changed, _restack, _replace;
    /* The number of items after a render, or -1. */
    int32_t _pending;
    /* Index of the item to scroll to (-1 for none, INT32_MAX for the end). */
    int32_t _target;
}

- (instancetype)initWithNode:(HatterNode *)node
{
    if ((self = [super initWithFrame:CGRectZero])) {
        _node = node;
        _pending = -1;
        _target = -1;
        _tops = {0};
        self.alwaysBounceVertical = YES;
        self.contentInsetAdjustmentBehavior = UIScrollViewContentInsetAdjustmentNever;
        self.keyboardDismissMode = UIScrollViewKeyboardDismissModeInteractive;
    }
    return self;
}

- (CGFloat)length
{
    return _tops.back();
}

- (void)showItems:(int32_t)count
{
    _pending = count;
    [self setNeedsLayout];
}

- (void)rowsChanged
{
    /* We already measure each row after the app fills it. */
    if (!_laying) {
        _changed = YES;
        [self setNeedsLayout];
    }
}

- (void)scrollToEnd
{
    [self scrollToItem:INT32_MAX];
}

- (void)scrollToItem:(int32_t)position
{
    _target = position;
    [self setNeedsLayout];
}

/* Get the maximum scroll offset. */
- (CGFloat)most
{
    return std::max<CGFloat>(0, self.length - _room.height);
}

/* Check if the list was at its end before this layout. */
- (BOOL)atEnd
{
    return _offset >= _end - 1;
}

- (int32_t)itemAt:(CGFloat)y
{
    return (int32_t)(std::upper_bound(_tops.begin(), _tops.end(), y) - _tops.begin()) - 1;
}

/* UIKit calls this for each step of scrolling too. */
- (void)layoutSubviews
{
    [super layoutSubviews];
    HatterNode *node = _node;
    /* The inset is under the bar at the bottom of the screen. */
    const CGSize room = CGSizeMake(self.bounds.size.width, self.bounds.size.height - self.contentInset.bottom);
    if (_laying || !node || room.width <= 0) {
        return;
    }
    _laying = YES;
    /* UIKit may change the offset when our size changes. We ignore that unless
     * the user is scrolling. */
    if (CGSizeEqualToSize(room, _room) || self.dragging || self.decelerating) {
        _offset = self.contentOffset.y;
    }
    /* Choose an item that stays where it is on screen. If items were added or
     * removed, we use the last visible one. The first one can be a heading, and
     * older items come in after it. Otherwise, or at the end of the list, we
     * use the first item whose top is visible, so that rows grow downwards. */
    const BOOL renewed = _pending >= 0;
    const int32_t last = std::min([self itemAt:_offset + _room.height], (int32_t)_keys.size() - 1);
    _held = renewed && !self.atEnd ? last : std::min([self itemAt:_offset - 1] + 1, last);
    _top = _held < 0 ? 0 : _tops[_held];
    if (room.width != _room.width) {
        _heights.clear();
        _changed = _restack = YES;
    }
    _room = room;
    if (renewed) {
        [self renew];
    } else if (_changed) {
        for (const auto &[position, row] : _rows) {
            [self measure:row.node at:position];
        }
    }
    _changed = NO;
    [self settle];
    _offset = self.contentOffset.y;
    _end = self.most;
    _laying = NO;
    [node scrolledTo:_offset room:room.height length:self.length renewed:renewed];
}

- (void)measure:(int32_t)row at:(int32_t)position
{
    _replace = YES;
    HatterNode *view = hatter_node(row);
    const CGFloat height = view ? view->layout.measure({hatter::exactly(_room.width), hatter::atMost(INFINITY)}).height : 0;
    const auto [known, added] = _heights.try_emplace(_keys[position], height);
    if (added || known->second != height) {
        known->second = height;
        _restack = YES;
    }
}

/* Have the app fill a row with an item. */
- (void)bind:(int32_t)position row:(Row)row
{
    row.node = haskellOnLazyBind(hatter_context(), _node->nodeId, row.node, position);
    HatterNode *view = hatter_node(row.node);
    if (view && view.superview != self) {
        [self addSubview:view];
    }
    view.hidden = NO;
    _rows[position] = row;
    [self measure:row.node at:position];
}

- (void)recycle:(const Row &)row
{
    hatter_node(row.node).hidden = YES;
    _spare[row.shape].push_back(row.node);
}

/* Take the app's items after a render. */
- (void)renew
{
    std::vector<int64_t> keys(_pending);
    std::unordered_map<int64_t, int32_t> positions;
    for (int32_t i = 0; i < _pending; ++i) {
        keys[i] = haskellLazyItemKey(hatter_context(), _node->nodeId, i);
        positions.emplace(keys[i], i);
    }
    /* Use an earlier item if the app removed this one. */
    while (_held >= 0 && !positions.count(_keys[_held])) {
        --_held;
    }
    if (_held >= 0) {
        _top = _tops[_held];
        _held = positions[_keys[_held]];
    }
    std::map<int32_t, Row> rows;
    for (const auto &[position, row] : _rows) {
        const auto found = positions.find(_keys[position]);
        if (found == positions.end()) {
            [self recycle:row];
        } else {
            rows[found->second] = row;
        }
    }
    _keys = std::move(keys);
    _pending = -1;
    _rows.clear();
    _restack = YES;
    /* Bind the remaining rows again, because their content may have changed. */
    for (const auto &[position, row] : rows) {
        [self bind:position row:row];
    }
}

/* Work out where the items are. We don't know the heights of those that we
 * never showed, so we expect them to be like the others. */
- (void)stack
{
    CGFloat known = 0;
    for (const auto &[key, height] : _heights) {
        known += height;
    }
    const CGFloat expected = _heights.empty() ? unknownHeight : known / _heights.size();
    _tops.resize(_keys.size() + 1);
    CGFloat top = 0;
    for (size_t i = 0; i < _keys.size(); ++i) {
        _tops[i] = top;
        const auto height = _heights.find(_keys[i]);
        top += height == _heights.end() ? expected : height->second;
    }
    _tops.back() = top;
    _restack = NO;
    _replace = YES;
}

/* Get the scroll offset that we want. */
- (CGFloat)goal
{
    const CGFloat most = self.most;
    if (_target >= 0 && _target < (int32_t)_keys.size()) {
        const CGFloat middle = (_tops[_target] + _tops[_target + 1]) / 2;
        return std::clamp<CGFloat>(middle - _room.height / 2, 0, most);
    }
    if (_target >= 0) {
        return most;
    }
    /* Move by as much as the end or the held item moved. */
    const BOOL following = _node->layout.keepAtEnd && self.atEnd;
    const CGFloat offset = _offset + (following ? most - _end : _held < 0 ? 0 : _tops[_held] - _top);
    /* Only the user can scroll beyond the ends. */
    if (self.dragging || self.decelerating) {
        return offset;
    }
    /* UIKit rounds the offset. These errors add up, so we go to the exact end
     * if we're close to it. */
    return offset < most - 1 ? std::max<CGFloat>(0, offset) : most;
}

- (void)settle
{
    const CGFloat height = _room.height;
    /* Binding a row measures it. This can move other items, so we repeat until
     * nothing changes. */
    for (int pass = 0; pass < 10; ++pass) {
        if (_restack) {
            [self stack];
        }
        const CGSize size = CGSizeMake(_room.width, self.length);
        if (!CGSizeEqualToSize(self.contentSize, size)) {
            self.contentSize = size;
        }
        const CGFloat offset = self.goal;
        if (offset != self.contentOffset.y) {
            self.contentOffset = CGPointMake(0, offset);
        }
        const int32_t count = (int32_t)_keys.size();
        /* Have rows ready for half a screen above and below. */
        const int32_t first = std::clamp([self itemAt:offset - height / 2], 0, std::max(0, count - 1));
        const int32_t last = std::clamp([self itemAt:offset + height * 1.5], -1, count - 1);
        for (auto row = _rows.begin(); row != _rows.end();) {
            if (row->first < first || row->first > last) {
                [self recycle:row->second];
                row = _rows.erase(row);
            } else {
                ++row;
            }
        }
        for (int32_t i = first; i <= last; ++i) {
            if (_rows.count(i)) {
                continue;
            }
            const int64_t shape = haskellLazyItemShape(hatter_context(), _node->nodeId, i);
            std::vector<int32_t> &spare = _spare[shape];
            Row row{0, shape};
            if (!spare.empty()) {
                row.node = spare.back();
                spare.pop_back();
            }
            [self bind:i row:row];
        }
        if (!_restack) {
            break;
        }
    }
    _target = -1;
    /* Align short content with the bottom if the list is kept at its end. */
    const CGFloat pushed = _node->layout.keepAtEnd ? std::max<CGFloat>(0, height - self.length) : 0;
    /* Scrolling alone doesn't move the rows. */
    if (!_replace && pushed == _pushed) {
        return;
    }
    _replace = NO;
    _pushed = pushed;
    for (const auto &[position, row] : _rows) {
        [hatter_node(row.node) placeAt:CGPointMake(0, _tops[position] + pushed)];
    }
}

@end
