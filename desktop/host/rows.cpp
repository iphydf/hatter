#include "rows.h"

#include "host.h"
#include "node.h"

Rows::Rows(Host *host, int list, QObject *parent) : QAbstractListModel(parent), host(host), list(list)
{
}

int Rows::rowCount(const QModelIndex &parent) const
{
    return parent.isValid() ? 0 : count;
}

QVariant Rows::data(const QModelIndex &, int) const
{
    return {};
}

void Rows::update(Node *node, int items)
{
    QQuickItem *view = node->content;
    const double top = view->property("contentY").toDouble();
    std::map<int, QQuickItem *> seen;
    for (const auto &[item, row] : shown) {
        if (row.position >= 0 && item->y() < top + view->height()) {
            seen[row.position] = item;
        }
    }
    // Find the last visible item that still exists and keep it in place. We
    // don't use the first one because new items may go right after it if it's
    // a heading.
    int was = 0, now = seen.empty() ? 0 : -1;
    double gap = 0;
    std::unordered_map<qint64, int> places;
    for (auto last = seen.rbegin(); last != seen.rend() && now < 0; ++last) {
        was = last->first;
        gap = last->second->y() - top;
        now = find(shown[last->second].key, was, items, places);
    }
    if (now < 0) {
        beginResetModel();
        for (auto &[item, row] : shown) {
            row.position = -1;
        }
        count = items;
        endResetModel();
    } else {
        const int moved = now - was;
        if (moved > 0) {
            beginInsertRows({}, 0, moved - 1);
            count += moved;
            endInsertRows();
        } else if (moved < 0) {
            beginRemoveRows({}, 0, -moved - 1);
            count += moved;
            endRemoveRows();
        }
        if (items > count) {
            beginInsertRows({}, count, items - 1);
            count = items;
            endInsertRows();
        } else if (items < count) {
            beginRemoveRows({}, items, count - 1);
            count = items;
            endRemoveRows();
        }
    }
    // What they show may have changed too.
    for (auto &[item, row] : shown) {
        if (row.position >= 0) {
            row.position = item->property("index").toInt();
        }
        // Removed items have index -1 now.
        if (row.position >= 0) {
            fill(item, row);
        }
    }
    if (seen.empty()) {
        return;
    }
    QMetaObject::invokeMethod(view, "forceLayout");
    if (now < 0) {
        // Treat this as a new list because all visible items are gone.
        node->pinned = true;
        QMetaObject::invokeMethod(view, "positionViewAtBeginning");
    } else if (!(node->layout.keepAtEnd && node->pinned)) {
        QMetaObject::invokeMethod(view, "hold", Q_ARG(QVariant, now), Q_ARG(QVariant, gap));
    }
}

void Rows::lay()
{
    for (const auto &[item, row] : shown) {
        if (row.position >= 0) {
            size(item, row.row);
        }
    }
}

void Rows::bind(QQuickItem *item, int position)
{
    // Tab follows the stacking order and skips invisible rows.
    for (const auto &[other, row] : shown) {
        if (position > 0 && row.position == position - 1) {
            item->stackAfter(other);
        } else if (row.position == position + 1) {
            item->stackBefore(other);
        }
    }
    item->setVisible(true);
    Shown &row = shown[item];
    row.position = position;
    fill(item, row);
}

void Rows::pool(QQuickItem *item)
{
    shown[item].position = -1;
    item->setVisible(false);
}

void Rows::release(QQuickItem *item)
{
    const auto found = shown.find(item);
    if (found == shown.end()) {
        return;
    }
    const int row = found->second.row;
    shown.erase(found);
    if (Node *node = host->nodes.value(row)) {
        node->setParentItem(nullptr);
        spare.push_back(row);
    }
}

void Rows::fill(QQuickItem *item, Shown &row)
{
    if (row.row == 0 && !spare.empty()) {
        row.row = spare.back();
        spare.pop_back();
    }
    row.row = host->app.bind(host->app.ctx, list, row.row, row.position);
    row.key = host->app.key(host->app.ctx, list, row.position);
    size(item, row.row);
}

// As tall as its row is at the list's width.
void Rows::size(QQuickItem *item, int row)
{
    Node *node = host->nodes.value(row);
    if (!node) {
        item->setHeight(0);
        return;
    }
    if (node->parentItem() != item) {
        node->setParentItem(item);
    }
    const double height = node->layout.measure({hatter::exactly(item->width()), hatter::atMost(INFINITY)}).height;
    node->place(0, 0);
    item->setHeight(height);
}

int Rows::find(qint64 key, int was, int items, std::unordered_map<qint64, int> &places) const
{
    const auto at = [this](int position) { return host->app.key(host->app.ctx, list, position); };
    // Try these first because most changes are at only one end of the list.
    for (int guess : {was, was + items - count}) {
        if (guess >= 0 && guess < items && at(guess) == key) {
            return guess;
        }
    }
    if (places.empty()) {
        for (int position = 0; position < items; ++position) {
            places.emplace(at(position), position);
        }
    }
    const auto found = places.find(key);
    return found == places.end() ? -1 : found->second;
}
