/*
 * Registers the functions of the terminal, because Haskell can't fill a C struct.
 * There are no functions for nodes. The terminal draws the widgets itself.
 */

#define _GNU_SOURCE

#include <locale.h>
#include <stddef.h>
#include <wchar.h>
#ifdef __APPLE__
#include <xlocale.h>
#endif

#include "NotificationBridge.h"
#include "UIBridge.h"

static UIBridgeCallbacks g_callbacks;

void hatter_terminal_register_ui(
    int32_t (*dark_mode)(void),
    int32_t (*clock24)(void),
    void (*copy_text)(const char *),
    void (*pick_file)(const char *, const char *),
    void (*pick_files)(const char *, const char *),
    void (*pick_picture)(const int32_t *, int32_t, int32_t),
    void (*save_file)(const char *, const char *, const char *),
    void (*open_file)(const char *, const char *),
    void (*open_uri)(const char *),
    int32_t (*image_size)(const char *, int32_t *, int32_t *))
{
    g_callbacks.darkMode = dark_mode;
    g_callbacks.clock24 = clock24;
    g_callbacks.copyText = copy_text;
    g_callbacks.pickFile = pick_file;
    g_callbacks.pickFiles = pick_files;
    g_callbacks.pickPicture = pick_picture;
    g_callbacks.saveFile = save_file;
    g_callbacks.openFile = open_file;
    g_callbacks.openUri = open_uri;
    g_callbacks.imageSize = image_size;
    ui_register_callbacks(&g_callbacks);
}

void hatter_terminal_register_notifications(
    void (*show)(const char *, const char *, const char *, const char *, const char *, int, int),
    void (*cancel)(const char *),
    void (*status)(const char *))
{
    static NotificationBridge bridge;
    bridge.show = show;
    bridge.cancel = cancel;
    bridge.status = status;
    notification_register_impl(&bridge);
}

/* Get the number of columns that terminals use for a character, or -1 for
 * control characters and unknown ones. The user's locale doesn't matter,
 * because we always send UTF-8. */
int hatter_terminal_width(int character)
{
    static locale_t utf8;
    if (utf8 == NULL) {
        utf8 = newlocale(LC_CTYPE_MASK, "C.UTF-8", NULL);
    }
    locale_t users = uselocale(utf8);
    int width = wcwidth(character);
    uselocale(users);
    return width;
}
