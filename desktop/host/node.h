// A Hatter node as a Qt Quick item. It draws its background, holds what
// Qt Quick shows for it (a text, button, field, picture or scrolling view),
// and measures and places its children the way Android does.

#pragma once

#include <QColor>
#include <QImage>
#include <QPointer>
#include <QQuickItem>
#include <QQuickPaintedItem>
#include <QTimer>

#include <cmath>
#include <vector>

#include "HatterLayout.h"

class Host;
class Node;
class RoundedImage;
class Rows;

// Set a QML property of an item, such as "font.italic". An invalid value resets
// the property. Returns false if the item doesn't have it.
bool write(QQuickItem *item, const char *name, const QVariant &value);

struct NodeLayout : hatter::Layout {
    Node *const node;

    explicit NodeLayout(Node *node) : node(node) {}
    int type() const override;
    size_t count() const override;
    Layout &child(size_t i) override;
    hatter::Size leaf(const hatter::Spec &spec) override;
};

class Node : public QQuickItem {
    Q_OBJECT
    // HatterWindow.qml uses this to draw a border around the focused node.
    Q_PROPERTY(bool pressable MEMBER pressable CONSTANT)

public:
    Node(int type, Host *host);

    const int type;

    NodeLayout layout{this};
    double translateX = 0, translateY = 0;
    // The font its content was made with, once it has another.
    QVariant font;

    // Event handlers by Hatter's event type, -1 for none.
    int handlers[4] = {-1, -1, -1, -1};

    std::vector<Node *> kids;
    Node *parentNode = nullptr;

    // What Qt Quick shows for a leaf, or the Flickable of a scrolling view.
    QPointer<QQuickItem> content;
    QPointer<QQuickItem> background;

    // A lazy column's items, and the rows that show them.
    Rows *rows = nullptr;

    // True if a list shows the end.
    bool pinned = true;
    // The last position that we sent to the app, or -1.
    int position = -1;
    // Whether the next layout should scroll to the end and whether there are
    // new items since the last layout.
    bool jump = false, renewed = false;

    // While the host sets a field's text, which isn't the user typing.
    bool quiet = false;
    // The stream it shows frames of, by its key.
    QString stream;
    // The name of the icon.
    QString resource;
    // The colour that the app chose for the icon.
    QColor tint;
    // What screen readers say for it.
    QString label;
    bool pressable = false;

    bool scrolling() const;
    // Where the children's items go.
    QQuickItem *slot() const;

    // Take a child out of this node.
    void remove(Node *kid);

    // Get the item behind the content. We only create it if the app needs one.
    QQuickItem *behind();
    void setRadius(double radius);
    // A corner's radius, 0 the top left and on clockwise, or with NaN, the
    // radius again.
    void setCorner(int corner, double radius);

    // Get the item for the picture of an image node, or null.
    RoundedImage *picture() const;
    // Draw a picture that the layout sees as this large.
    void draw(const QImage &image, const QSizeF &size);
    // Show a picture instead of a stream or an icon.
    void setPicture(const QImage &image);

    void setHandler(int event, int callback);
    // Call the closest handler for an event and return whether we found one.
    bool send(int event);
    void setLabel(const QString &text);
    void announce();

    // Measure the item from Qt Quick.
    hatter::Size leaf(const hatter::Spec &spec);
    // Places the node, as last measured, and its children.
    void place(double x, double y);

public slots:
    void clicked();
    void flipped();
    void pressedLong();
    void edited();
    void moved();
    void tell();

protected:
    void mousePressEvent(QMouseEvent *event) override;
    void mouseReleaseEvent(QMouseEvent *event) override;
    void mouseUngrabEvent() override;
    void keyPressEvent(QKeyEvent *event) override;
    void updatePolish() override;

private:
    Host *host;
    QTimer hold;
    bool held = false;

    int where() const;
};

// A picture with round corners, painted here because Qt Quick can't mask
// an image without GL.
class RoundedImage : public QQuickPaintedItem {
    Q_OBJECT

public:
    explicit RoundedImage(QQuickItem *parent = nullptr);

    const QImage &image() const { return picture; }
    void setImage(const QImage &image, const QSizeF &size);
    void setScaleType(int value);
    void setRadius(qreal value);
    // Set the radius of a corner. NaN means the radius of all corners.
    void setCorner(int corner, qreal value);
    void paint(QPainter *painter) override;

private:
    QImage picture;
    // One of UI_SCALE_*.
    int scaleType = UI_SCALE_FIT;
    qreal radius = 0;
    qreal corners[4] = {NAN, NAN, NAN, NAN};
};
