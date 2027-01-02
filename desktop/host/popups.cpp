#include <QDir>
#include <QFileInfo>
#include <QQuickItem>
#include <QStandardPaths>

#include <functional>

#include "BottomSheetBridge.h"
#include "DialogBridge.h"
#include "host.h"
#include "platform.h"

namespace {

// Hands on what a dialog or sheet answers.
class Answer : public QObject {
    Q_OBJECT

public:
    Answer(std::function<void(int)> then, QObject *parent) : QObject(parent), then(std::move(then)) {}

public slots:
    void answered(int action) { then(action); }

private:
    std::function<void(int)> then;
};

// A dialog or sheet over the window, gone once it answers.
void ask(const char *kind, const QVariantMap &properties, std::function<void(QObject *, int)> then)
{
    // Over the window from the start, as its bindings place it there.
    QObject *popup = host->create(kind, {{QStringLiteral("parent"), QVariant::fromValue(host->window->contentItem())}});
    if (!popup) {
        return;
    }
    // Gone with the window, if it goes first.
    popup->setParent(host->window);
    ++host->popups;
    auto *answer = new Answer(
        [popup, then = std::move(then)](int action) {
            --host->popups;
            popup->deleteLater();
            then(popup, action);
        },
        popup);
    QObject::connect(popup, SIGNAL(answered(int)), answer, SLOT(answered(int)));
    // We can only set the title now because a new popup would show markup in it.
    for (const auto &[name, value] : properties.asKeyValueRange()) {
        popup->setProperty(qPrintable(name), value);
    }
    QMetaObject::invokeMethod(popup, "open");
}

} // namespace

void capturePicture(const QByteArray &purpose)
{
    const QString cache = QStandardPaths::writableLocation(QStandardPaths::CacheLocation);
    const QString folder = cache + QStringLiteral("/captured");
    QDir().mkpath(folder);
    ask("Camera", {{QStringLiteral("folder"), folder}}, [purpose](QObject *camera, int took) {
        const QFileInfo taken(camera->property("taken").toString());
        if (took && taken.size() > 0) {
            host->app.picked(host->app.ctx, purpose.constData(), taken.filePath().toUtf8().constData(),
                             taken.fileName().toUtf8().constData(), taken.size());
        }
    });
}

extern "C" {

void hatter_qt_dialog(void *, int32_t requestId, const char *title, const char *message, const char *button1,
                      const char *button2, const char *button3)
{
    const QVariantMap properties{
        {QStringLiteral("answer"), DIALOG_DISMISSED},
        {QStringLiteral("title"), QString::fromUtf8(title)},
        {QStringLiteral("message"), QString::fromUtf8(message)},
        {QStringLiteral("button1"), QString::fromUtf8(button1)},
        {QStringLiteral("button2"), QString::fromUtf8(button2)},
        {QStringLiteral("button3"), QString::fromUtf8(button3)},
    };
    ask("Dialog", properties, [requestId](QObject *, int action) {
        host->app.dialog(host->app.ctx, requestId, action);
    });
}

void hatter_qt_sheet(void *, int32_t requestId, const char *title, const char *items)
{
    const QVariantMap properties{
        {QStringLiteral("answer"), BOTTOM_SHEET_DISMISSED},
        {QStringLiteral("title"), QString::fromUtf8(title)},
        {QStringLiteral("items"), QString::fromUtf8(items).split(QLatin1Char('\n'))},
    };
    ask("Sheet", properties, [requestId](QObject *, int action) {
        host->app.sheet(host->app.ctx, requestId, action);
    });
}

} // extern "C"

#include "popups.moc"
