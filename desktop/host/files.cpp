#include <QCoreApplication>
#include <QDateTime>
#include <QDir>
#include <QFile>
#include <QFileDialog>
#include <QFileInfo>
#include <QMimeDatabase>
#include <QRandomGenerator>
#include <QRegularExpression>
#include <QSaveFile>
#include <QStandardPaths>
#include <QThreadPool>

#include "host.h"
#include "platform.h"

namespace {

// One of the desktop's file dialogs, handing on the files chosen, none if
// the user cancelled. It doesn't wait: the app's call returns first.
QFileDialog *files(std::function<void(const QStringList &)> chosen)
{
    auto *dialog = new QFileDialog;
    dialog->setAttribute(Qt::WA_DeleteOnClose);
    dialog->setWindowModality(Qt::ApplicationModal);
    ++host->popups;
    QObject::connect(dialog, &QFileDialog::finished, dialog, [dialog, chosen = std::move(chosen)](int result) {
        --host->popups;
        chosen(result == QDialog::Accepted ? dialog->selectedFiles() : QStringList());
    });
    return dialog;
}

// The file dialog's filters for a MIME type, like image/* or image/png.
QStringList filters(const QString &mimeType)
{
    if (mimeType.isEmpty() || mimeType == QLatin1String("*/*")) {
        return {};
    }
    const QMimeDatabase mimes;
    QStringList globs;
    if (mimeType.endsWith(QLatin1String("/*"))) {
        const QString kind = mimeType.chopped(1);
        for (const QMimeType &mime : mimes.allMimeTypes()) {
            if (mime.name().startsWith(kind)) {
                globs += mime.globPatterns();
            }
        }
    } else {
        globs = mimes.mimeTypeForName(mimeType).globPatterns();
    }
    globs.removeDuplicates();
    if (globs.isEmpty()) {
        return {};
    }
    return {QStringLiteral("%1 (%2)").arg(mimeType, globs.join(QLatin1Char(' '))), QStringLiteral("* (*)")};
}

QString startIn()
{
    return QStandardPaths::writableLocation(QStandardPaths::PicturesLocation);
}

// A file the user picked, copied where the app may move or delete it, with
// an ASCII name for native code that doesn't know the encoding.
QString copied(const QString &path)
{
    const QString dir = QStandardPaths::writableLocation(QStandardPaths::CacheLocation) + QStringLiteral("/picked/")
        + QString::number(QDateTime::currentMSecsSinceEpoch()) + QLatin1Char('-')
        + QString::number(QRandomGenerator::global()->generate());
    // On Windows, this fails if another thread makes a parent folder at the same time.
    if (!QDir().mkpath(dir)) {
        QDir().mkpath(dir);
    }
    QString name = QFileInfo(path).fileName();
    name.replace(QRegularExpression(QStringLiteral("[^A-Za-z0-9._-]")), QStringLiteral("_"));
    const QString copy = dir + QLatin1Char('/') + name;
    QFile picked(path);
    if (!picked.copy(copy)) {
        qWarning("%s not copied: %s", qUtf8Printable(path), qUtf8Printable(picked.errorString()));
        return {};
    }
    return copy;
}

} // namespace

void copyPicked(const QStringList &paths, std::function<void(const QString &, const QString &, qint64)> each)
{
    QThreadPool::globalInstance()->start([paths, each = std::move(each)] {
        for (const QString &path : paths) {
            const QString copy = copied(path);
            if (copy.isEmpty()) {
                QMetaObject::invokeMethod(qApp, [] { host->toast(QStringLiteral("Couldn't open the file")); });
            } else {
                QMetaObject::invokeMethod(qApp, [each, copy, name = QFileInfo(path).fileName(),
                                                 size = QFileInfo(copy).size()] { each(copy, name, size); });
            }
        }
    });
}

bool replaceWith(const QString &source, const QString &target)
{
    QFile in(source);
    QSaveFile out(target);
    if (!in.open(QIODevice::ReadOnly) || !out.open(QIODevice::WriteOnly)) {
        return false;
    }
    // As private as what the app saved, as a copy would be.
    out.setPermissions(in.permissions());
    char buffer[64 * 1024];
    qint64 n;
    while ((n = in.read(buffer, sizeof buffer)) > 0) {
        if (out.write(buffer, n) != n) {
            return false;
        }
    }
    return n == 0 && out.commit();
}

void pickFiles(const QByteArray &purpose, const QString &mimeType, bool several)
{
    QFileDialog *dialog = files([purpose](const QStringList &chosen) {
        copyPicked(chosen, [purpose](const QString &copy, const QString &name, qint64 size) {
            host->app.picked(host->app.ctx, purpose.constData(), copy.toUtf8().constData(), name.toUtf8().constData(), size);
        });
    });
    dialog->setFileMode(several ? QFileDialog::ExistingFiles : QFileDialog::ExistingFile);
    dialog->setNameFilters(filters(mimeType));
    dialog->setDirectory(startIn());
    dialog->open();
}

void pickPicture(const std::vector<int> &sides, int limit)
{
    QFileDialog *dialog = files([sides, limit](const QStringList &chosen) {
        const QByteArray png = chosen.isEmpty() ? QByteArray() : square(chosen.first(), sides, limit);
        if (!png.isEmpty()) {
            host->app.picture(host->app.ctx, reinterpret_cast<const uint8_t *>(png.constData()), int32_t(png.size()));
        } else if (!chosen.isEmpty()) {
            host->toast(QStringLiteral("Couldn't use the picture"));
        }
    });
    dialog->setFileMode(QFileDialog::ExistingFile);
    dialog->setNameFilters(filters(QStringLiteral("image/*")));
    dialog->setDirectory(startIn());
    dialog->open();
}

// Off the window's thread, as it may be large. The app's file is deleted
// afterwards, saved or not, and the user told which, as on Android.
void saveFile(const QString &path, const QString &name)
{
    QFileDialog *dialog = files([path](const QStringList &chosen) {
        QThreadPool::globalInstance()->start([path, target = chosen.value(0)] {
            const bool saved = !target.isEmpty() && replaceWith(path, target);
            QFile::remove(path);
            if (!target.isEmpty()) {
                QMetaObject::invokeMethod(qApp, [saved] {
                    host->toast(saved ? QStringLiteral("Saved") : QStringLiteral("Couldn't save"));
                });
            }
        });
    });
    dialog->setAcceptMode(QFileDialog::AcceptSave);
    dialog->setDirectory(QStandardPaths::writableLocation(QStandardPaths::DocumentsLocation));
    dialog->selectFile(name);
    dialog->open();
}
