/*
 * Android implementation of the UI bridge.
 *
 * HatterViews makes and changes the views. HatterTheme has the colours and
 * HatterFiles the files. Haskell calls all of this on the main thread.
 */

#include <android/log.h>
#include <stdlib.h>
#include <string.h>

#include "UIBridge.h"
#include "jni_helpers.h"

#define LOGI(...) __android_log_print(ANDROID_LOG_INFO, "UIBridge", __VA_ARGS__)

static jclass g_views = NULL;
static jclass g_theme = NULL;
static jclass g_files = NULL;
static jclass g_pictures = NULL;
static jclass g_activity = NULL;

static int32_t create_node(int32_t type)
{
    return CALL_JAVA_RETURNING(JAVA_INT, g_views, "create", java_int(type)).number;
}

static void set_str_prop(int32_t node, int32_t prop, const char *value)
{
    CALL_JAVA(g_views, "setText", java_int(node), java_int(prop), java_text(value));
}

static void set_num_prop(int32_t node, int32_t prop, double value)
{
    CALL_JAVA(g_views, "setNumber", java_int(node), java_int(prop), java_double(value));
}

static void set_image_data(int32_t node, const uint8_t *data, int32_t length)
{
    CALL_JAVA(g_views, "setImageData", java_int(node), java_bytes(data, length));
}

static void set_handler(int32_t node, int32_t event, int32_t callback)
{
    CALL_JAVA(g_views, "setHandler", java_int(node), java_int(event), java_int(callback));
}

static void add_child(int32_t parent, int32_t child, int32_t index)
{
    CALL_JAVA(g_views, "add", java_int(parent), java_int(child), java_int(index));
}

static void remove_child(int32_t parent, int32_t child)
{
    CALL_JAVA(g_views, "remove", java_int(parent), java_int(child));
}

static void destroy_node(int32_t node) { CALL_JAVA(g_views, "destroy", java_int(node)); }

static void set_root(int32_t node)
{
    CALL_JAVA(g_views, "setRoot", java_int(node));
    LOGI("setRoot(node=%d)", node);
}

static void clear(void)
{
    CALL_JAVA(g_views, "clear");
    LOGI("clear()");
}

static int32_t dark_mode(void) { return CALL_JAVA_RETURNING(JAVA_BOOLEAN, g_theme, "isNight").number; }

static int32_t clock24(void)
{
    return CALL_JAVA_RETURNING(JAVA_BOOLEAN, g_theme, "is24HourClock", java_context()).number;
}

/* Copy the numbers that Java returned. Returns 0 if Java returned null. */
static int32_t copy_numbers(JavaResult result, void *out, size_t size)
{
    const int32_t complete = (size_t)result.length == size;
    if (complete) {
        memcpy(out, result.bytes, size);
    }
    free(result.bytes);
    return complete;
}

static int32_t system_colors(uint32_t *colors)
{
    return copy_numbers(CALL_JAVA_RETURNING(JAVA_BYTES, g_theme, "colours"), colors, UI_COLOR_COUNT * sizeof *colors);
}

static int32_t system_fonts(double *sizes)
{
    return copy_numbers(CALL_JAVA_RETURNING(JAVA_BYTES, g_theme, "textSizes"), sizes, UI_FONT_COUNT * sizeof *sizes);
}

static int32_t image_size(const char *path, int32_t *width, int32_t *height)
{
    int32_t size[2];
    if (!copy_numbers(CALL_JAVA_RETURNING(JAVA_BYTES, g_pictures, "size", java_text(path)), size, sizeof size)) {
        return 0;
    }
    *width = size[0];
    *height = size[1];
    return 1;
}

static void copy_text(const char *text) { CALL_JAVA(g_activity, "copyText", java_text(text)); }

static void pick_file(const char *purpose, const char *mime_type)
{
    CALL_JAVA(g_files, "pick", java_text(purpose), java_text(mime_type), java_boolean(0));
}

static void pick_files(const char *purpose, const char *mime_type)
{
    CALL_JAVA(g_files, "pick", java_text(purpose), java_text(mime_type), java_boolean(1));
}

static void pick_picture(const int32_t *sides, int32_t count, int32_t limit)
{
    CALL_JAVA(g_files, "pickPicture", java_bytes((const uint8_t *)sides, count * (int)sizeof *sides),
              java_int(limit));
}

static void save_file(const char *path, const char *name, const char *mime_type)
{
    CALL_JAVA(g_files, "save", java_text(path), java_text(name), java_text(mime_type));
}

static void capture_picture(const char *purpose) { CALL_JAVA(g_files, "capture", java_text(purpose)); }
static void open_file(const char *path, const char *name) { CALL_JAVA(g_files, "open", java_text(path), java_text(name)); }
static void open_uri(const char *uri) { CALL_JAVA(g_files, "openUri", java_text(uri)); }

/* Set up the bridge. Called from JNI_OnLoad. */
void setup_android_ui_bridge(JNIEnv *env)
{
    static UIBridgeCallbacks callbacks = {
        .createNode = create_node,
        .setStrProp = set_str_prop,
        .setNumProp = set_num_prop,
        .setImageData = set_image_data,
        .setHandler = set_handler,
        .addChild = add_child,
        .removeChild = remove_child,
        .destroyNode = destroy_node,
        .setRoot = set_root,
        .clear = clear,
        .darkMode = dark_mode,
        .copyText = copy_text,
        .pickFile = pick_file,
        .openFile = open_file,
        .clock24 = clock24,
        .openUri = open_uri,
        .pickFiles = pick_files,
        .capturePicture = capture_picture,
        .pickPicture = pick_picture,
        .saveFile = save_file,
        .imageSize = image_size,
        .systemColors = system_colors,
        .systemFonts = system_fonts,
    };
    g_views = hatter_java_class(env, "me/jappie/hatter/HatterViews");
    g_theme = hatter_java_class(env, "me/jappie/hatter/HatterTheme");
    g_files = hatter_java_class(env, "me/jappie/hatter/HatterFiles");
    g_pictures = hatter_java_class(env, "me/jappie/hatter/HatterPictures");
    g_activity = hatter_java_class(env, "me/jappie/hatter/HatterActivity");
    ui_register_callbacks(&callbacks);
    LOGI("Android UI bridge initialized");
}
