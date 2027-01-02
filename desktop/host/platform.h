// Functions for files, pictures and icons.

#pragma once

#include <QColor>
#include <QImage>
#include <QSizeF>
#include <QString>
#include <QStringList>

#include <functional>
#include <vector>

// The app gets the purpose back with each file.
void pickFiles(const QByteArray &purpose, const QString &mimeType, bool several);
// Picked files, copied off the window's thread where the app may move or
// delete them, each then handed on on it, with its name and size.
void copyPicked(const QStringList &paths, std::function<void(const QString &, const QString &, qint64)> each);
// A file over another, which stays until the new one is whole.
bool replaceWith(const QString &source, const QString &target);
void pickPicture(const std::vector<int> &sides, int limit);
// A picture taken with the camera, handed on as a picked file, as
// Android's camera app's.
void capturePicture(const QByteArray &purpose);
void saveFile(const QString &path, const QString &name);

// A picked picture cut to its middle square and scaled to the first of
// the sides whose PNG has at most limit bytes.
QByteArray square(const QString &path, const std::vector<int> &sides, int limit);
// A picture file's size as it shows, turned as its camera says, from its
// header alone.
bool imageSize(const QString &path, int *width, int *height);

// Pictures are decoded at most as big as the screen, as on Android, and
// turned as their camera says: one from its bytes and one from a file (null
// if it isn't one or is too large).
QImage shownPicture(const QByteArray &bytes);
QImage shownFile(const QString &path);
// An icon: one of the app's Android vector drawables, its size in
// density-independent pixels, and drawn at a size in a colour.
QSizeF iconSize(const QString &name);
QImage icon(const QString &name, const QSize &size, const QColor &colour);
