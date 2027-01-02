#include "node.h"

#include <QAccessible>
#include <QKeyEvent>
#include <QMouseEvent>
#include <QPainter>
#include <QPainterPath>
#include <QQmlContext>
#include <QQmlEngine>
#include <QQmlProperty>

#include <algorithm>
#include <utility>

#include "host.h"
#include "rows.h"

bool write(QQuickItem *item, const char *name, const QVariant &value)
{
    return item && QQmlProperty(item, QString::fromLatin1(name), qmlContext(item)).write(value);
}

int NodeLayout::type() const { return node->type; }
size_t NodeLayout::count() const { return node->kids.size(); }
hatter::Layout &NodeLayout::child(size_t i) { return node->kids[i]->layout; }
hatter::Size NodeLayout::leaf(const hatter::Spec &spec) { return node->leaf(spec); }

Node::Node(int type, Host *host) : type(type), host(host)
{
    // By default, JavaScript owns the nodes that it gets from Qt's functions. It
    // would delete the node that Tab goes to.
    QQmlEngine::setObjectOwnership(this, QQmlEngine::CppOwnership);
    hold.setSingleShot(true);
    hold.setInterval(500);
    connect(&hold, &QTimer::timeout, this, [this] {
        held = send(UI_EVENT_LONG_PRESS);
    });
}

bool Node::scrolling() const
{
    return type == UI_NODE_SCROLL_VIEW || type == UI_NODE_HORIZONTAL_SCROLL_VIEW
        || type == UI_NODE_LAZY_COLUMN;
}

QQuickItem *Node::slot() const
{
    if (scrolling() && content) {
        return content->property("contentItem").value<QQuickItem *>();
    }
    return const_cast<Node *>(this);
}

void Node::remove(Node *kid)
{
    kids.erase(std::remove(kids.begin(), kids.end(), kid), kids.end());
    kid->parentNode = nullptr;
    kid->setParentItem(nullptr);
}

QQuickItem *Node::behind()
{
    if (!background) {
        background = host->make("Background", this);
    }
    return background;
}

void Node::setRadius(double radius)
{
    write(behind(), "radius", radius);
    if (RoundedImage *image = picture()) {
        image->setRadius(radius);
    }
}

void Node::setCorner(int corner, double radius)
{
    static const char *const names[] = {"topLeftRadius", "topRightRadius", "bottomRightRadius",
                                        "bottomLeftRadius"};
    write(behind(), names[corner], std::isnan(radius) ? QVariant() : QVariant(radius));
    if (RoundedImage *image = picture()) {
        image->setCorner(corner, radius);
    }
}

RoundedImage *Node::picture() const
{
    return qobject_cast<RoundedImage *>(content);
}

void Node::draw(const QImage &image, const QSizeF &size)
{
    if (RoundedImage *shown = picture()) {
        shown->setImage(image, size);
    }
}

void Node::setPicture(const QImage &image)
{
    stream.clear();
    resource.clear();
    draw(image, image.size());
}

void Node::setHandler(int event, int callback)
{
    handlers[event] = callback;
    // Buttons and switches take their own taps; other nodes take them once
    // they listen.
    if (type != UI_NODE_BUTTON && type != UI_NODE_SWITCH
        && (event == UI_EVENT_CLICK || event == UI_EVENT_LONG_PRESS)) {
        setAcceptedMouseButtons(Qt::LeftButton | Qt::RightButton);
        setActiveFocusOnTab(true);
    }
    // Qt doesn't send clicked after a long press if pressAndHold is connected.
    // We only connect it if the app wants long presses.
    if (type == UI_NODE_BUTTON && event == UI_EVENT_LONG_PRESS) {
        connect(content, SIGNAL(pressAndHold()), this, SLOT(pressedLong()), Qt::UniqueConnection);
    }
    if (event == UI_EVENT_SCROLLED) {
        position = UI_LIST_END;
    }
    announce();
}

bool Node::send(int event)
{
    const Node *node = this;
    while (node && node->handlers[event] < 0) {
        node = node->parentNode;
    }
    if (node) {
        host->click(node->handlers[event]);
    }
    return node;
}

void Node::setLabel(const QString &text)
{
    label = text;
    announce();
}

// Says the label on the node once it takes taps, as a button screen
// readers can press, else on its control. Qt's Accessible is attached
// through the window's QML, which knows it.
void Node::announce()
{
    const bool tapped = type != UI_NODE_BUTTON && type != UI_NODE_SWITCH
        && (handlers[UI_EVENT_CLICK] >= 0 || handlers[UI_EVENT_LONG_PRESS] >= 0);
    QQuickItem *said = tapped || !content ? static_cast<QQuickItem *>(this) : content.data();
    QQmlContext *context = qmlContext(said == this ? static_cast<QObject *>(host->window.data()) : said);
    if (said == this && content && !label.isEmpty()) {
        QQmlProperty(content, QStringLiteral("Accessible.name"), qmlContext(content)).write(QString());
    }
    if (!label.isEmpty()) {
        QQmlProperty(said, QStringLiteral("Accessible.name"), context).write(label);
    }
    if (tapped && !pressable) {
        QQmlProperty role(this, QStringLiteral("Accessible.role"), context);
        role.write(int(QAccessible::Button));
        if (QObject *accessible = role.object()) {
            connect(accessible, SIGNAL(pressAction()), this, SLOT(clicked()));
            pressable = true;
        }
    }
}

// What Qt Quick shows, as big as it wants within the spec. Wrapped text is
// as tall as the width it gets makes it.
hatter::Size Node::leaf(const hatter::Spec &spec)
{
    if (!content) {
        return {spec.w.resolve(0), spec.h.resolve(0)};
    }
    if (rows) {
        // Lists fill the width. Qt estimates the height of the other rows.
        return {std::isinf(spec.w.size) ? 0 : spec.w.size, spec.h.resolve(content->property("contentHeight").toDouble())};
    }
    const double width = spec.w.resolve(content->implicitWidth());
    if (content->width() != width) {
        content->setWidth(width);
    }
    return {width, spec.h.resolve(content->implicitHeight())};
}

void Node::place(double x, double y)
{
    if (layout.hidden) {
        return;
    }
    setPosition({x + translateX, y + translateY});
    setSize({layout.size.width, layout.size.height});
    if (background) {
        background->setSize(size());
    }
    const hatter::Size inside = layout.inside();
    const QRectF inner(layout.paddingX, layout.paddingY, inside.width, inside.height);
    if (content) {
        content->setPosition(inner.topLeft());
        content->setSize(inner.size());
    }
    const QPointF origin = scrolling() ? QPointF() : inner.topLeft();
    for (size_t i = 0; i < kids.size() && i < layout.offsets.size(); ++i) {
        kids[i]->place(origin.x() + layout.offsets[i].x, origin.y() + layout.offsets[i].y);
    }
    if (rows && content) {
        const bool toEnd = std::exchange(jump, false) || (layout.keepAtEnd && pinned);
        rows->lay();
        // Short content kept at its end sits at the end.
        const auto settle = [&] {
            const double length = content->property("contentHeight").toDouble();
            content->setProperty("topMargin", layout.keepAtEnd ? std::max(0.0, inner.height() - length) : 0.0);
            if (toEnd) {
                QMetaObject::invokeMethod(content, "positionViewAtEnd");
            }
            return length;
        };
        // Qt estimates the height until it creates the rows. Correct it here.
        if (settle() != content->property("contentHeight").toDouble()) {
            settle();
        }
        // If the list is still near the start, we tell the app again. It may
        // want to load more items.
        if (std::exchange(renewed, false)) {
            pinned = pinned || where() >= UI_LIST_END;
            if (position == UI_LIST_START || position == UI_LIST_BOTH) {
                position = -1;
            }
            moved();
        }
    } else if (scrolling() && content) {
        const bool vertical = type == UI_NODE_SCROLL_VIEW;
        content->setProperty("contentWidth", vertical ? inner.width() : layout.contentLength);
        content->setProperty("contentHeight", vertical ? layout.contentLength : inner.height());
    }
}

void Node::clicked()
{
    host->click(handlers[UI_EVENT_CLICK]);
}

// Undo the flip that Qt already applied. Only the app moves switches.
void Node::flipped()
{
    content->setProperty("checked", !content->property("checked").toBool());
    clicked();
}

void Node::pressedLong()
{
    host->click(handlers[UI_EVENT_LONG_PRESS]);
}

void Node::edited()
{
    if (!quiet) {
        host->text(handlers[UI_EVENT_TEXT_CHANGE], content->property("text").toString());
    }
}

// Get the ListPosition of a list. Everything within one screen of the start
// counts as near the start.
int Node::where() const
{
    // The first row isn't always at 0 because Qt doesn't move existing rows
    // when we add new ones before them.
    const double at = content->property("contentY").toDouble() - content->property("originY").toDouble();
    // A list knows where its ends are, from rows it may not have made.
    const bool end = content->property("atYEnd").toBool();
    return at <= content->height() ? (end ? UI_LIST_BOTH : UI_LIST_START) : (end ? UI_LIST_END : UI_LIST_MIDDLE);
}

// Remember if we're at the end and tell the app about the new position.
void Node::moved()
{
    if (!content) {
        return;
    }
    const int now = where();
    if (!host->laying) {
        pinned = now >= UI_LIST_END;
    }
    // Don't call the app right away because it may render while we're still
    // laying out.
    if (handlers[UI_EVENT_SCROLLED] >= 0 && now != position) {
        QMetaObject::invokeMethod(this, &Node::tell, Qt::QueuedConnection);
    }
}

void Node::tell()
{
    const int now = where();
    // If there are new items, we wait for the next layout.
    if (!renewed && now != position) {
        position = now;
        host->scroll(handlers[UI_EVENT_SCROLLED], now);
    }
}

// A tap, or a long press: held, or with the secondary button.
void Node::mousePressEvent(QMouseEvent *event)
{
    if (event->button() == Qt::RightButton) {
        send(UI_EVENT_LONG_PRESS);
        return;
    }
    held = false;
    hold.start();
}

void Node::mouseReleaseEvent(QMouseEvent *event)
{
    hold.stop();
    if (!held && event->button() == Qt::LeftButton && contains(event->position())) {
        send(UI_EVENT_CLICK);
    }
}

// A scrolling view took the press over, as the user drags it.
void Node::mouseUngrabEvent()
{
    hold.stop();
}

// Handle taps and long presses from the keyboard. A text field inside this
// node also passes Return on to us, but that's not a tap.
void Node::keyPressEvent(QKeyEvent *event)
{
    const int key = event->key();
    const bool tap = key == Qt::Key_Space || key == Qt::Key_Return || key == Qt::Key_Enter;
    const bool menu = key == Qt::Key_Menu || (key == Qt::Key_F10 && event->modifiers() == Qt::ShiftModifier);
    if (hasActiveFocus() && !event->isAutoRepeat() && (tap || menu)) {
        send(tap ? UI_EVENT_CLICK : UI_EVENT_LONG_PRESS);
    } else {
        event->ignore();
    }
}

// The root lays the window out before it's drawn.
void Node::updatePolish()
{
    if (this == host->root) {
        host->layout();
    }
}

RoundedImage::RoundedImage(QQuickItem *parent) : QQuickPaintedItem(parent)
{
    setAntialiasing(true);
}

void RoundedImage::setImage(const QImage &image, const QSizeF &size)
{
    picture = image;
    setImplicitSize(size.width(), size.height());
    update();
}

void RoundedImage::setScaleType(int value)
{
    scaleType = value;
    update();
}

void RoundedImage::setRadius(qreal value)
{
    radius = value;
    update();
}

void RoundedImage::setCorner(int corner, qreal value)
{
    corners[corner] = value;
    update();
}

void RoundedImage::paint(QPainter *painter)
{
    if (picture.isNull()) {
        return;
    }
    const QSizeF box = size();
    // Like a Rectangle, no corner is rounder than half the shorter side.
    const qreal most = std::min(box.width(), box.height()) / 2;
    qreal r[4];
    for (int i = 0; i < 4; ++i) {
        r[i] = std::clamp(std::isnan(corners[i]) ? radius : corners[i], qreal(0), most);
    }
    painter->setRenderHints(QPainter::Antialiasing | QPainter::SmoothPixmapTransform);
    if (r[0] > 0 || r[1] > 0 || r[2] > 0 || r[3] > 0) {
        const qreal w = box.width(), h = box.height();
        // Arc boxes clockwise from the top left. A square corner has an
        // empty box.
        const QRectF arcs[] = {{0, 0, 2 * r[0], 2 * r[0]},
                               {w - 2 * r[1], 0, 2 * r[1], 2 * r[1]},
                               {w - 2 * r[2], h - 2 * r[2], 2 * r[2], 2 * r[2]},
                               {0, h - 2 * r[3], 2 * r[3], 2 * r[3]}};
        QPainterPath path;
        for (int i = 0; i < 4; ++i) {
            // An arc joins the path with a line.
            if (r[i] > 0) {
                path.arcTo(arcs[i], 180 - 90 * i, -90);
            } else {
                path.lineTo(arcs[i].topLeft());
            }
        }
        path.closeSubpath();
        painter->setClipPath(path);
    }
    QSizeF shown = picture.size();
    if (scaleType == UI_SCALE_FIT) {
        shown.scale(box, Qt::KeepAspectRatio);
    } else if (scaleType == UI_SCALE_FILL) {
        shown.scale(box, Qt::KeepAspectRatioByExpanding);
    }
    const QPointF corner((box.width() - shown.width()) / 2, (box.height() - shown.height()) / 2);
    painter->drawImage(QRectF(corner, shown), picture);
}
