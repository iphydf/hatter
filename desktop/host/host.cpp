#include "host.h"

#include <QClipboard>
#include <QDesktopServices>
#include <QKeyEvent>
#include <QMouseEvent>
#include <QDir>
#include <QFontDatabase>
#include <QApplication>
#include <QLocale>
#include <QLoggingCategory>
#include <QOffscreenSurface>
#include <QOpenGLContext>
#include <QOpenGLFunctions>
#include <QQmlProperty>
#include <QQuickStyle>
#include <QStandardPaths>
#include <QStyleHints>
#include <QSysInfo>
#include <QTimer>
#include <QUrl>

#include <algorithm>
#include <chrono>
#include <utility>

#include "Hatter.h"
#include "node.h"
#include "notifications.h"
#include "platform.h"
#include "rows.h"

Host *host = nullptr;

namespace {

bool dark()
{
    return QGuiApplication::styleHints()->colorScheme() == Qt::ColorScheme::Dark;
}

const char *kindOf(int type)
{
    switch (type) {
    case UI_NODE_TEXT:
    case UI_NODE_MAP_VIEW:
    case UI_NODE_WEBVIEW:
        return "Text";
    case UI_NODE_BUTTON:
        return "Button";
    case UI_NODE_SWITCH:
        return "Switch";
    case UI_NODE_BADGE:
        return "Badge";
    case UI_NODE_TEXT_INPUT:
        return "Field";
    case UI_NODE_IMAGE:
        return "Image";
    case UI_NODE_SCROLL_VIEW:
    case UI_NODE_HORIZONTAL_SCROLL_VIEW:
        return "Flickable";
    case UI_NODE_LAZY_COLUMN:
        return "List";
    default:
        return nullptr;
    }
}

// Icons are drawn at this size, and shown smaller.
constexpr int iconSide = 96;

// Back, as Escape or the mouse's back button, goes to the app first, after
// any dialog it has open. After Tab, we scroll to the newly focused item.
class Keys : public QObject {
protected:
    bool eventFilter(QObject *watched, QEvent *event) override
    {
        const int key = event->type() == QEvent::KeyPress ? static_cast<QKeyEvent *>(event)->key() : 0;
        const bool button = event->type() == QEvent::MouseButtonPress
            && static_cast<QMouseEvent *>(event)->button() == Qt::BackButton;
        if ((key == Qt::Key_Escape || key == Qt::Key_Back || button) && host->popups == 0) {
            return host->app.back(host->app.ctx) != 0;
        }
        if (key == Qt::Key_Tab || key == Qt::Key_Backtab) {
            QMetaObject::invokeMethod(host->window, [] { host->reveal(); }, Qt::QueuedConnection);
        }
        return QObject::eventFilter(watched, event);
    }
};

// What draws the window, as DeviceInfo says it. Drawn by the CPU where Qt
// Quick would use OpenGL and there is no driver for it, as for a program
// from Nix on other Linux systems: else Qt aborts.
QByteArray drawing()
{
    // Qt Quick's software renderer where the user chose it, as where GL
    // fails even to be tried: for the window too, else it's made for GL.
    if (qgetenv("QT_QUICK_BACKEND") == "software") {
        QQuickWindow::setGraphicsApi(QSGRendererInterface::Software);
        return "software";
    }
    switch (QQuickWindow::graphicsApi()) {
    case QSGRendererInterface::OpenGL: {
        QOpenGLContext context;
        if (!context.create()) {
            QQuickWindow::setGraphicsApi(QSGRendererInterface::Software);
            return "software";
        }
        QOffscreenSurface surface;
        surface.create();
        if (!context.makeCurrent(&surface)) {
            return "OpenGL";
        }
        // As the driver names itself, which says if it draws with the CPU too.
        const QByteArray renderer = reinterpret_cast<const char *>(context.functions()->glGetString(GL_RENDERER));
        context.doneCurrent();
        return "OpenGL: " + renderer;
    }
    case QSGRendererInterface::Software:
        return "software";
    case QSGRendererInterface::Vulkan:
        return "Vulkan";
    case QSGRendererInterface::Metal:
        return "Metal";
    case QSGRendererInterface::Direct3D11:
        return "Direct3D 11";
    case QSGRendererInterface::Direct3D12:
        return "Direct3D 12";
    // None chosen, nothing drawn (for tests), or one Qt 6 can't draw with.
    case QSGRendererInterface::Unknown:
    case QSGRendererInterface::Null:
    case QSGRendererInterface::OpenVG:
        break;
    }
    return {};
}

} // namespace

Host::Host(QQmlEngine *engine) : engine(engine)
{
#ifdef HATTER_QT_QRC
    Q_INIT_RESOURCE(hatter_qml);
#endif
    qmlRegisterType<RoundedImage>("Hatter.Qt", 1, 0, "RoundedImage");
}

bool Host::open(const HatterQtApp &with)
{
    app = with;
    window = qobject_cast<QQuickWindow *>(create("Window"));
    if (!window) {
        return false;
    }
    window->setTitle(QGuiApplication::applicationDisplayName());
    const auto resized = [this] { relayout(); };
    QObject::connect(window, &QQuickWindow::widthChanged, window, resized);
    QObject::connect(window, &QQuickWindow::heightChanged, window, resized);
    watchStyle();
    window->installEventFilter(new Keys);
    QObject::connect(window, &QWindow::visibilityChanged, window, [this](QWindow::Visibility visibility) {
        setVisible(visibility != QWindow::Minimized && visibility != QWindow::Hidden);
    });
    app.lifecycle(app.ctx, LIFECYCLE_CREATE);
    setVisible(true);
    app.render(app.ctx);
    return true;
}

void Host::closed()
{
    setVisible(false);
    app.lifecycle(app.ctx, LIFECYCLE_DESTROY);
}

void Host::reveal()
{
    QQuickItem *at = window->activeFocusItem();
    while (at && !qobject_cast<Node *>(at)) {
        at = at->parentItem();
    }
    const QQuickItem *const shown = at;
    while (at && (at = at->parentItem())) {
        const auto *node = qobject_cast<Node *>(at);
        if (!node || !node->scrolling() || !node->content) {
            continue;
        }
        QQuickItem *view = node->content;
        const QRectF box = shown->mapRectToItem(view, shown->boundingRect());
        const auto scroll = [view](const char *position, double start, double end, double room) {
            const double by = start < 0 ? start : std::max(0.0, std::min(start, end - room));
            view->setProperty(position, view->property(position).toDouble() + by);
        };
        scroll("contentX", box.left(), box.right(), view->width());
        scroll("contentY", box.top(), box.bottom(), view->height());
    }
}

// Tell the app that the window was shown or hidden. Android sends the same
// events to an activity. This is called twice when the window closes, but the
// app should only get each event once.
void Host::setVisible(bool now)
{
    if (now != std::exchange(visible, now)) {
        app.lifecycle(app.ctx, now ? LIFECYCLE_START : LIFECYCLE_PAUSE);
        app.lifecycle(app.ctx, now ? LIFECYCLE_RESUME : LIFECYCLE_STOP);
    }
}

QObject *Host::create(const char *kind, const QVariantMap &properties)
{
    std::unique_ptr<QQmlComponent> &component = components[kind];
    if (!component) {
        component = std::make_unique<QQmlComponent>(
            engine, QUrl(QStringLiteral("qrc:/Hatter/Qt/qml/Hatter%1.qml").arg(QLatin1String(kind))));
    }
    QObject *object = component->createWithInitialProperties(properties);
    if (!object) {
        qWarning() << "Hatter: no" << kind << component->errors();
    }
    return object;
}

QQuickItem *Host::make(const char *kind, QQuickItem *parent)
{
    QObject *object = create(kind);
    auto *item = qobject_cast<QQuickItem *>(object);
    if (!item) {
        delete object;
        return nullptr;
    }
    // Gone with its node.
    item->setParent(parent);
    item->setParentItem(parent);
    return item;
}

QColor Host::colour(const char *name) const
{
    return QQmlProperty::read(window, QString::fromLatin1(name), qmlContext(window)).value<QColor>();
}

void Host::watchStyle()
{
    // The app chooses its colours for the platform's, and icons follow.
    const auto restyled = [this] {
        retint();
        hatter_qt_redraw(app.ctx);
    };
    QObject::connect(QGuiApplication::styleHints(), &QStyleHints::colorSchemeChanged, window, restyled);
    // A new accent comes in a new palette.
    QObject::connect(window, &QQuickWindow::paletteChanged, window, restyled);
}

void Host::retint()
{
    for (Node *node : nodes) {
        if (!node->resource.isEmpty()) {
            drawIcon(node);
        }
    }
}

void Host::drawIcon(Node *node)
{
    const QColor tint = node->tint.isValid() ? node->tint : colour("Material.foreground");
    const QImage image = icon(node->resource, QSize(iconSide, iconSide), tint);
    node->draw(image, iconSize(node->resource));
}

void Host::showFrame(const QString &key, const QImage &frame)
{
    for (Node *node : nodes) {
        if (node->stream == key) {
            node->draw(frame, frame.size());
        }
    }
}

void Host::relayout()
{
    if (root && !laying) {
        root->polish();
    }
}

void Host::layout()
{
    if (!root || !window) {
        return;
    }
    laying = true;
    const QQuickItem *area = window->contentItem();
    root->layout.measure({hatter::exactly(area->width()), hatter::exactly(area->height())});
    root->place(0, 0);
    laying = false;
}

void Host::click(int callback)
{
    if (callback >= 0) {
        app.event(app.ctx, callback);
    }
}

void Host::toast(const QString &text)
{
    if (window) {
        QMetaObject::invokeMethod(window, "toast", Q_ARG(QVariant, text));
    }
}

void Host::text(int callback, const QString &value)
{
    if (callback >= 0) {
        app.text(app.ctx, callback, value.toUtf8().constData());
    }
}

void Host::scroll(int callback, int position)
{
    if (callback >= 0) {
        app.scroll(app.ctx, callback, position);
    }
}

int Host::createNode(int type)
{
    auto *node = new Node(type, this);
    const int id = nextId++;
    nodes[id] = node;
    const char *kind = kindOf(type);
    QQuickItem *content = kind ? make(kind, node) : nullptr;
    if (!content) {
        return id;
    }
    node->content = content;
    const auto changed = [this] { relayout(); };
    QObject::connect(content, &QQuickItem::implicitWidthChanged, node, changed);
    QObject::connect(content, &QQuickItem::implicitHeightChanged, node, changed);
    switch (type) {
    case UI_NODE_BUTTON:
        QObject::connect(content, SIGNAL(clicked()), node, SLOT(clicked()));
        break;
    case UI_NODE_TEXT_INPUT:
        QObject::connect(content, SIGNAL(textChanged()), node, SLOT(edited()));
        break;
    case UI_NODE_SWITCH:
        // Only the user's flips, not the app setting it.
        QObject::connect(content, SIGNAL(toggled()), node, SLOT(flipped()));
        break;
    case UI_NODE_MAP_VIEW:
        content->setProperty("text", QStringLiteral("Map"));
        break;
    case UI_NODE_LAZY_COLUMN:
        node->rows = new Rows(this, id, content);
        content->setProperty("rows", QVariant::fromValue<QObject *>(node->rows));
        content->setProperty("model", QVariant::fromValue<QObject *>(node->rows));
        QObject::connect(content, SIGNAL(contentYChanged()), node, SLOT(moved()));
        QObject::connect(content, SIGNAL(contentHeightChanged()), node, SLOT(moved()));
        break;
    case UI_NODE_HORIZONTAL_SCROLL_VIEW:
        content->setProperty("vertical", false);
        break;
    }
    return id;
}

void Host::setStrProp(int id, int prop, const char *value)
{
    Node *node = nodes.value(id);
    if (!node) {
        return;
    }
    QQuickItem *content = node->content;
    const QString text = QString::fromUtf8(value);
    // An empty colour is undefined in QML. The item then uses its own colour.
    const auto colour = [&text] { return text.isEmpty() ? QVariant() : QVariant(QColor(text)); };
    switch (prop) {
    case UI_PROP_TEXT:
    case UI_PROP_WEBVIEW_URL:
        // Not what the user typed back over what they typed since.
        if (content && content->property("text").toString() != text) {
            node->quiet = true;
            content->setProperty("text", text);
            node->quiet = false;
        }
        break;
    case UI_PROP_HINT: write(content, "hint", text); break;
    case UI_PROP_FIELD_LABEL: write(content, "label", text); break;
    case UI_PROP_LABEL: node->setLabel(text); break;
    case UI_PROP_COLOR:
        if (node->type == UI_NODE_IMAGE) {
            node->tint = QColor(text);
            drawIcon(node);
        } else {
            write(content, "ownColour", colour());
        }
        break;
    case UI_PROP_BG_COLOR:
        write(node->type == UI_NODE_BUTTON ? content : node->behind(), "ownBackground", colour());
        break;
    case UI_PROP_BORDER_COLOR: write(node->behind(), "ownBorder", colour()); break;
    case UI_PROP_IMAGE_FILE: node->setPicture(shownFile(text)); break;
    case UI_PROP_IMAGE_STREAM:
        node->setPicture({});
        node->stream = text;
        break;
    case UI_PROP_IMAGE_RESOURCE:
        node->setPicture({});
        node->resource = text;
        drawIcon(node);
        break;
    default:
        qInfo("Hatter: no string property %d on Qt yet", prop);
    }
    relayout();
}

void Host::setNumProp(int id, int prop, double value)
{
    Node *node = nodes.value(id);
    if (!node) {
        return;
    }
    if (node->layout.set(prop, value)) {
        relayout();
        return;
    }
    QQuickItem *content = node->content;
    switch (prop) {
    case UI_PROP_CHECKED: write(content, "checked", value != 0); break;
    case UI_PROP_ENABLED: write(content, "enabled", value != 0); break;
    case UI_PROP_QUIET: write(content, "quiet", value != 0); break;
    case UI_PROP_COUNT: write(content, "count", int(value)); break;
    case UI_PROP_MAX_LINES: write(content, "maxLines", int(value)); break;
    case UI_PROP_TRANSLATE_X: node->translateX = value; break;
    case UI_PROP_TRANSLATE_Y: node->translateY = value; break;
    case UI_PROP_HIDDEN:
        node->layout.hidden = value != 0;
        node->setVisible(value == 0);
        // Qt still sends keys to invisible fields.
        node->setEnabled(value == 0);
        relayout();
        break;
    case UI_PROP_EMPHASIS:
        write(content, "highlighted", value == UI_EMPHASIS_PRIMARY);
        write(content, "tonal", value == UI_EMPHASIS_SECONDARY);
        write(content, "destructive", value == UI_EMPHASIS_DESTRUCTIVE);
        break;
    case UI_PROP_INPUT_TYPE:
        write(content, "password", value == UI_INPUT_PASSWORD);
        write(content, "number", value == UI_INPUT_NUMBER);
        write(content, "address", value == UI_INPUT_ADDRESS);
        write(content, "multiline", value == UI_INPUT_MULTILINE);
        break;
    case UI_PROP_FONT_SIZE:
        if (content && std::isnan(value)) {
            content->setProperty("font", node->font);
        } else if (content) {
            if (!node->font.isValid()) {
                node->font = content->property("font");
            }
            write(content, "font.pixelSize", value);
        }
        break;
    case UI_PROP_FONT_STYLE: {
        const int style = int(value);
        const QFont monospace = QFontDatabase::systemFont(QFontDatabase::FixedFont);
        write(content, "font.weight",
              int(style & UI_STYLE_BOLD ? QFont::Bold : style & UI_STYLE_MEDIUM ? QFont::Medium : QFont::Normal));
        write(content, "font.italic", bool(style & UI_STYLE_ITALIC));
        write(content, "font.family", (style & UI_STYLE_MONOSPACE ? monospace : QGuiApplication::font()).family());
        break;
    }
    case UI_PROP_GRAVITY: {
        // Align the children of a node or the text in the content.
        node->layout.gravity = int(value);
        const auto side = value == UI_ALIGN_CENTER ? Qt::AlignHCenter
            : value == UI_ALIGN_END                ? Qt::AlignRight
                                                   : Qt::AlignLeft;
        write(content, "horizontalAlignment", int(side));
        break;
    }
    case UI_PROP_SCALE_TYPE:
        if (RoundedImage *image = node->picture()) {
            image->setScaleType(int(value));
        }
        break;
    case UI_PROP_CORNER_RADIUS:
        // A field draws the border itself.
        if (!write(content, "corner", value)) {
            node->setRadius(value);
        }
        break;
    case UI_PROP_CORNER_TOP_LEFT:
    case UI_PROP_CORNER_TOP_RIGHT:
    case UI_PROP_CORNER_BOTTOM_RIGHT:
    case UI_PROP_CORNER_BOTTOM_LEFT:
        node->setCorner(prop - UI_PROP_CORNER_TOP_LEFT, value);
        break;
    case UI_PROP_AUTO_FOCUS:
        if (content && value == 1) {
            // Wait until the field is in the window. Otherwise, an old field
            // would keep the focus.
            QMetaObject::invokeMethod(content, [content] { content->forceActiveFocus(); }, Qt::QueuedConnection);
        }
        break;
    case UI_PROP_ITEM_COUNT:
        if (node->rows) {
            // Android binds the rows once it lays the list out, after the
            // render that set the count.
            QMetaObject::invokeMethod(node, [this, node, items = int(value)] {
                // Don't treat this as scrolling by the user.
                laying = true;
                node->rows->update(node, items);
                laying = false;
                node->renewed = true;
                relayout();
            }, Qt::QueuedConnection);
        }
        break;
    case UI_PROP_SCROLL_TO_END:
        // Wait for items that the app adds in the same render.
        QMetaObject::invokeMethod(node, [this, node] {
            node->jump = node->pinned = true;
            relayout();
        }, Qt::QueuedConnection);
        break;
    case UI_PROP_SCROLL_TO_ITEM:
        if (node->rows) {
            // After the render, because it may add items first.
            QMetaObject::invokeMethod(content, [node, content, index = int(value)] {
                node->pinned = false;
                QMetaObject::invokeMethod(content, "center", Q_ARG(QVariant, index));
                node->moved();
            }, Qt::QueuedConnection);
        }
        break;
    default:
        qInfo("Hatter: no number property %d on Qt yet", prop);
    }
    relayout();
}

void Host::setImageData(int id, const uint8_t *data, int length)
{
    if (Node *node = nodes.value(id)) {
        node->setPicture(shownPicture(QByteArray::fromRawData(reinterpret_cast<const char *>(data), length)));
        relayout();
    }
}

void Host::setHandler(int id, int event, int callback)
{
    Node *node = nodes.value(id);
    if (node && event >= 0 && event < int(std::size(node->handlers))) {
        node->setHandler(event, callback);
    }
}

void Host::addChild(int parentId, int childId, int index)
{
    Node *parent = nodes.value(parentId), *child = nodes.value(childId);
    if (parent && child) {
        child->parentNode = parent;
        child->setParentItem(parent->slot());
        const auto next = parent->kids.begin() + index;
        if (next != parent->kids.end()) {
            child->stackBefore(*next);
        }
        parent->kids.insert(next, child);
        relayout();
    }
}

void Host::removeChild(int parentId, int childId)
{
    Node *parent = nodes.value(parentId), *child = nodes.value(childId);
    if (parent && child) {
        parent->remove(child);
        relayout();
    }
}

void Host::destroyNode(int id)
{
    Node *node = nodes.take(id);
    if (!node) {
        return;
    }
    if (node->parentNode) {
        node->parentNode->remove(node);
    }
    while (!node->kids.empty()) {
        node->remove(node->kids.back());
    }
    if (node == root) {
        root = nullptr;
    }
    node->setParentItem(nullptr);
    // It may be what the user is tapping.
    node->deleteLater();
    relayout();
}

void Host::setRoot(int id)
{
    Node *node = nodes.value(id);
    if (!node || !window) {
        return;
    }
    if (root && root != node) {
        root->setParentItem(nullptr);
    }
    root = node;
    root->parentNode = nullptr;
    root->setParentItem(window->contentItem());
    relayout();
}

void Host::clear()
{
    while (!nodes.isEmpty()) {
        destroyNode(nodes.constBegin().key());
    }
}

extern "C" {

void hatter_qt_init(int *argc, char **argv)
{
    if (!qEnvironmentVariableIsSet("QT_LOGGING_RULES")) {
        QLoggingCategory::setFilterRules(QStringLiteral("qt.qpa.wayland.textinput.warning=false"));
    }
    QQuickStyle::setStyle(QStringLiteral("Material"));
    // An application of widgets, for the desktop's file dialogs.
    auto *application = new QApplication(*argc, argv);
    const QByteArray graphics = drawing();
    host = new Host(new QQmlEngine(application));
    host->graphics = graphics;
    host->notifications = systemNotifications();
}

const char *hatter_qt_files_dir(void)
{
    static const QByteArray path = [] {
        const QString dir = QStandardPaths::writableLocation(QStandardPaths::AppDataLocation);
        QDir().mkpath(dir);
        return dir.toUtf8();
    }();
    return path.constData();
}

HatterQtDevice hatter_qt_device(void)
{
    static const QByteArray model = QSysInfo::prettyProductName().toUtf8();
    static const QByteArray version = QSysInfo::productVersion().toUtf8();
    static const QByteArray name = QSysInfo::machineHostName().toUtf8();
    // Qt's lengths are already independent of the screen's density.
    return {model.constData(), version.constData(), "1", "400", "760", host->graphics.constData(), name.constData()};
}

UIBridgeCallbacks *hatter_qt_ui(void)
{
    static UIBridgeCallbacks callbacks{};
    callbacks.createNode = [](int32_t type) { return int32_t(host->createNode(type)); };
    callbacks.setStrProp = [](int32_t id, int32_t prop, const char *value) { host->setStrProp(id, prop, value); };
    callbacks.setNumProp = [](int32_t id, int32_t prop, double value) { host->setNumProp(id, prop, value); };
    callbacks.setImageData = [](int32_t id, const uint8_t *data, int32_t length) {
        host->setImageData(id, data, length);
    };
    callbacks.setHandler = [](int32_t id, int32_t event, int32_t callback) { host->setHandler(id, event, callback); };
    callbacks.addChild = [](int32_t parent, int32_t child, int32_t index) { host->addChild(parent, child, index); };
    callbacks.removeChild = [](int32_t parent, int32_t child) { host->removeChild(parent, child); };
    callbacks.destroyNode = [](int32_t id) { host->destroyNode(id); };
    callbacks.setRoot = [](int32_t id) { host->setRoot(id); };
    callbacks.clear = [] { host->clear(); };
    callbacks.darkMode = [] { return int32_t(dark()); };
    callbacks.systemColors = [](uint32_t *colors) {
        if (!host->window) {
            return int32_t(0);
        }
        const auto material = [](const char *name) { return host->colour(name).rgba(); };
        colors[UI_COLOR_ACCENT] = material("Material.accentColor");
        colors[UI_COLOR_TEXT_ON_ACCENT] = material("Material.primaryHighlightedTextColor");
        colors[UI_COLOR_ACCENT_SOFT] = material("softAccent");
        colors[UI_COLOR_TEXT_ON_ACCENT_SOFT] = material("Material.foreground");
        colors[UI_COLOR_BACKGROUND] = material("Material.backgroundColor");
        colors[UI_COLOR_SURFACE] = material("Material.dialogColor");
        colors[UI_COLOR_TEXT] = material("Material.foreground");
        colors[UI_COLOR_SECONDARY_TEXT] = material("Material.secondaryTextColor");
        colors[UI_COLOR_SEPARATOR] = material("Material.dividerColor");
        colors[UI_COLOR_ERROR] = material("errorColor");
        return int32_t(1);
    };
    // A 12-hour clock's format says where AM or PM goes.
    callbacks.clock24 = [] {
        return int32_t(!QLocale::system().timeFormat(QLocale::ShortFormat).contains(QLatin1Char('a'), Qt::CaseInsensitive));
    };
    callbacks.copyText = [](const char *text) {
        QGuiApplication::clipboard()->setText(QString::fromUtf8(text));
        // As Android's system says so, and desktops don't.
        host->toast(QStringLiteral("Copied"));
    };
    callbacks.openUri = [](const char *uri) {
        if (!QDesktopServices::openUrl(QUrl(QString::fromUtf8(uri)))) {
            host->toast(QStringLiteral("No app opens this link"));
        }
    };
    callbacks.openFile = [](const char *path, const char *) {
        if (!QDesktopServices::openUrl(QUrl::fromLocalFile(QString::fromUtf8(path)))) {
            host->toast(QStringLiteral("No app opens this file"));
        }
    };
    callbacks.pickFile = [](const char *purpose, const char *mimeType) { pickFiles(purpose, QString::fromUtf8(mimeType), false); };
    callbacks.pickFiles = [](const char *purpose, const char *mimeType) { pickFiles(purpose, QString::fromUtf8(mimeType), true); };
    callbacks.capturePicture = [](const char *purpose) { capturePicture(purpose); };
    callbacks.pickPicture = [](const int32_t *sides, int32_t count, int32_t limit) {
        pickPicture(std::vector<int>(sides, sides + count), limit);
    };
    callbacks.saveFile = [](const char *path, const char *name, const char *) {
        saveFile(QString::fromUtf8(path), QString::fromUtf8(name));
    };
    callbacks.imageSize = [](const char *path, int32_t *width, int32_t *height) {
        int w = 0, h = 0;
        if (!imageSize(QString::fromUtf8(path), &w, &h)) {
            return int32_t(0);
        }
        *width = w;
        *height = h;
        return int32_t(1);
    };
    return &callbacks;
}

void hatter_qt_redraw(void *)
{
    if (!host->redrawing.exchange(true)) {
        QMetaObject::invokeMethod(
            qApp,
            [] {
                host->redrawing = false;
                host->app.render(host->app.ctx);
            },
            Qt::QueuedConnection);
    }
}

void hatter_qt_animation_start(void *ctx)
{
    host->animating = ctx;
    if (!host->frames) {
        host->frames = new QTimer(qApp);
        host->frames->setTimerType(Qt::PreciseTimer);
        QObject::connect(host->frames, &QTimer::timeout, qApp, [] {
            const std::chrono::duration<double, std::milli> now = std::chrono::steady_clock::now().time_since_epoch();
            host->app.frame(host->animating, now.count());
        });
    }
    if (!host->frames->isActive()) {
        const QScreen *screen = host->window ? host->window->screen() : QGuiApplication::primaryScreen();
        // As often as the screen shows a frame, or at 60 Hz if it can't say.
        const qreal rate = screen && screen->refreshRate() > 0 ? screen->refreshRate() : 60;
        host->frames->start(qRound(1000 / rate));
    }
}

void hatter_qt_animation_stop(void)
{
    if (host->frames) {
        host->frames->stop();
    }
}

int hatter_qt_run(const HatterQtApp *app)
{
    if (!host->open(*app)) {
        return 1;
    }
    const int status = QGuiApplication::exec();
    host->closed();
    return status;
}

} // extern "C"
