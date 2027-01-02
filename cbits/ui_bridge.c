/*
 * Platform-agnostic UI bridge dispatcher.
 *
 * Stores a pointer to UIBridgeCallbacks (filled by Android/iOS).
 * Each ui_* function delegates to the corresponding function pointer.
 * When no callbacks are registered (desktop), functions log to stderr
 * and return dummy IDs so that cabal build/test works without native UI.
 */

#include <stdlib.h>
#include "UIBridge.h"
#include "bridge.h"
#ifdef __ANDROID__
#include "jni_helpers.h"
#endif

#define BRIDGE "UIBridge"

static UIBridgeCallbacks *g_impl = NULL;
static int32_t g_stub_next_id = 1;

void ui_register_callbacks(UIBridgeCallbacks *callbacks)
{
    g_impl = callbacks;
}

#ifdef __ANDROID__
int32_t ui_logs_changes(void) { return hatter_debug_logs(BRIDGE); }
int32_t ui_logs_texts(void) { return 0; }
#else
int32_t ui_logs_changes(void) { return getenv("HATTER_LOG_CHANGES") != NULL; }
int32_t ui_logs_texts(void) { return 1; }
#endif

int32_t ui_create_node(int32_t nodeType)
{
    if (g_impl && g_impl->createNode) {
        return g_impl->createNode(nodeType);
    }
    int32_t id = g_stub_next_id++;
    fprintf(stderr, "[UIBridge stub] createNode(type=%d) -> %d\n", nodeType, id);
    return id;
}

void ui_set_str_prop(int32_t nodeId, int32_t propId, const char *value)
{
    CALL_PLATFORM_OR_LOG(setStrProp, (nodeId, propId, value),
                         "setStrProp(node=%d, prop=%d, value=\"%s\")", nodeId, propId, value ? value : "(null)");
}

void ui_set_num_prop(int32_t nodeId, int32_t propId, double value)
{
    CALL_PLATFORM_OR_LOG(setNumProp, (nodeId, propId, value),
                         "setNumProp(node=%d, prop=%d, value=%.2f)", nodeId, propId, value);
}

void ui_set_image_data(int32_t nodeId, const uint8_t *data, int32_t length)
{
    CALL_PLATFORM_OR_LOG(setImageData, (nodeId, data, length), "setImageData(node=%d, %d bytes)", nodeId, length);
}

void ui_set_handler(int32_t nodeId, int32_t eventType, int32_t callbackId)
{
    CALL_PLATFORM_OR_LOG(setHandler, (nodeId, eventType, callbackId),
                         "setHandler(node=%d, event=%d, callback=%d)", nodeId, eventType, callbackId);
}

void ui_add_child(int32_t parentId, int32_t childId, int32_t index)
{
    CALL_PLATFORM_OR_LOG(addChild, (parentId, childId, index), "addChild(parent=%d, child=%d, index=%d)", parentId, childId, index);
}

void ui_remove_child(int32_t parentId, int32_t childId)
{
    CALL_PLATFORM_OR_LOG(removeChild, (parentId, childId), "removeChild(parent=%d, child=%d)", parentId, childId);
}

void ui_destroy_node(int32_t nodeId) { CALL_PLATFORM_OR_LOG(destroyNode, (nodeId), "destroyNode(node=%d)", nodeId); }
void ui_set_root(int32_t nodeId) { CALL_PLATFORM_OR_LOG(setRoot, (nodeId), "setRoot(node=%d)", nodeId); }
void ui_clear(void) { CALL_PLATFORM_OR_LOG(clear, (), "clear()"); }
int32_t ui_dark_mode(void) { return CALL_PLATFORM_OR_DEFAULT(darkMode, (), 0); }
void ui_copy_text(const char *text) { CALL_PLATFORM_OR_LOG(copyText, (text), "copyText(\"%s\")", text); }
void ui_pick_file(const char *purpose, const char *mimeType) { CALL_PLATFORM_OR_LOG(pickFile, (purpose, mimeType), "pickFile(\"%s\")", mimeType); }
int32_t ui_clock24(void) { return CALL_PLATFORM_OR_DEFAULT(clock24, (), 0); }
void ui_pick_files(const char *purpose, const char *mimeType) { CALL_PLATFORM_OR_LOG(pickFiles, (purpose, mimeType), "pickFiles(\"%s\")", mimeType); }
void ui_capture_picture(const char *purpose) { CALL_PLATFORM_OR_LOG(capturePicture, (purpose), "capturePicture()"); }

void ui_pick_picture(const int32_t *sides, int32_t count, int32_t limit)
{
    CALL_PLATFORM_OR_LOG(pickPicture, (sides, count, limit), "pickPicture(%d sides, %d bytes)", count, limit);
}

void ui_save_file(const char *path, const char *name, const char *mimeType)
{
    CALL_PLATFORM_OR_LOG(saveFile, (path, name, mimeType), "saveFile(\"%s\", \"%s\", \"%s\")", path, name, mimeType);
}

int32_t ui_image_size(const char *path, int32_t *width, int32_t *height)
{
    return CALL_PLATFORM_OR_DEFAULT(imageSize, (path, width, height), 0)
        && (int64_t)*width * *height <= UI_PICTURE_MAX_PIXELS;
}

void ui_open_uri(const char *uri) { CALL_PLATFORM_OR_LOG(openUri, (uri), "openUri(\"%s\")", uri); }

void ui_open_file(const char *path, const char *name)
{
    CALL_PLATFORM_OR_LOG(openFile, (path, name), "openFile(\"%s\", \"%s\")", path, name);
}

int32_t ui_system_colors(uint32_t *colors) { return CALL_PLATFORM_OR_DEFAULT(systemColors, (colors), 0); }
int32_t ui_system_fonts(double *sizes) { return CALL_PLATFORM_OR_DEFAULT(systemFonts, (sizes), 0); }
