/*
 * Lay out columns, rows, stacks and scrolling views like Android does. UIKit and
 * Qt Quick don't have such containers, so iOS and Qt share this code.
 */

#pragma once

#include <algorithm>
#include <cmath>
#include <vector>

extern "C" {
#include "UIBridge.h"
}

namespace hatter {

struct Size {
    double width = 0, height = 0;
};

struct Point {
    double x = 0, y = 0;
};

/* Available space along one axis. A node has to be exactly this long, or at
 * most. The size is infinite if there is no limit. */
struct Extent {
    bool exact;
    double size;

    double resolve(double wanted) const { return exact ? size : std::min(size, wanted); }
    Extent less(double by) const { return {exact, std::max(0.0, size - by)}; }
};

inline Extent exactly(double size) { return {true, size}; }
inline Extent atMost(double size) { return {false, size}; }

struct Spec {
    Extent w, h;
};

/* Layout of a node. iOS and Qt implement the virtual functions. */
class Layout {
public:
    virtual ~Layout() = default;

    /* Properties from the app. NaN means unset. */
    double width = NAN, height = NAN, weight = NAN;
    double margin = 0, paddingX = 0, paddingY = 0, maxWidth = INFINITY;
    /* One of UI_ALIGN_* (-1 if unset). */
    int alignSelf = -1;
    /* One of UI_ALIGN_*. Columns and rows use this to align children. */
    int gravity = UI_ALIGN_START;
    bool keepAtEnd = false;
    /* We don't lay out hidden nodes, because a page can have hundreds. They keep the
     * last size. */
    bool hidden = false;

    /* Results of measure. The offsets are the positions of the children inside
     * the padding. */
    Size size;
    std::vector<Point> offsets;
    /* Length of the scrolling content. */
    double contentLength = 0;

    /* Set a property. Returns false if it doesn't belong to the layout. */
    bool set(int prop, double value)
    {
        switch (prop) {
        case UI_PROP_WIDTH: width = value; return true;
        case UI_PROP_HEIGHT: height = value; return true;
        case UI_PROP_WEIGHT: weight = value; return true;
        case UI_PROP_ALIGN_SELF: alignSelf = std::isnan(value) ? -1 : int(value); return true;
        case UI_PROP_MARGIN: margin = std::isnan(value) ? 0 : value; return true;
        case UI_PROP_PADDING: paddingX = paddingY = value; return true;
        case UI_PROP_PADDING_Y: paddingY = value; return true;
        case UI_PROP_MAX_WIDTH: maxWidth = value >= UI_LIMIT_NONE ? INFINITY : value; return true;
        case UI_PROP_KEEP_AT_END: keepAtEnd = value == 1; return true;
        default: return false;
        }
    }

    /* Get the size of the node in this space and lay out its children. */
    Size measure(const Spec &spec)
    {
        if (hidden) {
            return size;
        }
        const Extent w{spec.w.exact, std::min(spec.w.size, maxWidth)};
        const Size inner = content({w.less(2 * paddingX), spec.h.less(2 * paddingY)});
        size = {w.resolve(inner.width + 2 * paddingX), spec.h.resolve(inner.height + 2 * paddingY)};
        return size;
    }

    /* Get the size inside the padding. */
    Size inside() const
    {
        return {std::max(0.0, size.width - 2 * paddingX), std::max(0.0, size.height - 2 * paddingY)};
    }

protected:
    /* One of UI_NODE_*. */
    virtual int type() const = 0;
    virtual size_t count() const = 0;
    virtual Layout &child(size_t i) = 0;
    /* Measure any other node, such as a text or a list. */
    virtual Size leaf(const Spec &spec) = 0;

private:
    std::vector<Layout *> children()
    {
        std::vector<Layout *> kids;
        for (size_t i = 0; i < count(); ++i) {
            kids.push_back(&child(i));
        }
        return kids;
    }

    /* Check if the node fills its parent. By default, children fill columns and
     * stacks, but not rows. */
    bool fills(bool byDefault) const { return alignSelf < 0 ? byDefault : alignSelf == UI_ALIGN_STRETCH; }

    /* Get the space for a child along one axis. */
    static Extent space(const Extent &parent, double used, double wanted, bool fills)
    {
        if (!std::isnan(wanted)) {
            return exactly(wanted);
        }
        const Extent left = parent.less(used);
        return {left.exact && fills, left.size};
    }

    /* Now that we know the size of the parent, measure a node that fills it
     * again. */
    void stretch(const Size &parent, bool wide, bool tall)
    {
        const Size full{wide && std::isnan(width) ? std::max(0.0, parent.width - 2 * margin) : size.width,
                        tall && std::isnan(height) ? std::max(0.0, parent.height - 2 * margin) : size.height};
        if (full.width != size.width || full.height != size.height) {
            measure({exactly(full.width), exactly(full.height)});
        }
    }

    /* Get the position of a child along one axis. */
    static double place(int align, double parent, double size, double margin)
    {
        return align == UI_ALIGN_CENTER ? (parent - size) / 2 : align == UI_ALIGN_END ? parent - size - margin : margin;
    }

    Size content(const Spec &spec)
    {
        switch (type()) {
        case UI_NODE_COLUMN: return linear(true, spec);
        case UI_NODE_ROW: return linear(false, spec);
        case UI_NODE_STACK: return stacked(spec);
        case UI_NODE_SCROLL_VIEW: return scroller(true, spec);
        case UI_NODE_HORIZONTAL_SCROLL_VIEW: return scroller(false, spec);
        default: return leaf(spec);
        }
    }

    /* Lay out a column or row. Children with a weight share the space that the
     * others leave. */
    Size linear(bool column, const Spec &spec)
    {
        const std::vector<Layout *> kids = children();
        const Extent along = column ? spec.h : spec.w, across = column ? spec.w : spec.h;
        const auto lengthOf = [column](const Layout *kid) {
            return (column ? kid->size.height : kid->size.width) + 2 * kid->margin;
        };
        const auto breadthOf = [column](const Layout *kid) {
            return (column ? kid->size.width : kid->size.height) + 2 * kid->margin;
        };
        const auto weighted = [](const Layout *kid) { return !std::isnan(kid->weight); };
        const auto measureKid = [column, across](Layout *kid, const Extent &length) {
            const double wanted = column ? kid->width : kid->height;
            const Extent breadth = space(across, 2 * kid->margin, wanted, kid->fills(column));
            kid->measure(column ? Spec{breadth, length} : Spec{length, breadth});
        };

        double used = 0, weights = 0;
        for (Layout *kid : kids) {
            if (along.exact && weighted(kid)) {
                used += 2 * kid->margin;
                weights += kid->weight;
            } else {
                measureKid(kid, space(along, used + 2 * kid->margin, column ? kid->height : kid->width, false));
                used += lengthOf(kid);
            }
        }
        if (!along.exact && std::any_of(kids.begin(), kids.end(), weighted)) {
            /* We are as long as the children, so there is no space left. The
             * children with a weight share their own space instead. */
            const Extent own = exactly(along.resolve(used));
            return linear(column, column ? Spec{spec.w, own} : Spec{own, spec.h});
        }
        double total = 0, widest = 0;
        for (Layout *kid : kids) {
            if (weighted(kid)) {
                measureKid(kid, exactly(weights > 0 ? std::max(0.0, along.size - used) * kid->weight / weights : 0));
            }
            total += lengthOf(kid);
            widest = std::max(widest, breadthOf(kid));
        }
        const double length = along.resolve(total), breadth = across.resolve(widest);
        const Size own = column ? Size{breadth, length} : Size{length, breadth};

        /* In a column, gravity aligns each child. In a row, it moves all of
         * them. */
        double at = column ? 0 : place(gravity, length, total, 0);
        offsets.clear();
        for (Layout *kid : kids) {
            const bool fills = kid->fills(column);
            kid->stretch(own, column && fills, !column && fills);
            const int align = kid->alignSelf >= 0 ? kid->alignSelf : column ? gravity : UI_ALIGN_START;
            const double side = place(align, breadth, breadthOf(kid) - 2 * kid->margin, kid->margin);
            offsets.push_back(column ? Point{side, at + kid->margin} : Point{at + kid->margin, side});
            at += lengthOf(kid);
        }
        return own;
    }

    /* Lay out children on top of each other. */
    Size stacked(const Spec &spec)
    {
        const std::vector<Layout *> kids = children();
        Size widest;
        for (Layout *kid : kids) {
            const double margins = 2 * kid->margin;
            const bool fills = kid->fills(true);
            kid->measure({space(spec.w, margins, kid->width, fills), space(spec.h, margins, kid->height, fills)});
            widest.width = std::max(widest.width, kid->size.width + margins);
            widest.height = std::max(widest.height, kid->size.height + margins);
        }
        const Size own{spec.w.resolve(widest.width), spec.h.resolve(widest.height)};
        offsets.clear();
        for (Layout *kid : kids) {
            const bool fills = kid->fills(true);
            kid->stretch(own, fills, fills);
            offsets.push_back({place(kid->alignSelf, own.width, kid->size.width, kid->margin),
                               place(kid->alignSelf, own.height, kid->size.height, kid->margin)});
        }
        return own;
    }

    /* Lay out scrolling content without a length limit. */
    Size scroller(bool column, const Spec &spec)
    {
        const Extent endless = atMost(INFINITY);
        const Size inner = linear(column, column ? Spec{spec.w, endless} : Spec{endless, spec.h});
        contentLength = column ? inner.height : inner.width;
        const double length = (column ? spec.h : spec.w).resolve(contentLength);
        return column ? Size{inner.width, length} : Size{length, inner.height};
    }
};

} // namespace hatter
