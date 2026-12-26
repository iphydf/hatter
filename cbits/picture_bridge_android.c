/*
 * Android implementation of the picture bridge: HatterPictures decodes, on
 * whichever thread asks.
 */

#include <arpa/inet.h>

#include "PictureBridge.h"
#include "jni_helpers.h"

static jclass g_class = NULL;

static uint8_t *pixels(const char *path, int32_t max_pixels, int32_t *width, int32_t *height)
{
    /* Width and height, big-endian, then the pixels. */
    const JavaResult result = CALL_JAVA_RETURNING(JAVA_BYTES, g_class, "pixels", java_text(path), java_int(max_pixels));
    if (result.bytes != NULL) {
        const uint32_t *head = (const uint32_t *)result.bytes;
        *width = (int32_t)ntohl(head[0]);
        *height = (int32_t)ntohl(head[1]);
        memmove(result.bytes, result.bytes + 8, (size_t)result.length - 8);
    }
    return (uint8_t *)result.bytes;
}

static int32_t shrink(const char *path, const char *out, int32_t longest)
{
    return CALL_JAVA_RETURNING(JAVA_INT, g_class, "shrink", java_text(path), java_text(out), java_int(longest)).number;
}

/* Set up the bridge. Called from JNI_OnLoad. */
void setup_android_picture_bridge(JNIEnv *env)
{
    g_class = hatter_java_class(env, "me/jappie/hatter/HatterPictures");
    picture_register_impl(pixels, shrink);
}
