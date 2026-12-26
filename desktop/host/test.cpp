// The host's tests, on Qt's offscreen platform: what the user would see or
// lose, through Hatter's bridge calls where they reach it.

#include <QBuffer>
#ifdef Q_OS_LINUX
#include <QDBusConnection>
#include <QDBusMessage>
#include <QDBusVirtualObject>
#endif
#include <QDir>
#include <QElapsedTimer>
#include <QFile>
#include <QFileInfo>
#include <QGuiApplication>
#include <QImage>
#include <QImageWriter>
#include <QJsonArray>
#include <QJsonDocument>
#include <QJsonObject>
#include <QMap>
#include <QMouseEvent>
#include <QPalette>
#include <QPair>
#include <QAccessible>
#include <QQmlProperty>
#include <QQmlContext>
#include <QQmlEngine>
#include <QQuickItem>
#include <QQuickWindow>
#include <QScreen>
#include <QStandardPaths>
#include <QTcpServer>
#include <QTcpSocket>
#include <QTemporaryDir>
#include <QTest>
#include <QThread>

#include <algorithm>
#include <atomic>
#include <cmath>
#include <cstdlib>
#include <cstdio>
#include <cstring>
#include <vector>

#include "BottomSheetBridge.h"
#include "DialogBridge.h"
#include "HttpBridge.h"
#include "NotificationBridge.h"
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
bool waitFor(const std::function<bool()> &done, int most = 5000)
{
    QElapsedTimer timer;
    timer.start();
    while (!done() && timer.elapsed() < most) {
        QCoreApplication::processEvents(QEventLoop::AllEvents, 50);
    }
    return done();
}

QStringList told;

// Create an app that remembers all events.
HatterQtApp notingApp()
{
    HatterQtApp app{};
    app.render = [](void *) {};
    app.event = [](void *, int32_t callback) { told << QStringLiteral("event %1").arg(callback); };
    app.text = [](void *, int32_t callback, const char *text) {
        told << QStringLiteral("text %1 %2").arg(callback).arg(QString::fromUtf8(text));
    };
    app.scroll = [](void *, int32_t callback, int32_t position) {
        told << QStringLiteral("scroll %1 %2").arg(callback).arg(position);
    };
    app.lifecycle = [](void *, int32_t event) { told << QStringLiteral("lifecycle %1").arg(event); };
    app.notified = [](void *, const char *key) { told << QStringLiteral("opened %1").arg(QLatin1String(key)); };
    app.dialog = [](void *, int32_t request, int32_t action) {
        told << QStringLiteral("dialog %1 %2").arg(request).arg(action);
    };
    app.sheet = [](void *, int32_t request, int32_t action) {
        told << QStringLiteral("sheet %1 %2").arg(request).arg(action);
    };
    return app;
}

// Run a function and check that the app gets exactly these events.
void hears(const char *what, const QStringList &wanted, const std::function<void()> &done)
{
    told.clear();
    done();
    waitFor([&wanted] { return told.size() >= wanted.size(); });
    QTest::qWait(50);
    check(told == wanted, qPrintable(QStringLiteral("%1 (it's told: %2)").arg(QLatin1String(what), told.join(QLatin1String(", ")))));
}

QQuickItem *contentOf(int id)
{
    return host->nodes.value(id)->content;
}

int tree(int type, const std::vector<std::pair<int, double>> &props = {}, const std::vector<int> &kids = {})
{
    UIBridgeCallbacks *ui = hatter_qt_ui();
    const int id = ui->createNode(type);
    for (const auto &[prop, value] : props) {
        ui->setNumProp(id, prop, value);
    }
    int index = 0;
    for (int kid : kids) {
        ui->addChild(id, kid, index++);
    }
    return id;
}

// A node of a kind showing some text, as wide as Qt Quick draws it. A text
// input is the one of many lines, as wide as its text (one line isn't).
double textWidth(int type, const QByteArray &text)
{
    UIBridgeCallbacks *ui = hatter_qt_ui();
    const int id = ui->createNode(type);
    if (type == UI_NODE_TEXT_INPUT) {
        ui->setNumProp(id, UI_PROP_INPUT_TYPE, UI_INPUT_MULTILINE);
    }
    ui->setStrProp(id, UI_PROP_TEXT, text.constData());
    return contentOf(id)->implicitWidth();
}

// Get the first item inside another item that matches.
QQuickItem *find(QQuickItem *item, const std::function<bool(const QQuickItem *)> &matches)
{
    for (QQuickItem *child : item->childItems()) {
        QQuickItem *found = matches(child) ? child : find(child, matches);
        if (found) {
            return found;
        }
    }
    return nullptr;
}

// The item of that name under an item, where a Repeater puts what it makes.
QQuickItem *named(QQuickItem *item, const QString &name)
{
    return find(item, [&name](const QQuickItem *child) { return child->objectName() == name; });
}

// Get the first item of a class inside another item.
QQuickItem *inside(QQuickItem *item, const char *name)
{
    return find(item, [name](const QQuickItem *child) { return child->inherits(name); });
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

#ifdef Q_OS_LINUX
// A fake notification server. It remembers the text of every visible
// notification.
class Notifier : public QDBusVirtualObject {
public:
    QMap<uint, QString> shown;
    int calls = 0;

    QString introspect(const QString &) const override { return {}; }
    bool handleMessage(const QDBusMessage &message, const QDBusConnection &bus) override
    {
        const QVariantList given = message.arguments();
        ++calls;
        if (message.member() == QLatin1String("CloseNotification")) {
            shown.remove(given.at(0).toUInt());
            return bus.send(message.createReply());
        }
        const uint replaced = given.at(1).toUInt(), id = replaced ? replaced : ++last;
        shown[id] = given.at(4).toString();
        return bus.send(message.createReply(id));
    }

private:
    uint last = 0;
};

// Send several notifications without waiting for the server. We need the ID
// from each reply for the next call.
void notifications()
{
    const QString name = QStringLiteral("org.freedesktop.Notifications");
    const QString path = QStringLiteral("/org/freedesktop/Notifications");
    Notifier server;
    QDBusConnection bus = QDBusConnection::connectToBus(QDBusConnection::SessionBus, QStringLiteral("server"));
    check(bus.registerVirtualObject(path, &server) && bus.registerService(name), "the tests show notifications");
    const auto show = [](const char *key, const char *text) {
        hatter_qt_notifications()->show(key, "", "", "Title", text, NOTIFICATION_MESSAGE, 1);
    };
    show("a", "one");
    show("a", "<b>two</b> & more");
    show("b", "three");
    hatter_qt_notifications()->cancel("b");
    waitFor([&server] { return server.calls == 4; });
    check(server.shown == QMap<uint, QString>{{1, QStringLiteral("&lt;b&gt;two&lt;/b&gt; &amp; more")}},
          "a key has one notification until it's cancelled, and no markup");
    hears("a clicked notification opens the app", {"opened a"}, [&] {
        bus.send(QDBusMessage::createSignal(path, name, QStringLiteral("ActionInvoked")) << 1u << QStringLiteral("default"));
    });
}
#endif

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
    copyPicked({dir.filePath(QStringLiteral("missing"))}, [](const QString &, const QString &, qint64) {});
    const QObject *note = host->window->findChild<QObject *>(QStringLiteral("note"));
    check(note && waitFor([&] { return note->property("text").toString() == QLatin1String("Couldn't open the file"); }),
          "the user hears that we can't open a picked file");
    // Nix's macOS builds have no home, where Qt keeps caches whatever $HOME
    // says.
    const QString cache = QStandardPaths::writableLocation(QStandardPaths::CacheLocation);
    if (!QDir().mkpath(cache)) {
        std::printf("skip the copies reach the app: %s can't be made\n", qPrintable(cache));
        return;
    }
    // The first copies make the folder, all at the same time.
    QDir(cache + QStringLiteral("/picked")).removeRecursively();
    const QString picked = dir.filePath(QStringLiteral("picked file.txt"));
    write(picked, "picked");
    int arrived = 0;
    bool right = true;
    for (int i = 0; i < 8; ++i) {
        copyPicked({picked}, [&](const QString &copy, const QString &, qint64) {
            ++arrived;
            right = right && QThread::currentThread() == qApp->thread() && contents(copy) == "picked";
        });
    }
    check(arrived == 0, "picked files are copied after the call returns");
    // We must not return before the last one, because it still uses our variables.
    const bool all = waitFor([&] { return arrived == 8; }, 60000);
    check(all && right, qPrintable(QStringLiteral("the copies reach the app on its thread (%1 of 8)").arg(arrived)));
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
    // Qt doesn't read permissions on Windows by default.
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
                    true, [] {});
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

    const QString icon = dir.filePath(QStringLiteral("dot.xml"));
    write(icon, R"(<vector xmlns:android="http://schemas.android.com/apk/res/android" android:tint="#fff"
        android:width="24dp" android:height="24dp" android:viewportWidth="1" android:viewportHeight="1">
        <path android:fillColor="#fff" android:pathData="M0,0h1v1h-1z"/></vector>)");
    hatter_qt_set_resources(dir.path().toUtf8().constData());
    id = ui->createNode(UI_NODE_IMAGE);
    ui->setStrProp(id, UI_PROP_IMAGE_RESOURCE, "dot");
    const auto middle = [&id] {
        const QImage image = qobject_cast<RoundedImage *>(contentOf(id))->image();
        return image.pixelColor(image.rect().center());
    };
    const QColor usual = middle();
    ui->setStrProp(id, UI_PROP_COLOR, "#ffff0000");
    check(usual.isValid() && usual != middle() && middle() == QColor(Qt::red), "an icon takes the app's colour");
    hatter_qt_set_resources("");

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
    ui->addChild(box, id, 0);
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
    ui->addChild(box, card, 1);
    check(waitFor([&] {
              const QImage drawn = host->window->grabWindow();
              const QPointF at = host->nodes.value(card)->mapToScene(QPointF(0, 0));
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
    const QColor back = material(id);
    ui->setRoot(plain);
    check(back == material(plain) && back != QColor(Qt::red), "a button's own background comes back");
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
    const auto *indicator = contentOf(id)->property("indicator").value<QQuickItem *>();
    check(contentOf(id)->implicitWidth() == indicator->width(), "a switch has no space around it");
    QMetaObject::invokeMethod(contentOf(id), "click");
    check(flips == 1, "a switch tells the app when the user flips it");
    check(contentOf(id)->property("checked").toBool(), "a flip leaves the switch as the app set it");
    ui->setNumProp(id, UI_PROP_CHECKED, 0);
    check(!contentOf(id)->property("checked").toBool() && flips == 1, "a switch moves when the app sets it");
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
    ui->setNumProp(id, UI_PROP_ENABLED, 0);
    check(!contentOf(id)->isEnabled(), "a disabled button takes no taps");
    const auto label = [id] { return contentOf(id)->property("contentItem").value<QQuickItem *>()->property("color").value<QColor>(); };
    const QColor faded = label();
    ui->setNumProp(id, UI_PROP_ENABLED, 1);
    ui->setRoot(id);
    ui->setNumProp(id, UI_PROP_EMPHASIS, UI_EMPHASIS_DESTRUCTIVE);
    uint32_t colors[UI_COLOR_COUNT];
    ui->systemColors(colors);
    check(label() != faded && label().rgba() == colors[UI_COLOR_ERROR], "a destructive button's label is in the error colour");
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

// Create a view from layout.json with its children. We add the ones with a label
// to the list.
int laidOut(const QJsonArray &view, std::vector<std::pair<int, QString>> &labelled)
{
    UIBridgeCallbacks *ui = hatter_qt_ui();
    const int id = ui->createNode(view[0].toInt());
    const QJsonObject texts = view[1].toObject(), numbers = view[2].toObject();
    for (auto text = texts.begin(); text != texts.end(); ++text) {
        ui->setStrProp(id, text.key().toInt(), text.value().toString().toUtf8().constData());
        if (text.key().toInt() == UI_PROP_LABEL) {
            labelled.push_back({id, text.value().toString()});
        }
    }
    for (auto number = numbers.begin(); number != numbers.end(); ++number) {
        ui->setNumProp(id, number.key().toInt(), number.value().toDouble());
    }
    int index = 0;
    for (const QJsonValue &child : view[4].toArray()) {
        ui->addChild(id, laidOut(child.toArray(), labelled), index++);
    }
    return id;
}

// The label of each box says where it belongs (Hatter.LayoutCases).
void layoutCases()
{
    const QString path = QFileInfo(QStringLiteral(__FILE__)).dir().filePath(QStringLiteral("layout.json"));
    const QJsonArray cases = QJsonDocument::fromJson(contents(path)).array();
    check(!cases.isEmpty(), "the tests have the layout cases");
    for (const QJsonValue &one : cases) {
        std::vector<std::pair<int, QString>> labelled;
        hatter_qt_ui()->setRoot(tree(UI_NODE_COLUMN, {}, {laidOut(one[1].toArray(), labelled)}));
        host->layout();
        QStringList result{one[0].toString()};
        for (const auto &[id, label] : labelled) {
            const Node *box = host->nodes.value(id), *screen = host->nodes.value(labelled[0].first);
            const QPointF at = box->mapToItem(screen, QPointF());
            const QString place = QStringLiteral("%1 %2 %3 %4").arg(at.x()).arg(at.y()).arg(box->width()).arg(box->height());
            if (box != screen && place != label) {
                result << QStringLiteral("%1 is at %2").arg(label, place);
            }
        }
        check(result.size() == 1, qPrintable(result.join(QStringLiteral("; "))));
    }
}

// Insert a child between two others.
void between()
{
    const int first = tree(UI_NODE_COLUMN, {{UI_PROP_HEIGHT, 10}});
    const int added = tree(UI_NODE_COLUMN, {{UI_PROP_HEIGHT, 20}});
    const int last = tree(UI_NODE_COLUMN);
    const int column = tree(UI_NODE_COLUMN, {}, {first, last});
    hatter_qt_ui()->setRoot(column);
    hatter_qt_ui()->addChild(column, added, 1);
    host->layout();
    Node *before = host->nodes.value(first), *between = host->nodes.value(added), *after = host->nodes.value(last);
    check(after->y() == 30, "a new child takes its place between others");
    check(host->nodes.value(column)->childItems() == QList<QQuickItem *>{before, between, after}, "and we draw them in this order");
}

// Hide a page and show it again.
void hiding()
{
    UIBridgeCallbacks *ui = hatter_qt_ui();
    const int field = tree(UI_NODE_TEXT_INPUT, {{UI_PROP_INPUT_TYPE, UI_INPUT_TEXT}});
    const int line = tree(UI_NODE_COLUMN, {{UI_PROP_HEIGHT, 50}});
    ui->setHandler(line, UI_EVENT_CLICK, 1);
    const int page = tree(UI_NODE_SCROLL_VIEW, {}, {field, line, tree(UI_NODE_COLUMN, {{UI_PROP_HEIGHT, 5000}})});
    ui->setRoot(tree(UI_NODE_STACK, {}, {page}));
    host->layout();
    contentOf(page)->setProperty("contentY", 20);
    contentOf(field)->forceActiveFocus();
    const auto click = [line] {
        QTest::mouseClick(host->window, Qt::LeftButton, {}, host->nodes.value(line)->mapToScene({5, 5}).toPoint());
    };
    hears("a page gets clicks", {"event 1"}, click);
    ui->setNumProp(page, UI_PROP_HIDDEN, 1);
    hears("a hidden page doesn't", {}, click);
    check(!contentOf(field)->hasActiveFocus(), "and its field loses the focus");
    ui->setNumProp(page, UI_PROP_HIDDEN, 0);
    host->layout();
    hears("it gets them when we show it again", {"event 1"}, click);
    check(contentOf(page)->property("contentY") == 20, "and it's still where the user scrolled to");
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
    check(said(host->nodes.value(column)) == QStringLiteral("Menu"), "a column says its label");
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
    QAccessibleInterface *button = QAccessible::queryAccessibleInterface(host->nodes.value(id));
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
// Padding above and below each row, so the rows aren't all as tall.
std::vector<double> paddings;

// Get the position of an item in the window. This returns a null rectangle if
// the item has no row.
QRectF place(int list, qint64 key)
{
    for (const auto &[row, id] : texts) {
        const QQuickItem *text = host->nodes.value(id);
        if (contentOf(id)->property("text").toString() == QString::number(key) && text->isVisible()
            && host->nodes.value(list)->isAncestorOf(text)) {
            return text->mapRectToScene(text->boundingRect());
        }
    }
    return {};
}

// Whether a row of the list shows the item, where the user sees it.
bool shows(int list, qint64 key)
{
    const QQuickItem *view = host->nodes.value(list);
    return view->mapRectToScene(view->boundingRect()).intersects(place(list, key));
}

// A long lazy list makes rows only for the items that show, as Android's:
// else a long chat takes the time and memory of all of them to open, and
// to render again.
void lists()
{
    host->app.key = [](void *, int32_t, int32_t position) -> int64_t {
        // The list of an earlier test may still ask.
        return position < int32_t(keys.size()) ? keys[position] : -1;
    };
    host->app.bind = [](void *, int32_t, int32_t row, int32_t position) -> int32_t {
        UIBridgeCallbacks *ui = hatter_qt_ui();
        ++binds;
        if (row == 0) {
            row = ui->createNode(UI_NODE_COLUMN);
            texts[row] = ui->createNode(UI_NODE_TEXT);
            ui->addChild(row, texts[row], 0);
        }
        ui->setNumProp(row, UI_PROP_PADDING_Y, paddings.empty() ? 0 : paddings[position % paddings.size()]);
        ui->setStrProp(texts[row], UI_PROP_TEXT, QByteArray::number(host->app.key(nullptr, 0, position)).constData());
        ui->setHandler(row, UI_EVENT_CLICK, position);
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
    ui->setNumProp(list, UI_PROP_SCROLL_TO_ITEM, 5000);
    check(waitFor([list] { return shows(list, 5000); }) && binds < 200, "a list scrolls to an item");
    host->relayout();
    check(waitFor([list] { return shows(list, 5000); }), "a list stays at the item after a layout");
}

// Align the last row of a short list with the bottom edge.
void shortList()
{
    UIBridgeCallbacks *ui = hatter_qt_ui();
    paddings = {8, 11, 20.5, 8, 11, 18.5, 25.5, 20.5};
    keys = {1, 2, 3, 4, 5, 6, 7, 8};
    const int box = ui->createNode(UI_NODE_COLUMN);
    const int list = ui->createNode(UI_NODE_LAZY_COLUMN);
    ui->setNumProp(list, UI_PROP_ITEM_COUNT, double(keys.size()));
    ui->setNumProp(list, UI_PROP_PADDING, 10);
    ui->setNumProp(list, UI_PROP_KEEP_AT_END, 1);
    ui->setNumProp(list, UI_PROP_WEIGHT, 1);
    ui->addChild(box, list, 0);
    ui->setRoot(box);
    // Draw an empty list first.
    host->window->grabWindow();
    // Wait for Qt to settle: rows come in over several events.
    QElapsedTimer timer;
    timer.start();
    while (timer.elapsed() < 300) {
        QCoreApplication::processEvents(QEventLoop::AllEvents, 20);
    }
    const QQuickItem *view = contentOf(list);
    const double end = view->mapRectToScene(view->boundingRect()).bottom();
    double last = 0;
    for (const auto &[row, id] : texts) {
        const Node *node = host->nodes.value(row);
        if (contentOf(id)->property("text").toString() == QStringLiteral("8")) {
            last = node->mapRectToScene(node->boundingRect()).bottom();
        }
    }
    check(std::abs(last - end) < 1, qPrintable(QStringLiteral("a short list's last row ends where the list does (%1 of %2)").arg(last).arg(end)));
    paddings.clear();
}

// Check that the app gets the right events for mouse and keyboard input.
void input()
{
    UIBridgeCallbacks *ui = hatter_qt_ui();
    QQuickWindow *window = host->window;
    const auto listening = [ui](int id, int event, int callback) {
        ui->setHandler(id, event, callback);
        return id;
    };
    const auto slowClick = [window](int id) {
        const Node *node = host->nodes.value(id);
        const QPoint at = node->mapToScene(node->boundingRect().center()).toPoint();
        QTest::mousePress(window, Qt::LeftButton, {}, at);
        QTest::qWait(1000);
        QTest::mouseRelease(window, Qt::LeftButton, {}, at);
    };
    const int quote = listening(tree(UI_NODE_COLUMN, {{UI_PROP_HEIGHT, 50}}), UI_EVENT_CLICK, 10);
    ui->setRoot(listening(tree(UI_NODE_COLUMN, {}, {quote}), UI_EVENT_LONG_PRESS, 11));
    host->layout();
    hears("a long press goes to the closest node that handles it", {"event 11"}, [&] { slowClick(quote); });
    hears("the secondary button, too", {"event 11", "event 10"}, [&] {
        const QPoint at = host->nodes.value(quote)->mapToScene({5, 5}).toPoint();
        QTest::mouseClick(window, Qt::RightButton, {}, at);
        QTest::mouseClick(window, Qt::LeftButton, {}, at);
    });

    const int button = listening(tree(UI_NODE_BUTTON), UI_EVENT_CLICK, 1);
    const int area = listening(tree(UI_NODE_TEXT_INPUT, {{UI_PROP_INPUT_TYPE, UI_INPUT_MULTILINE}}), UI_EVENT_TEXT_CHANGE, 2);
    const int row = listening(tree(UI_NODE_COLUMN, {{UI_PROP_HEIGHT, 50}}), UI_EVENT_CLICK, 3);
    const int last = listening(tree(UI_NODE_COLUMN, {{UI_PROP_HEIGHT, 50}}), UI_EVENT_CLICK, 5);
    const int view = tree(UI_NODE_SCROLL_VIEW, {}, {button, area, row, tree(UI_NODE_COLUMN, {{UI_PROP_HEIGHT, 5000}}), last});
    listening(row, UI_EVENT_LONG_PRESS, 4);
    ui->setRoot(view);
    host->layout();
    hears("a slow click is a click", {"event 1"}, [&] { slowClick(button); });
    hears("it's a long press on a button that wants them", {"event 6"}, [&] {
        listening(button, UI_EVENT_LONG_PRESS, 6);
        slowClick(button);
    });

    window->requestActivate();
    QTest::qWait(50);
    // There's no keyboard in a headless compositor.
    if (QGuiApplication::focusWindow() != window) {
        return;
    }
    hears("a field of many lines says what's typed", {"text 2 a"}, [&] {
        contentOf(area)->forceActiveFocus();
        QTest::keyClick(window, 'a');
    });
    hears("Tab goes on from there, and Space taps", {"event 3"}, [&] {
        QTest::keyClick(window, Qt::Key_Tab);
        QTest::keyClick(window, Qt::Key_Space);
    });
    const QPointer<Node> next = host->nodes.value(row);
    host->engine->collectGarbage();
    QCoreApplication::sendPostedEvents(nullptr, QEvent::DeferredDelete);
    check(next, "JavaScript doesn't delete the node that Tab went to");
    hears("a menu's key is a long press", {"event 4"}, [&] { QTest::keyClick(window, Qt::Key_F10, Qt::ShiftModifier); });
    hears("Tab goes to what's out of view", {"event 5"}, [&] {
        QTest::keyClick(window, Qt::Key_Tab);
        QTest::keyClick(window, Qt::Key_Return);
    });
    const Node *shown = host->nodes.value(last);
    const QRectF seen = window->contentItem()->boundingRect().adjusted(-1, -1, 1, 1);
    check(seen.contains(shown->mapRectToScene(shown->boundingRect())), "and that scrolls into view");
    hears("a new field takes the keyboard, and its Return isn't a tap", {"text 7 b"}, [&] {
        contentOf(area)->forceActiveFocus();
        const int input = tree(UI_NODE_TEXT_INPUT, {{UI_PROP_INPUT_TYPE, UI_INPUT_TEXT}, {UI_PROP_AUTO_FOCUS, 1}});
        const int field = listening(input, UI_EVENT_TEXT_CHANGE, 7);
        ui->addChild(view, listening(tree(UI_NODE_COLUMN, {}, {field}), UI_EVENT_CLICK, 8), 5);
        QTest::qWait(50);
        QTest::keyClick(window, 'b');
        QTest::keyClick(window, Qt::Key_Return);
    });

    // Make the rows high enough that only a few of them are visible.
    paddings = {40};
    const int list = tree(UI_NODE_LAZY_COLUMN, {{UI_PROP_ITEM_COUNT, 100}});
    ui->setRoot(list);
    hears("Tab goes through a list's rows", {"event 30"}, [&] {
        for (int key = 0; key <= 30; ++key) {
            waitFor([list, key] { return !place(list, key).isNull(); });
            QTest::keyClick(window, Qt::Key_Tab);
        }
        QTest::keyClick(window, Qt::Key_Space);
    });
    paddings.clear();
}

// Check that visible items stay in place when we insert older ones. The app
// should also get the right ListPosition.
void reading()
{
    const int list = tree(UI_NODE_LAZY_COLUMN);
    const auto show = [list](const std::vector<qint64> &items) {
        keys = items;
        hatter_qt_ui()->setNumProp(list, UI_PROP_ITEM_COUNT, double(keys.size()));
    };
    hatter_qt_ui()->setHandler(list, UI_EVENT_SCROLLED, 9);
    hatter_qt_ui()->setRoot(list);
    paddings = {20};
    hears("a short list is at both its ends", {"scroll 9 3"}, [&] { show({0, 1}); });
    hears("and there again with another item", {"scroll 9 3"}, [&] { show({1, 2}); });
    check(shows(list, 2) && place(list, 0).isNull(), "an item that's gone leaves nothing behind");
    // Start with a heading. We insert the older items right after it.
    std::vector<qint64> day{5000};
    for (qint64 key = 0; key < 100; ++key) {
        day.push_back(key);
    }
    hears("a long list is near its start", {"scroll 9 0"}, [&] { show(day); });
    const QRectF was = place(list, 2);
    for (qint64 key = 1000; key < 1050; ++key) {
        day.insert(day.begin() + 1, key);
    }
    hears("older items take the user away from there", {"scroll 9 1"}, [&] { show(day); });
    check(!was.isNull() && std::abs(place(list, 2).top() - was.top()) < 1, "and leave what the user reads in its place");
    hears("a list jumps to its end", {"scroll 9 2"}, [&] { hatter_qt_ui()->setNumProp(list, UI_PROP_SCROLL_TO_END, 1); });
    check(shows(list, 99), "and shows its last item there");
    paddings.clear();
}

// Check that long texts and sheets stay inside the space they have.
void tooLong()
{
    const auto shown = [](int type, const char *text, double lines) {
        const int id = tree(type, {{UI_PROP_INPUT_TYPE, UI_INPUT_MULTILINE}, {UI_PROP_MAX_LINES, lines}});
        hatter_qt_ui()->setStrProp(id, UI_PROP_TEXT, text);
        contentOf(id)->setWidth(100);
        return contentOf(id);
    };
    for (int type : {UI_NODE_TEXT, UI_NODE_BUTTON, UI_NODE_TEXT_INPUT}) {
        check(shown(type, "a\nb\nc\nd", 2)->implicitHeight() == shown(type, "a\nb", 2)->implicitHeight(),
              qPrintable(QStringLiteral("four lines take the room of the two they may have (node type %1)").arg(type)));
    }
    const auto *label = shown(UI_NODE_BUTTON, "a label of several words", 9)->property("contentItem").value<QQuickItem *>();
    check(label->property("contentWidth").toDouble() <= label->width(), "a long label stays in its button");
    QObject *sheet = host->create("Sheet", {{QStringLiteral("parent"), QVariant::fromValue(host->window->contentItem())},
                                            {QStringLiteral("items"), QStringList(100, QStringLiteral("choice"))}});
    QMetaObject::invokeMethod(sheet, "open");
    waitFor([sheet] { return sheet->property("opened").toBool(); });
    check(sheet->property("y").toDouble() == 0 && sheet->property("height").toDouble() == host->window->contentItem()->height(),
          "a long sheet stays in its window");
    delete sheet;
}

// Text keeps colours set by the app in dark mode.
void darkText()
{
    UIBridgeCallbacks *ui = hatter_qt_ui();
    const int id = ui->createNode(UI_NODE_TEXT);
    ui->setStrProp(id, UI_PROP_COLOR, "#ff0000");
    ui->setRoot(id);
    QQmlProperty theme(host->window, QStringLiteral("Material.theme"), qmlContext(host->window));
    const QVariant was = theme.read();
    theme.write(1);
    check(contentOf(id)->property("color").value<QColor>() == QColor(Qt::red), "a text keeps the app's colour in the dark");
    theme.write(was);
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
    hatter_qt_call_video()->show("far", width, height, frame.data(), int(frame.size()));
    check(waitFor([] {
              const QImage drawn = host->window->grabWindow();
              const QColor middle = drawn.pixelColor(drawn.rect().center());
              return middle.red() > 200 && middle.green() < 40 && middle.blue() < 40;
          }),
          "a call's video shows where its stream is");
    const int next = ui->createNode(UI_NODE_IMAGE);
    ui->setStrProp(next, UI_PROP_IMAGE_STREAM, "far");
    check(contentOf(next)->implicitWidth() == 0, "the next call doesn't start with this one's picture");
    ui->setStrProp(next, UI_PROP_IMAGE_RESOURCE, "missing");
    check(contentOf(next)->implicitWidth() == 0, "an icon that doesn't exist takes no space");
}

struct HttpAnswer {
    int32_t request = -1, result = -1, status = 0;
    QByteArray headers, body;
};
HttpAnswer answer;

// An HTTP request reaches the server with method, headers and body, and the
// app hears back the status, headers and body. A server that hangs up is a
// network error.
void http()
{
    host->app.http = [](void *, int32_t request, int32_t result, int32_t status, const char *headers,
                        const uint8_t *body, int32_t length) {
        answer = {request, result, status, headers, QByteArray(reinterpret_cast<const char *>(body), length)};
        told << QStringLiteral("http %1 %2").arg(request).arg(result);
    };
    QTcpServer server;
    server.listen(QHostAddress::LocalHost);
    QByteArray heard;
    QObject::connect(&server, &QTcpServer::newConnection, [&] {
        QTcpSocket *socket = server.nextPendingConnection();
        QObject::connect(socket, &QTcpSocket::readyRead, [socket, &heard] {
            heard += socket->readAll();
            if (heard.endsWith("\r\n\r\nwake")) {
                socket->write("HTTP/1.1 201 Created\r\nLocation: /m/1\r\nContent-Length: 2\r\n\r\nok");
                socket->disconnectFromHost();
            }
        });
    });
    const QByteArray url = "http://127.0.0.1:" + QByteArray::number(server.serverPort()) + "/push";
    hatter_qt_http_request(nullptr, 7, HTTP_METHOD_POST, url.constData(), "TTL: 60\n", "wake", 4);
    check(waitFor([] { return answer.request == 7; }) && answer.result == HTTP_RESULT_SUCCESS
              && answer.status == 201 && answer.headers.toLower().contains("location: /m/1\n") && answer.body == "ok",
          "an HTTP request hears the server's status, headers and body");
    check(heard.startsWith("POST /push HTTP/1.1\r\n") && heard.toLower().contains("\r\nttl: 60\r\n")
              && heard.endsWith("\r\n\r\nwake"),
          "an HTTP request sends its method, headers and body");

    int answers = 0;
    for (int request = 100; request < 200; request++) {
        hatter_qt_http_request(nullptr, request, HTTP_METHOD_POST, url.constData(), "TTL: 60\n", "wake", 4);
        answers += waitFor([request] { return answer.request == request; }) && answer.status == 201;
    }
    check(answers == 100, qPrintable(QStringLiteral("a server that closes its connections answers all of 100 requests (%1)").arg(answers)));

    // We don't try a port without a server. Since macOS 26.7, Qt believes that
    // it's connected then, and waits for the timeout.
    server.disconnect();
    QObject::connect(&server, &QTcpServer::newConnection, [&server] { server.nextPendingConnection()->abort(); });
    hears("an HTTP request to a server that hangs up is a network error",
          {QStringLiteral("http 8 %1").arg(HTTP_RESULT_NETWORK_ERROR)},
          [&url] { hatter_qt_http_request(nullptr, 8, HTTP_METHOD_POST, url.constData(), nullptr, nullptr, 0); });
}

// Check that the app gets the choice of the user or learns that they dismissed
// the popup.
void answers()
{
    // Wait for the popup and get the position of the choice with this text.
    const auto choice = [](const char *text) {
        const auto opened = [](const QObject *child) { return child->property("opened").toBool(); };
        waitFor([&] {
            const QObjectList children = host->window->children();
            return std::any_of(children.begin(), children.end(), opened);
        });
        const QQuickItem *found = find(host->window->contentItem(), [text](const QQuickItem *item) {
            return item->property("text") == QLatin1String(text);
        });
        return found ? found->mapToScene(found->boundingRect().center()) : QPointF();
    };
    const auto dialog = [&] {
        hatter_qt_dialog(nullptr, 1, "Title", "Message", "Yes", "No", "");
        return choice("No");
    };
    const auto sheet = [&] {
        hatter_qt_sheet(nullptr, 2, "Title", "One\nTwo");
        return choice("Two");
    };
    const auto click = [](const QPointF &at) { QTest::mouseClick(host->window, Qt::LeftButton, {}, at.toPoint()); };
    const QPointF outside(5, 5);
    hears("a dialog answers with the button", {"dialog 1 1"}, [&] { click(dialog()); });
    hears("a dismissed dialog says so", {QStringLiteral("dialog 1 %1").arg(DIALOG_DISMISSED)}, [&] {
        dialog();
        click(outside);
    });
    hears("a sheet answers with the choice", {"sheet 2 1"}, [&] { click(sheet()); });
    hears("a dismissed sheet says so", {QStringLiteral("sheet 2 %1").arg(BOTTOM_SHEET_DISMISSED)}, [&] {
        sheet();
        click(outside);
    });
}

// The camera opens over the window for a picture, and closing it hands
// the app nothing.
bool capturedAny = false;

void capturing()
{
    host->app.picked = [](void *, const char *, const char *, const char *, int64_t) { capturedAny = true; };
    hatter_qt_ui()->capturePicture("");
    check(waitFor([] { return host->popups == 1; }), "the camera opens for a picture");
    QObject *camera = host->window->findChild<QObject *>(QStringLiteral("camera"));
    check(camera && QMetaObject::invokeMethod(camera, "close") && waitFor([] { return host->popups == 0; })
              && !capturedAny,
          "the camera closed hands on no picture");
}

// Check that we can start and stop the camera while the GUI thread is blocked.
void cameraCalls()
{
    const std::unique_ptr<QThread> caller(QThread::create([] {
        hatter_qt_call_video()->camera_start(1, [](const uint8_t *, int, int, int) {});
        hatter_qt_call_video()->camera_stop();
    }));
    caller->start();
    check(caller->wait(5000), "the camera's calls don't wait for the window's thread");
    waitFor([&caller] { return caller->isFinished(); });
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
    hatter_qt_call_audio()->start(rate, frame, 0, [](const int16_t *samples, int count) {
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
        if (hatter_qt_call_audio()->play(rate, 1, tone.data(), frame) < 100) {
            continue;
        }
        QThread::msleep(20);
    }
    hatter_qt_call_audio()->stop();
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

// Check that the hint is at the same height as the text will be.
void hints()
{
    const std::pair<int, const char *> controls[] = {{UI_INPUT_TEXT, "QQuickTextField"},
                                                     {UI_INPUT_MULTILINE, "QQuickTextArea"}};
    for (const auto &[type, name] : controls) {
        const int id = tree(UI_NODE_TEXT_INPUT, {{UI_PROP_INPUT_TYPE, double(type)}});
        hatter_qt_ui()->setStrProp(id, UI_PROP_HINT, "Hint");
        hatter_qt_ui()->setRoot(tree(UI_NODE_COLUMN, {}, {id}));
        host->layout();
        QQuickItem *input = inside(contentOf(id), name);
        const QQuickItem *hint = named(input, QStringLiteral("hint"));
        // The heights can differ because some fonts have a gap between lines.
        const double text = input->baselineOffset();
        const double shown = hint->mapToItem(input, QPointF(0, hint->baselineOffset())).y();
        check(std::abs(shown - text) < 1,
              qPrintable(QStringLiteral("a hint is where the text will be (%1 of %2)").arg(shown).arg(text)));
    }
}

// Check that the keyboard doesn't correct an address.
void addresses()
{
    const int id = tree(UI_NODE_TEXT_INPUT, {{UI_PROP_INPUT_TYPE, UI_INPUT_ADDRESS}});
    hatter_qt_ui()->setRoot(tree(UI_NODE_COLUMN, {}, {id}));
    const QQuickItem *input = inside(contentOf(id), "QQuickTextField");
    check(input && (input->property("inputMethodHints").toInt() & Qt::ImhNoPredictiveText) != 0,
          "the keyboard doesn't correct an address");
}

// Check that the label of a field stays on the border as the text grows.
void growing()
{
    const int id = tree(UI_NODE_TEXT_INPUT, {{UI_PROP_INPUT_TYPE, UI_INPUT_MULTILINE}});
    const int column = tree(UI_NODE_COLUMN, {{UI_PROP_PADDING, 20}}, {id});
    hatter_qt_ui()->setStrProp(id, UI_PROP_FIELD_LABEL, "Name");
    hatter_qt_ui()->setStrProp(id, UI_PROP_TEXT, "a");
    hatter_qt_ui()->setRoot(column);
    const auto above = [id] {
        const QQuickItem *label = inside(contentOf(id), "QQuickMaterialPlaceholderText");
        return label && label->mapToItem(contentOf(id), {0, 0}).y() < 0;
    };
    check(waitFor(above), "a field with text has its label on the border");
    hatter_qt_ui()->setStrProp(id, UI_PROP_TEXT, "a\nb\nc\nd\ne\nf\ng\nh");
    // Wait for the animation.
    QTest::qWait(500);
    check(above(), "the label stays there as the text grows");
}

// Check that a view gets its own font back.
void ownFonts()
{
    UIBridgeCallbacks *ui = hatter_qt_ui();
    for (int type : {UI_NODE_TEXT, UI_NODE_BUTTON, UI_NODE_TEXT_INPUT}) {
        const int id = tree(type, {{UI_PROP_INPUT_TYPE, UI_INPUT_TEXT}});
        const auto font = [id, type] {
            QQuickItem *content = contentOf(id);
            QQuickItem *item = type == UI_NODE_TEXT_INPUT ? inside(content, "QQuickTextField") : content;
            return item->property("font").value<QFont>();
        };
        const QFont own = font();
        ui->setNumProp(id, UI_PROP_FONT_SIZE, 30);
        ui->setNumProp(id, UI_PROP_FONT_STYLE, UI_STYLE_BOLD + UI_STYLE_ITALIC);
        const QFont big = font();
        ui->setNumProp(id, UI_PROP_FONT_SIZE, NAN);
        check(big.pixelSize() == 30 && big.bold() && big.italic() && font() == own,
              qPrintable(QStringLiteral("a view gets its own font back (node type %1)").arg(type)));
    }
}

// Another input type can create another control. Check that it shows the same.
void inputTypes()
{
    UIBridgeCallbacks *ui = hatter_qt_ui();
    const int id = tree(UI_NODE_TEXT_INPUT, {{UI_PROP_CORNER_RADIUS, 20}, {UI_PROP_FONT_SIZE, 30}});
    ui->setRoot(tree(UI_NODE_COLUMN, {}, {id}));
    ui->setStrProp(id, UI_PROP_FIELD_LABEL, "Name");
    ui->setStrProp(id, UI_PROP_TEXT, "some text");
    ui->setStrProp(id, UI_PROP_COLOR, "#ff0000");
    const auto shows = [id](const char *kind) {
        const QQuickItem *input = inside(contentOf(id), kind);
        return input && input->property("placeholderText").toString() == QLatin1String("Name")
            && input->property("text").toString() == QLatin1String("some text")
            && input->property("font").value<QFont>().pixelSize() == 30
            && input->property("color").value<QColor>() == QColor(Qt::red)
            && input->property("background").value<QQuickItem *>()->property("radius").toDouble() == 20;
    };
    ui->setNumProp(id, UI_PROP_INPUT_TYPE, UI_INPUT_TEXT);
    check(shows("QQuickTextField"), "a field shows what the app set");
    ui->setNumProp(id, UI_PROP_INPUT_TYPE, UI_INPUT_MULTILINE);
    check(shows("QQuickTextArea"), "a field of many lines shows the same");
}

int main(int argc, char *argv[])
{
    // The app's folders in test ones, not the user's.
    QStandardPaths::setTestModeEnabled(true);
    hatter_qt_init(&argc, argv);
    hears("an app starts with its window shown", {"lifecycle 0", "lifecycle 1", "lifecycle 2"}, [] { host->open(notingApp()); });
    drawn();
    QTemporaryDir dir;
    plainText();
#ifdef Q_OS_LINUX
    // Don't do this on the session bus of a real desktop.
    if (qEnvironmentVariableIsSet("HATTER_TEST_DBUS")) {
        notifications();
    }
#endif
    saving(dir);
    databaseKey();
#ifdef Q_OS_WIN
    toasts();
#endif
    picking(dir);
    pictures(dir);
    backgrounds();
    layoutCases();
    between();
    hiding();
    copying();
    lists();
    input();
    reading();
    shortList();
    switches();
    emphasis();
    ownFonts();
    inputTypes();
    hints();
    addresses();
    growing();
    tooLong();
    badges();
    darkText();
    systemColors();
    labels();
    pressing();
    callVideo();
    answers();
    capturing();
    cameraCalls();
    http();
    // Only with an audio server that records what it plays, as the tests'.
    if (qEnvironmentVariableIsSet("HATTER_TEST_AUDIO")) {
        callAudio();
    }
    animation();
    // This must come last because it closes the window.
    hears("an app hears once that its window closed", {"lifecycle 3", "lifecycle 4", "lifecycle 5"}, [] {
        host->window->close();
        host->closed();
    });
    std::printf("%d failed\n", failures);
    return failures == 0 ? 0 : 1;
}
