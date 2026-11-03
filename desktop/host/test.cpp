// The host's tests, on Qt's offscreen platform: what the user would see or
// lose, through Hatter's bridge calls where they reach it.

#include <QBuffer>
#include <QDir>
#include <QElapsedTimer>
#include <QFile>
#include <QFileInfo>
#include <QGuiApplication>
#include <QImage>
#include <QImageWriter>
#include <QMouseEvent>
#include <QPalette>
#include <QPair>
#include <QAccessible>
#include <QQmlProperty>
#include <QQmlContext>
#include <QQuickItem>
#include <QQuickWindow>
#include <QScreen>
#include <QStandardPaths>
#include <QTemporaryDir>
#include <QThread>

#include <atomic>
#include <cmath>
#include <cstdlib>
#include <cstdio>
#include <cstring>
#include <vector>

#include "host.h"
#include "node.h"
#include "platform.h"
#ifdef Q_OS_WIN
#include "toasts_win.h"
#define NOMINMAX
#define WIN32_LEAN_AND_MEAN
#include <windows.h>
#endif

namespace {

int failures = 0;

void check(bool ok, const char *what)
{
    std::printf("%s %s\n", ok ? "ok  " : "FAIL", what);
    failures += ok ? 0 : 1;
}

// Waits for Qt's events until done, or a few seconds.
bool waitFor(const std::function<bool()> &done)
{
    QElapsedTimer timer;
    timer.start();
    while (!done() && timer.elapsed() < 5000) {
        QCoreApplication::processEvents(QEventLoop::AllEvents, 50);
    }
    return done();
}

QQuickItem *contentOf(int id)
{
    return host->nodes.at(id)->content;
}

// A node of a kind showing some text, as wide as Qt Quick draws it. A text
// input is the one of many lines, as wide as its text (one line isn't).
double textWidth(int type, const QByteArray &text)
{
    UIBridgeCallbacks *ui = hatter_qt_ui();
    const int id = ui->createNode(type);
    if (type == UI_NODE_TEXT_INPUT) {
        ui->setNumProp(id, UI_PROP_INPUT_TYPE, 2);
    }
    ui->setStrProp(id, UI_PROP_TEXT, text.constData());
    return contentOf(id)->implicitWidth();
}

// The item of that name under an item, where a Repeater puts what it makes.
QQuickItem *named(QQuickItem *item, const QString &name)
{
    if (!item || item->objectName() == name) {
        return item;
    }
    for (QQuickItem *child : item->childItems()) {
        if (QQuickItem *found = named(child, name)) {
            return found;
        }
    }
    return nullptr;
}

// Markup in a peer's text is shown as it is, as on Android: its tags add
// to its width.
void plainText()
{
    // Wider than a field is at least, whatever the font.
    const char *name = "a name long enough to be wider than an empty field";
    for (int type : {UI_NODE_TEXT, UI_NODE_BUTTON, UI_NODE_TEXT_INPUT}) {
        const double marked = textWidth(type, QByteArray("<b>").append(name).append("</b>")), plain = textWidth(type, name);
        check(marked - plain > 20,
              qPrintable(QStringLiteral("markup in a node's text shows as text (%1 against %2)").arg(marked).arg(plain)));
    }
    auto width = [](const char *kind, const char *property, const char *text, const char *part) {
        QObject *popup = host->create(kind, {{QStringLiteral("parent"),
                                              QVariant::fromValue(host->window->contentItem())}});
        const QString value = QString::fromUtf8(text);
        popup->setProperty(property, property == QLatin1String("items") ? QVariant(QStringList{value}) : value);
        QCoreApplication::processEvents();
        auto *item = qobject_cast<QQuickItem *>(popup->property(part).value<QObject *>());
        if (!item) {
            item = named(popup->property("contentItem").value<QQuickItem *>(), QString::fromLatin1(part));
        }
        const double width = item ? item->implicitWidth() : 0;
        delete popup;
        return width;
    };
    check(width("Dialog", "title", "<b>name</b>", "header") - width("Dialog", "title", "name", "header") > 20,
          "markup in a dialog's title shows as text");
    check(width("Dialog", "message", "<b>name</b>", "message") - width("Dialog", "message", "name", "message") > 20,
          "markup in a dialog's message shows as text");
    check(width("Sheet", "title", "<b>name</b>", "header") - width("Sheet", "title", "name", "header") > 20,
          "markup in a sheet's title shows as text");
    check(width("Sheet", "items", "<b>name</b>", "item") - width("Sheet", "items", "name", "item") > 20,
          "markup in a sheet's choices shows as text");
}

// Notification servers show markup in bodies, so a peer's text goes
// escaped.
void notificationText()
{
    check(notificationBody(QStringLiteral("<b>a</b> & b")) == QStringLiteral("&lt;b&gt;a&lt;/b&gt; &amp; b"),
          "a notification's body is escaped");
}

QByteArray contents(const QString &path)
{
    QFile file(path);
    return file.open(QIODevice::ReadOnly) ? file.readAll() : QByteArray("(none)");
}

void write(const QString &path, const QByteArray &bytes)
{
    QFile file(path);
    if (file.open(QIODevice::WriteOnly)) {
        file.write(bytes);
    }
}

// Saving over a file the user chose keeps it until the new one is whole.
void saving(const QTemporaryDir &dir)
{
    const QString target = dir.filePath(QStringLiteral("saved")), source = dir.filePath(QStringLiteral("new"));
    write(target, "old");
    check(!replaceWith(dir.filePath(QStringLiteral("missing")), target) && contents(target) == "old",
          "a save that can't be made leaves the file it would replace");
    write(source, "new");
    const auto owner = QFileDevice::ReadOwner | QFileDevice::WriteOwner;
    QFile::setPermissions(source, owner);
    check(replaceWith(source, target) && contents(target) == "new", "a save replaces the file");
    // On Windows a file is as private as its folder, which Qt's permissions
    // don't show.
#ifndef Q_OS_WIN
    check((QFile::permissions(target) & ~(owner | QFileDevice::ReadUser | QFileDevice::WriteUser)) == 0,
          "a saved file is as private as the app's");
#endif
}

// Picked files are copied without holding up the window, then handed to
// the app on its thread.
void picking(const QTemporaryDir &dir)
{
    const QString picked = dir.filePath(QStringLiteral("picked file.txt"));
    write(picked, "picked");
    bool called = false, onGuiThread = false;
    QString copy;
    copyPicked({picked}, [&](const QString &path, const QString &name, qint64 size) {
        called = true;
        onGuiThread = QThread::currentThread() == qApp->thread();
        copy = path;
        std::ignore = name;
        std::ignore = size;
    });
    check(!called, "a picked file is copied after the call returns");
    // Nix's macOS builds have no home, where Qt keeps caches whatever $HOME
    // says.
    const QString cache = QStandardPaths::writableLocation(QStandardPaths::CacheLocation);
    if (!QDir().mkpath(cache)) {
        std::printf("skip the copy reaches the app: %s can't be made\n", qPrintable(cache));
        return;
    }
    QElapsedTimer waited;
    waited.start();
    const bool reached = waitFor([&] { return called; });
    // Report each condition: this check fails on Windows now and then.
    check(reached && onGuiThread && contents(copy) == "picked",
          qPrintable(QStringLiteral("the copy reaches the app on its thread (%1 after %2 ms, %3 thread, copy %4: %5)")
                         .arg(reached ? QStringLiteral("called") : QStringLiteral("not called"))
                         .arg(waited.elapsed())
                         .arg(onGuiThread ? QStringLiteral("GUI") : QStringLiteral("another"))
                         .arg(copy.isEmpty() ? QStringLiteral("none") : copy)
                         .arg(QString::fromUtf8(contents(copy)))));
}

// The database key is made once, only the user can read it, and once
// kept it's the one used.
void databaseKey()
{
    // Nix's macOS builds have no home, where Qt keeps the app's data.
    const QString dir = QString::fromUtf8(hatter_qt_files_dir());
    if (!QFileInfo(dir).isDir()) {
        std::printf("skip the database key: %s can't be made\n", qPrintable(dir));
        return;
    }
    const QString path = dir + QStringLiteral("/database.key");
    QFile::remove(path);
    uint8_t first[32] = {}, again[32] = {};
    check(hatter_qt_database_key(first) && hatter_qt_database_key(again) && memcmp(first, again, 32) == 0
              && contents(path).size() == 32,
          "the database key is made once");
    // On Windows it's as private as the user's folder it's in.
#ifndef Q_OS_WIN
    check((QFile::permissions(path) & ~(QFileDevice::ReadOwner | QFileDevice::WriteOwner | QFileDevice::ReadUser
                                        | QFileDevice::WriteUser)) == 0,
          "only the user can read the database key");
#endif
    const QByteArray other(32, 'k');
    QFile::remove(path);
    write(path, other);
    check(hatter_qt_database_key(again) && QByteArray(reinterpret_cast<const char *>(again), 32) == other,
          "a kept database key is used, not made again");
}

#ifdef Q_OS_WIN
// Windows takes a toast from the host, and takes it away again. Where the
// app may not show them, all the rest is still done.
void toasts()
{
    const std::wstring id = L"Hatter.hatter-qt-host-test";
    Toasts toasts(id, L"Hatter's host test");
    const std::string stopped =
        toasts.show(L"test",
                    L"<toast><visual><binding template=\"ToastGeneric\"><text>Test</text><text>a toast</text>"
                    L"</binding></visual></toast>",
                    [] {});
    if (stopped.rfind(Toasts::notAllowed(), 0) == 0) {
        std::printf("skip Windows shows a toast: %s\n", stopped.c_str());
    } else {
        check(stopped.empty(), ("Windows shows a toast" + (stopped.empty() ? "" : ": " + stopped)).c_str());
    }
    toasts.remove(L"test");
    // Not left registered for the user.
    RegDeleteKeyW(HKEY_CURRENT_USER, (L"Software\\Classes\\AppUserModelId\\" + id).c_str());
}
#endif

int screenLongest()
{
    const QScreen *screen = QGuiApplication::primaryScreen();
    return int(std::max(screen->size().width(), screen->size().height()) * screen->devicePixelRatio());
}

// Pictures are decoded at most as big as the screen, as on Android, and
// turned as their camera says.
void pictures(const QTemporaryDir &dir)
{
    UIBridgeCallbacks *ui = hatter_qt_ui();
    const int longest = screenLongest();
    QImage wide(longest * 3, 10, QImage::Format_RGB32);
    wide.fill(Qt::red);
    const QString file = dir.filePath(QStringLiteral("wide.png"));
    wide.save(file);
    int id = ui->createNode(UI_NODE_IMAGE);
    ui->setStrProp(id, UI_PROP_IMAGE_FILE, file.toUtf8().constData());
    check(contentOf(id)->implicitWidth() <= longest, "a picture file is decoded at most as wide as the screen");

    QByteArray png;
    QBuffer buffer(&png);
    buffer.open(QIODevice::WriteOnly);
    wide.save(&buffer, "PNG");
    id = ui->createNode(UI_NODE_IMAGE);
    ui->setImageData(id, reinterpret_cast<const uint8_t *>(png.constData()), int(png.size()));
    const QImage shown = qobject_cast<RoundedImage *>(contentOf(id))->image();
    check(!shown.isNull() && shown.width() <= longest, "picture bytes are decoded at most as wide as the screen");

    // Bounded by its longest side as it shows, turned.
    const QString big = dir.filePath(QStringLiteral("big turned.jpg"));
    QImageWriter bigWriter(big);
    bigWriter.setTransformation(QImageIOHandler::TransformationRotate90);
    bigWriter.write(wide);
    id = ui->createNode(UI_NODE_IMAGE);
    ui->setStrProp(id, UI_PROP_IMAGE_FILE, big.toUtf8().constData());
    check(contentOf(id)->implicitHeight() <= longest && contentOf(id)->implicitWidth() < contentOf(id)->implicitHeight(),
          "a turned photo is decoded at most as tall as the screen");

    QImage tall(40, 10, QImage::Format_RGB32);
    tall.fill(Qt::blue);
    const QString turned = dir.filePath(QStringLiteral("turned.jpg"));
    QImageWriter writer(turned);
    writer.setTransformation(QImageIOHandler::TransformationRotate90);
    writer.write(tall);
    id = ui->createNode(UI_NODE_IMAGE);
    ui->setStrProp(id, UI_PROP_IMAGE_FILE, turned.toUtf8().constData());
    check(contentOf(id)->implicitWidth() == 10 && contentOf(id)->implicitHeight() == 40,
          "a photo is shown turned as its camera says");

    // Shown with round corners, also where the window is drawn without GL:
    // the centre is red, and the clipped corners show the white backdrop.
    QImage square(40, 40, QImage::Format_RGB32);
    square.fill(Qt::red);
    png.clear();
    buffer.seek(0);
    square.save(&buffer, "PNG");
    const int box = ui->createNode(UI_NODE_COLUMN);
    ui->setStrProp(box, UI_PROP_BG_COLOR, "#ffffff");
    id = ui->createNode(UI_NODE_IMAGE);
    ui->setImageData(id, reinterpret_cast<const uint8_t *>(png.constData()), int(png.size()));
    ui->setNumProp(id, UI_PROP_WIDTH, 40);
    ui->setNumProp(id, UI_PROP_HEIGHT, 40);
    ui->setNumProp(id, UI_PROP_CORNER_RADIUS, 12);
    ui->addChild(box, id);
    ui->setRoot(box);
    check(waitFor([&] {
              const QImage drawn = host->window->grabWindow();
              const QPointF at = contentOf(id)->mapToScene(QPointF(0, 0));
              const int x = int(std::round(at.x()));
              const int y = int(std::round(at.y()));
              return drawn.pixelColor(x + 20, y + 20) == QColor(Qt::red)
                  && drawn.pixelColor(x + 1, y + 1) == QColor(Qt::white);
          }),
          "a rounded square picture clips its corners");

    // Per-corner rounding: top-left clipped, bottom-right stays square.
    ui->setNumProp(id, UI_PROP_CORNER_RADIUS, 0);
    ui->setNumProp(id, UI_PROP_CORNER_TOP_LEFT, 14);
    check(waitFor([&] {
              const QImage drawn = host->window->grabWindow();
              const QPointF at = contentOf(id)->mapToScene(QPointF(0, 0));
              const int x = int(std::round(at.x()));
              const int y = int(std::round(at.y()));
              return drawn.pixelColor(x + 20, y + 20) == QColor(Qt::red)
                  && drawn.pixelColor(x + 1, y + 1) == QColor(Qt::white)
                  && drawn.pixelColor(x + 38, y + 38) == QColor(Qt::red);
          }),
          "a picture clips individual corners");

    // A rounded square background node clips its corners too.
    const int card = ui->createNode(UI_NODE_COLUMN);
    ui->setStrProp(card, UI_PROP_BG_COLOR, "#0000ff");
    ui->setNumProp(card, UI_PROP_WIDTH, 40);
    ui->setNumProp(card, UI_PROP_HEIGHT, 40);
    ui->setNumProp(card, UI_PROP_CORNER_RADIUS, 12);
    ui->addChild(box, card);
    check(waitFor([&] {
              const QImage drawn = host->window->grabWindow();
              const QPointF at = host->nodes.at(card)->mapToScene(QPointF(0, 0));
              const int x = int(std::round(at.x()));
              const int y = int(std::round(at.y()));
              return drawn.pixelColor(x + 20, y + 20) == QColor(Qt::blue)
                  && drawn.pixelColor(x + 1, y + 1) == QColor(Qt::white);
          }),
          "a rounded square background clips its corners");
}

// Copying says so, as Android's system does: the desktop's doesn't.
void copying()
{
    hatter_qt_ui()->copyText("669A6A99");
    const QObject *note = host->window->findChild<QObject *>(QStringLiteral("note"));
    check(note && note->property("visible").toBool() && note->property("text").toString() == QLatin1String("Copied"),
          "copying says so");
}

// Within a step or two of each other, as Qt Quick's blending may draw a
// colour: what isn't the background there is the dimmed window, far off.
bool nearly(const QColor &drawn, const QColor &colour)
{
    return std::abs(drawn.red() - colour.red()) <= 2 && std::abs(drawn.green() - colour.green()) <= 2
        && std::abs(drawn.blue() - colour.blue()) <= 2;
}

// Whether a popup's background shows near its right edge, part of the way
// down it, and what shows there against what should.
QPair<bool, QString> backgroundShows(QObject *popup, double down)
{
    auto *background = popup->property("background").value<QQuickItem *>();
    const QColor colour =
        QQmlProperty::read(popup, QStringLiteral("Material.dialogColor"), qmlContext(popup)).value<QColor>();
    QColor seen;
    const bool shows = background && waitFor([&] {
        const QPointF at = background->mapToScene({background->width() - 10, background->height() * down});
        seen = host->window->grabWindow().pixelColor(at.toPoint());
        return nearly(seen, colour);
    });
    return {shows, QStringLiteral(" (%1 against %2)").arg(seen.name(QColor::HexArgb), colour.name(QColor::HexArgb))};
}

// Material draws these backgrounds with shadows, which need GL: also
// without it they show where they are.
void backgrounds()
{
    const QVariantMap inWindow{{QStringLiteral("parent"), QVariant::fromValue(host->window->contentItem())}};
    QObject *sheet = host->create("Sheet", inWindow);
    sheet->setProperty("items", QStringList{QStringLiteral("a"), QStringLiteral("b")});
    QMetaObject::invokeMethod(sheet, "open");
    const auto [sheetShows, sheetSeen] = backgroundShows(sheet, 0.8);
    check(sheetShows, qPrintable(QStringLiteral("a sheet's background shows behind its choices") + sheetSeen));
    // Hovering over a choice changes nothing outside it. Without GL, Qt
    // drew the Material ripple at the top of the window.
    QQuickItem *choice = named(sheet->property("contentItem").value<QQuickItem *>(), QStringLiteral("item"));
    choice->setProperty("hoverEnabled", true);
    const QPoint top(host->window->width() / 2, 2);
    const QColor before = host->window->grabWindow().pixelColor(top);
    const QPointF over = choice->mapToScene({choice->width() / 2, choice->height() / 2});
    QMouseEvent move(QEvent::MouseMove, over, host->window->mapToGlobal(over), Qt::NoButton, Qt::NoButton,
                     Qt::NoModifier);
    QCoreApplication::sendEvent(host->window, &move);
    QElapsedTimer settling;
    settling.start();
    QColor after = before;
    while (settling.elapsed() < 1000 && after == before) {
        QCoreApplication::processEvents(QEventLoop::AllEvents, 50);
        after = host->window->grabWindow().pixelColor(top);
    }
    check(choice->property("hovered").toBool() && after == before,
          qPrintable(QStringLiteral("a hovered choice's ripple stays in it (hovered %1, %2 against %3)")
                         .arg(choice->property("hovered").toBool())
                         .arg(after.name(QColor::HexArgb), before.name(QColor::HexArgb))));
    delete sheet;

    QObject *dialog = host->create("Dialog", inWindow);
    dialog->setProperty("message", QStringLiteral("m"));
    QMetaObject::invokeMethod(dialog, "open");
    const auto [dialogShows, dialogSeen] = backgroundShows(dialog, 0.5);
    check(dialogShows, qPrintable(QStringLiteral("a dialog's background shows behind its message") + dialogSeen));
    delete dialog;

    UIBridgeCallbacks *ui = hatter_qt_ui();
    const int id = ui->createNode(UI_NODE_BUTTON);
    ui->setStrProp(id, UI_PROP_BG_COLOR, "#FFFF0000");
    ui->setRoot(id);
    check(waitFor([] {
              const QImage drawn = host->window->grabWindow();
              return drawn.pixelColor(drawn.rect().center()) == QColor(Qt::red);
          }),
          "a button's background shows where it is");
    ui->setStrProp(id, UI_PROP_BG_COLOR, "");
    const int plain = ui->createNode(UI_NODE_BUTTON);
    const auto material = [](int node) {
        return QQmlProperty::read(contentOf(node), QStringLiteral("Material.background"), qmlContext(contentOf(node)))
            .value<QColor>();
    };
    check(material(id) == material(plain), "a button's own background comes back");
}

} // namespace

// A switch shows what the app says, and tells it only of the user's flips:
// else the app setting it would hear a flip.
int flips = 0;

void switches()
{
    auto *was = host->app.event;
    host->app.event = [](void *, int32_t callback) { flips += callback == 7; };
    UIBridgeCallbacks *ui = hatter_qt_ui();
    const int id = ui->createNode(UI_NODE_SWITCH);
    ui->setHandler(id, UI_EVENT_CLICK, 7);
    ui->setNumProp(id, UI_PROP_CHECKED, 1);
    check(contentOf(id)->property("checked").toBool() && flips == 0, "a switch shows what the app says, quietly");
    QMetaObject::invokeMethod(contentOf(id), "click");
    check(flips == 1, "a switch tells the app when the user flips it");
    host->app.event = was;
}

// Emphasis maps to Material: highlighted for the main action, flat for a
// label alone.
void emphasis()
{
    UIBridgeCallbacks *ui = hatter_qt_ui();
    const int id = ui->createNode(UI_NODE_BUTTON);
    const auto shows = [id](bool highlighted, bool flat) {
        return contentOf(id)->property("highlighted").toBool() == highlighted
            && contentOf(id)->property("flat").toBool() == flat;
    };
    ui->setNumProp(id, UI_PROP_EMPHASIS, UI_EMPHASIS_PRIMARY);
    check(shows(true, false), "a primary button is highlighted");
    ui->setNumProp(id, UI_PROP_EMPHASIS, UI_EMPHASIS_SECONDARY);
    check(shows(false, false), "a secondary button is a normal one");
    ui->setNumProp(id, UI_PROP_EMPHASIS, UI_EMPHASIS_PLAIN);
    check(shows(false, true), "a plain button is flat");
}

// Check a badge: a round pill for one digit, and 999+ for a large count.
void badges()
{
    UIBridgeCallbacks *ui = hatter_qt_ui();
    const int id = ui->createNode(UI_NODE_BADGE);
    ui->setNumProp(id, UI_PROP_COUNT, 3);
    QQuickItem *badge = contentOf(id);
    check(badge->property("text").toString() == QStringLiteral("3")
              && badge->implicitWidth() == badge->implicitHeight(),
          qPrintable(QStringLiteral("a badge with one digit is round (%1 by %2)")
                         .arg(badge->implicitWidth())
                         .arg(badge->implicitHeight())));
    ui->setNumProp(id, UI_PROP_COUNT, 1234);
    check(badge->property("text").toString().endsWith(QLatin1Char('+')), "a badge caps a large count");
    const QVariant loud = QQmlProperty::read(badge, QStringLiteral("background.color"));
    ui->setNumProp(id, UI_PROP_QUIET, 1);
    check(QQmlProperty::read(badge, QStringLiteral("background.color")) != loud, "a quiet badge is drawn differently");
}

// The app gets the window colours, and renders again for a new accent.
int renders = 0;

void systemColors()
{
    const auto accent = [] {
        uint32_t colors[UI_COLOR_COUNT];
        return hatter_qt_ui()->systemColors(colors) ? colors[UI_COLOR_ACCENT] : 0;
    };
    const QColor material =
        QQmlProperty::read(host->window, QStringLiteral("Material.accentColor"), qmlContext(host->window)).value<QColor>();
    check(accent() == material.rgba(), "the app's accent is the window's");

    auto *was = host->app.render;
    host->app.render = [](void *) { renders++; };
    host->watchStyle();
    const QPalette before = QGuiApplication::palette();
    QPalette green = before;
    green.setColor(QPalette::Accent, Qt::green);
    QGuiApplication::setPalette(green);
    check(waitFor([] { return renders > 0; }), "a new accent renders again");
    check(accent() == QColor(Qt::green).rgba(), "the app's accent is the new one");
    // Wait for the last render, while the test renderer is still there.
    renders = 0;
    QGuiApplication::setPalette(before);
    waitFor([] { return renders > 0; });
    host->app.render = was;
}

// Screen readers say a node's label, whether it has a control or not.
void labels()
{
    UIBridgeCallbacks *ui = hatter_qt_ui();
    const int image = ui->createNode(UI_NODE_IMAGE);
    const int column = ui->createNode(UI_NODE_COLUMN);
    ui->setStrProp(image, UI_PROP_LABEL, "Back");
    ui->setStrProp(column, UI_PROP_LABEL, "Menu");
    const auto said = [](QQuickItem *item) {
        return QQmlProperty::read(item, QStringLiteral("Accessible.name"), qmlContext(host->window)).toString();
    };
    check(said(contentOf(image)) == QStringLiteral("Back"), "an image says its label");
    check(said(host->nodes.at(column)) == QStringLiteral("Menu"), "a column says its label");
}

// What the app was told was tapped, in order.
std::vector<int> pressed;

// Screen readers see a node that takes taps as a button saying its label,
// and press it as a tap does.
void pressing()
{
    auto *was = host->app.event;
    host->app.event = [](void *, int32_t callback) { pressed.push_back(callback); };
    UIBridgeCallbacks *ui = hatter_qt_ui();
    const int id = ui->createNode(UI_NODE_IMAGE);
    ui->setStrProp(id, UI_PROP_LABEL, "Back");
    ui->setHandler(id, UI_EVENT_CLICK, 11);
    QAccessibleInterface *button = QAccessible::queryAccessibleInterface(host->nodes.at(id));
    check(button && button->role() == QAccessible::Button && button->text(QAccessible::Name) == QStringLiteral("Back"),
          "a node that takes taps is a button saying its label");
    QAccessibleActionInterface *actions = button ? button->actionInterface() : nullptr;
    if (actions) {
        actions->doAction(QAccessibleActionInterface::pressAction());
    }
    check(pressed == std::vector<int>{11}, "screen readers press it");
    host->app.event = was;
}

// The fake app's items by key, the text node each row shows its key in,
// and how many rows it was asked to fill.
std::vector<qint64> keys;
std::map<int, int> texts;
int binds = 0;

// Whether a row of the list shows the item, where the user sees it.
bool shows(int list, qint64 key)
{
    const QQuickItem *view = host->nodes.at(list);
    const QRectF seen = view->mapRectToScene(view->boundingRect());
    for (const auto &[row, id] : texts) {
        const QQuickItem *text = host->nodes.at(id);
        if (contentOf(id)->property("text").toString() == QString::number(key) && text->isVisible()
            && seen.intersects(text->mapRectToScene(text->boundingRect()))) {
            return true;
        }
    }
    return false;
}

// A long lazy list makes rows only for the items that show, as Android's:
// else a long chat takes the time and memory of all of them to open, and
// to render again.
void lists()
{
    host->app.key = [](void *, int32_t, int32_t position) -> int64_t { return keys.at(position); };
    host->app.bind = [](void *, int32_t, int32_t row, int32_t position) -> int32_t {
        UIBridgeCallbacks *ui = hatter_qt_ui();
        ++binds;
        if (row == 0) {
            row = ui->createNode(UI_NODE_COLUMN);
            texts[row] = ui->createNode(UI_NODE_TEXT);
            ui->addChild(row, texts[row]);
        }
        ui->setStrProp(texts[row], UI_PROP_TEXT, QByteArray::number(keys.at(position)).constData());
        return row;
    };
    for (qint64 key = 0; key < 10000; ++key) {
        keys.push_back(key);
    }
    UIBridgeCallbacks *ui = hatter_qt_ui();
    const int list = ui->createNode(UI_NODE_LAZY_COLUMN);
    ui->setNumProp(list, UI_PROP_KEEP_AT_END, 1);
    ui->setNumProp(list, UI_PROP_ITEM_COUNT, double(keys.size()));
    ui->setRoot(list);
    check(waitFor([list] { return shows(list, 9999); }) && binds < 100,
          "a long list kept at its end shows its last item, with rows for few");
    binds = 0;
    keys.push_back(10000);
    ui->setNumProp(list, UI_PROP_ITEM_COUNT, double(keys.size()));
    check(waitFor([list] { return shows(list, 10000); }) && binds < 100,
          "an item added shows at its end, again with rows for few");
}

// The other side's video shows in the image nodes showing its stream.
void callVideo()
{
    UIBridgeCallbacks *ui = hatter_qt_ui();
    const int id = ui->createNode(UI_NODE_IMAGE);
    ui->setStrProp(id, UI_PROP_IMAGE_STREAM, "far");
    ui->setRoot(id);
    // Red, in BT.601's Y, U and V.
    const int width = 64, height = 48, pixels = width * height;
    std::vector<uint8_t> frame(pixels * 3 / 2, 81);
    std::fill(frame.begin() + pixels, frame.begin() + pixels * 5 / 4, 90);
    std::fill(frame.begin() + pixels * 5 / 4, frame.end(), 240);
    hatter_qt_call_video_show("far", width, height, frame.data(), int(frame.size()));
    check(waitFor([] {
              const QImage drawn = host->window->grabWindow();
              const QColor middle = drawn.pixelColor(drawn.rect().center());
              return middle.red() > 200 && middle.green() < 40 && middle.blue() < 40;
          }),
          "a call's video shows where its stream is");
}

// The camera opens over the window for a picture, and closing it hands
// the app nothing.
bool capturedAny = false;

void capturing()
{
    host->app.picked = [](void *, const char *, const char *, int64_t) { capturedAny = true; };
    hatter_qt_ui()->capturePicture();
    check(waitFor([] { return host->popups == 1; }), "the camera opens for a picture");
    QObject *camera = host->window->findChild<QObject *>(QStringLiteral("camera"));
    check(camera && QMetaObject::invokeMethod(camera, "close") && waitFor([] { return host->popups == 0; })
              && !capturedAny,
          "the camera closed hands on no picture");
}

// What the microphone gave a call: frames, their sizes, how loud, and any
// after the call stopped.
std::atomic<int> heard{0}, wrongSize{0}, loudest{0}, late{0};
std::atomic<bool> stopped{false};

// A call's audio played is heard back, in frames of the call's size. The
// tests' audio server records what it plays.
void callAudio()
{
    const int rate = 48000, frame = 960;
    hatter_qt_call_audio_start(rate, frame, 0, [](const int16_t *samples, int count) {
        late += stopped ? 1 : 0;
        heard += 1;
        wrongSize += count == 960 ? 0 : 1;
        for (int i = 0; i < count; ++i) {
            loudest = std::max(loudest.load(), std::abs(int(samples[i])));
        }
    }, nullptr);
    std::vector<int16_t> tone(frame);
    for (int i = 0; i < frame; ++i) {
        tone[i] = int16_t(8000 * std::sin(2 * M_PI * 400 * i / rate));
    }
    // Played until it's heard a while, as the audio server may be slow to
    // start.
    QElapsedTimer timer;
    timer.start();
    while ((heard < 50 || loudest <= 4000) && timer.elapsed() < 10000) {
        if (hatter_qt_call_audio_play(rate, 1, tone.data(), frame) < 100) {
            continue;
        }
        QThread::msleep(20);
    }
    hatter_qt_call_audio_stop();
    stopped = true;
    QThread::msleep(200);
    check(heard >= 50 && wrongSize == 0, "a call's microphone comes in frames of the call's size");
    check(loudest > 4000, "what a call plays is heard");
    check(late == 0, "no frame comes once a call's audio stops");
}

std::vector<double> frames;

// An animation's frames come one after another as the screen shows them,
// not all at once, and none once the app stops it in one.
void animation()
{
    host->app.frame = [](void *, double timestampMs) {
        frames.push_back(timestampMs);
        if (frames.size() == 3) {
            hatter_qt_animation_stop();
        }
    };
    hatter_qt_animation_start(nullptr);
    check(frames.empty(), "an animation's frames come after it starts");
    check(waitFor([] { return frames.size() >= 3; }) && frames[0] < frames[1] && frames[1] < frames[2],
          "its frames come one after another");
    QElapsedTimer timer;
    timer.start();
    while (timer.elapsed() < 200) {
        QCoreApplication::processEvents(QEventLoop::AllEvents, 50);
    }
    check(frames.size() == 3, "no frames come once it stops");
}

// The window draws, also on a system with no GL driver for Qt to find.
void drawn()
{
    bool swapped = false;
    const QMetaObject::Connection drawing =
        QObject::connect(host->window, &QQuickWindow::frameSwapped, host->window, [&swapped] { swapped = true; });
    host->window->update();
    check(waitFor([&swapped] { return swapped; }), "the window draws");
    QObject::disconnect(drawing);
    // Here by the CPU where the tests have no GL driver, as in Nix's Linux
    // builds; on macOS and Windows by the system's own.
    const QByteArray graphics = hatter_qt_device().graphics;
    check(qEnvironmentVariableIsSet("HATTER_TEST_NO_GL") ? graphics == "software" : !graphics.isEmpty(),
          "the device says what draws the window");
}

int main(int argc, char *argv[])
{
    // The app's folders in test ones, not the user's.
    QStandardPaths::setTestModeEnabled(true);
    hatter_qt_init(&argc, argv);
    host->window = qobject_cast<QQuickWindow *>(host->create("Window"));
    drawn();
    QTemporaryDir dir;
    plainText();
    notificationText();
    saving(dir);
    databaseKey();
#ifdef Q_OS_WIN
    toasts();
#endif
    picking(dir);
    pictures(dir);
    backgrounds();
    copying();
    lists();
    switches();
    emphasis();
    badges();
    systemColors();
    labels();
    pressing();
    callVideo();
    capturing();
    // Only with an audio server that records what it plays, as the tests'.
    if (qEnvironmentVariableIsSet("HATTER_TEST_AUDIO")) {
        callAudio();
    }
    animation();
    std::printf("%d failed\n", failures);
    return failures == 0 ? 0 : 1;
}
