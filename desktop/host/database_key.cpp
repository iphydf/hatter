#include <QCoreApplication>
#include <QDir>
#include <QFile>
#include <QFileInfo>
#include <QRandomGenerator>

#include <cstring>

#ifdef Q_OS_WIN
#include <windows.h>

#include <io.h>
#else
#include <cerrno>

#include <fcntl.h>
#include <unistd.h>
#endif

#include "hatter_qt.h"

namespace {

#ifdef Q_OS_WIN
bool syncToDisk(int fd)
{
    return ::_commit(fd) == 0;
}

// Written through, as there's no folder to sync.
bool nameFile(const QString &made, const QString &named)
{
    const std::wstring from = QDir::toNativeSeparators(made).toStdWString();
    const std::wstring to = QDir::toNativeSeparators(named).toStdWString();
    return ::MoveFileExW(from.c_str(), to.c_str(), MOVEFILE_WRITE_THROUGH)
        || ::GetLastError() == ERROR_ALREADY_EXISTS;
}
#else
// Written to the disk itself: macOS's fsync leaves it in the drive's cache.
bool syncToDisk(int fd)
{
#ifdef F_FULLFSYNC
    if (::fcntl(fd, F_FULLFSYNC) == 0) {
        return true;
    }
#endif
    return ::fsync(fd) == 0;
}

// We don't use QFile::rename because it may copy the file. A crash could then
// leave an incomplete key.
bool nameFile(const QString &made, const QString &named)
{
    const QByteArray from = QFile::encodeName(made), to = QFile::encodeName(named);
    const bool kept = ::link(from.constData(), to.constData()) == 0 || errno == EEXIST
        || ::rename(from.constData(), to.constData()) == 0;
    // Remove the first name before we sync the folder.
    ::unlink(from.constData());
    const QByteArray folder = QFile::encodeName(QFileInfo(named).path());
    const int fd = ::open(folder.constData(), O_RDONLY | O_DIRECTORY | O_CLOEXEC);
    const bool synced = fd >= 0 && syncToDisk(fd);
    if (fd >= 0) {
        ::close(fd);
    }
    return kept && synced;
}
#endif

// A new key on the disk before it has its name, as what it encrypts is kept
// as soon as it's made: else a crash may leave the name with nothing. Only
// the user can read it, never others meanwhile.
bool keepKey(const QString &named)
{
    QFile made(named + QLatin1Char('.') + QString::number(QCoreApplication::applicationPid()));
    // Left by a start that crashed.
    made.remove();
    quint32 key[32 / sizeof(quint32)];
    QRandomGenerator::system()->fillRange(key);
    const bool written = made.open(QIODevice::NewOnly, QFileDevice::ReadOwner | QFileDevice::WriteOwner)
        && made.write(reinterpret_cast<const char *>(key), sizeof key) == qint64(sizeof key) && made.flush()
        && syncToDisk(made.handle());
    made.close();
    // Only if no other start made one meanwhile, whose key may be in use.
    const bool kept = written && nameFile(made.fileName(), named);
    made.remove();
    return kept;
}

} // namespace

extern "C" int hatter_qt_database_key(uint8_t key[32])
{
    QFile file(QString::fromUtf8(hatter_qt_files_dir()) + QStringLiteral("/database.key"));
    if (!file.exists() && !keepKey(file.fileName())) {
        return 0;
    }
    if (!file.open(QIODevice::ReadOnly)) {
        return 0;
    }
    const QByteArray kept = file.readAll();
    if (kept.size() != 32) {
        return 0;
    }
    memcpy(key, kept.constData(), 32);
    return 1;
}
