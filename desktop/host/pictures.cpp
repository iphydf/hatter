#include <QBuffer>
#include <QFile>
#include <QGuiApplication>
#include <QImageReader>
#include <QScreen>

#include <algorithm>
#include <cstdlib>
#include <cstring>

#include "hatter_qt.h"
#include "platform.h"

namespace {

// Pictures with more pixels aren't decoded, as on Android: one a few
// kilobytes big may say it has billions.
constexpr qint64 mostPixels = qint64(1) << 26;

// A picture's reader, turned as its camera says, if it's one of at most
// mostPixels. Its size is before it's turned.
bool reading(QImageReader &reader)
{
    reader.setAutoTransform(true);
    const QSize size = reader.size();
    return size.isValid() && !size.isEmpty() && qint64(size.width()) * size.height() <= mostPixels;
}

// The screen's longest side in pixels, 0 if there's no screen.
int screenLongest()
{
    const QScreen *screen = QGuiApplication::primaryScreen();
    return screen ? int(std::max(screen->size().width(), screen->size().height()) * screen->devicePixelRatio()) : 0;
}

// Decode a picture turned as its camera says and no bigger than the screen.
QImage shown(QImageReader &reader)
{
    if (!reading(reader)) {
        return {};
    }
    const int longest = screenLongest();
    const QSize size = reader.size();
    if (longest > 0 && std::max(size.width(), size.height()) > longest) {
        reader.setScaledSize(size.scaled(longest, longest, Qt::KeepAspectRatio));
    }
    return reader.read();
}

} // namespace

QByteArray square(const QString &path, const std::vector<int> &sides, int limit)
{
    QImageReader reader(path);
    if (!reading(reader)) {
        return {};
    }
    const QImage picture = reader.read();
    if (picture.isNull()) {
        return {};
    }
    const int side = std::min(picture.width(), picture.height());
    const QImage middle = picture.copy((picture.width() - side) / 2, (picture.height() - side) / 2, side, side);
    for (int wanted : sides) {
        QByteArray png;
        QBuffer buffer(&png);
        buffer.open(QIODevice::WriteOnly);
        middle.scaled(wanted, wanted, Qt::IgnoreAspectRatio, Qt::SmoothTransformation).save(&buffer, "PNG");
        if (png.size() <= limit) {
            return png;
        }
    }
    return {};
}

bool imageSize(const QString &path, int *width, int *height)
{
    QImageReader reader(path);
    reader.setAutoTransform(true);
    QSize size = reader.size();
    if (!size.isValid() || size.isEmpty()) {
        return false;
    }
    if (reader.transformation() & QImageIOHandler::TransformationRotate90) {
        size.transpose();
    }
    *width = size.width();
    *height = size.height();
    return true;
}

QImage shownPicture(const QByteArray &bytes)
{
    QBuffer buffer;
    buffer.setData(bytes);
    QImageReader reader(&buffer);
    return shown(reader);
}

QImage shownFile(const QString &path)
{
    QImageReader reader(path);
    return shown(reader);
}

extern "C" {

uint8_t *hatter_qt_picture_pixels(const char *path, int32_t most, int32_t *width, int32_t *height)
{
    QImageReader reader(QString::fromUtf8(path));
    if (!reading(reader)) {
        return nullptr;
    }
    // Halved until there are at most so many, decoded small if the format can.
    QSize size = reader.size();
    while (qint64(size.width()) * size.height() > most && size.width() > 1 && size.height() > 1) {
        size /= 2;
    }
    reader.setScaledSize(size);
    const QImage picture = reader.read().convertToFormat(QImage::Format_RGBA8888);
    if (picture.isNull()) {
        return nullptr;
    }
    const qsizetype row = qsizetype(picture.width()) * 4;
    auto *pixels = static_cast<uint8_t *>(malloc(row * picture.height()));
    if (!pixels) {
        return nullptr;
    }
    for (int y = 0; y < picture.height(); ++y) {
        memcpy(pixels + row * y, picture.constScanLine(y), row);
    }
    *width = picture.width();
    *height = picture.height();
    return pixels;
}

int32_t hatter_qt_picture_shrink(const char *path, const char *out, int32_t longest)
{
    QImageReader reader(QString::fromUtf8(path));
    if (!reading(reader)) {
        return 0;
    }
    QImage picture = reader.read();
    if (picture.isNull()) {
        return 0;
    }
    if (std::max(picture.width(), picture.height()) > longest) {
        picture = picture.scaled(longest, longest, Qt::KeepAspectRatio, Qt::SmoothTransformation);
    }
    // Written again, without the original's metadata.
    const bool clear = picture.hasAlphaChannel();
    if (!picture.save(QString::fromUtf8(out), clear ? "PNG" : "JPEG", clear ? -1 : 85)) {
        QFile::remove(QString::fromUtf8(out));
        return 0;
    }
    return clear ? 2 : 1;
}

} // extern "C"
