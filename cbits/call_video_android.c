/*
 * Android implementation of the call video bridge.
 *
 * We call static methods of HatterCallVideo. This works in any thread and without an
 * activity. All loops over pixels are here, because they are much slower in Java.
 */

#include "CallVideoBridge.h"
#include "jni_helpers.h"

#include <android/bitmap.h>
#include <stdlib.h>

static jclass g_class = NULL;

/* Set before the camera starts and cleared after it stopped. */
static call_video_frame_cb g_on_frame = NULL;

static void camera_start(int front, call_video_frame_cb on_frame)
{
    g_on_frame = on_frame;
    CALL_JAVA(g_class, "startCamera", java_context(), java_boolean(front));
}

static void camera_stop(void)
{
    CALL_JAVA(g_class, "stopCamera");
    g_on_frame = NULL;
}

static void show(const char *key, int width, int height, const uint8_t *i420, int length)
{
    if (width <= 0 || height <= 0 || length < width * height + 2 * ((width + 1) / 2) * ((height + 1) / 2)) {
        return;
    }
    CALL_JAVA(g_class, "show", java_text(key), java_int(width), java_int(height), java_buffer(i420, length));
}

static inline uint8_t clamped(int value) { return value < 0 ? 0 : value > 255 ? 255 : value; }

/* Convert a frame to RGBA. Video codecs use BT.601 colours. We only need 16 bits, so
 * the compiler can convert many pixels at once. */
static void convert(const uint8_t *i420, int width, int height, uint8_t *rgba, size_t stride)
{
    const int across = (width + 1) / 2;
    const uint8_t *us = i420 + width * height, *vs = us + across * ((height + 1) / 2);
    /* Two rows have the same colours. We add these to the brightness of each pixel. */
    int16_t red[2 * across], green[2 * across], blue[2 * across];
    for (int y = 0; y < height; y++) {
        for (int x = 0; y % 2 == 0 && x < across; x++) {
            const int u = us[y / 2 * across + x] - 128, v = vs[y / 2 * across + x] - 128;
            red[2 * x] = red[2 * x + 1] = 51 * v;
            green[2 * x] = green[2 * x + 1] = -(25 * u + 52 * v) / 2;
            blue[2 * x] = blue[2 * x + 1] = 129 * u / 2;
        }
        uint8_t *out = rgba + y * stride;
        for (int x = 0; x < width; x++) {
            const int16_t light = (uint16_t)(i420[y * width + x] * 149) / 4 - 16 * 149 / 4 + 16;
            out[4 * x] = clamped((int16_t)(light + red[x]) >> 5);
            out[4 * x + 1] = clamped((int16_t)(light + green[x]) >> 5);
            out[4 * x + 2] = clamped((int16_t)(light + blue[x]) >> 5);
            out[4 * x + 3] = 255;
        }
    }
}

/* Draw a frame into a bitmap that has the same size. */
JNIEXPORT void JNICALL
Java_me_jappie_hatter_HatterCallVideo_draw(JNIEnv *env, jclass cls, jobject i420, jobject bitmap)
{
    (void)cls;
    AndroidBitmapInfo info;
    void *pixels;
    if (AndroidBitmap_getInfo(env, bitmap, &info) == ANDROID_BITMAP_RESULT_SUCCESS
        && AndroidBitmap_lockPixels(env, bitmap, &pixels) == ANDROID_BITMAP_RESULT_SUCCESS) {
        convert((*env)->GetDirectBufferAddress(env, i420), (int)info.width, (int)info.height, pixels, info.stride);
        AndroidBitmap_unlockPixels(env, bitmap);
    }
}

/* Copy a plane of an image and turn it clockwise. The next pixel of a row is step bytes
 * away, and the next row is stride bytes away. Returns the end of the copy. */
static uint8_t *turned(uint8_t *out, const uint8_t *plane, int stride, int step, int width, int height, int rotation)
{
    /* Start in the corner that becomes the top left one. */
    if (rotation == 90 || rotation == 180) {
        plane += (height - 1) * stride;
    }
    if (rotation == 180 || rotation == 270) {
        plane += (width - 1) * step;
    }
    const int across = rotation == 90 ? -stride : rotation == 180 ? -step : rotation == 270 ? stride : step;
    const int down = rotation == 90 ? step : rotation == 180 ? -stride : rotation == 270 ? -step : stride;
    const int columns = rotation % 180 == 0 ? width : height, rows = rotation % 180 == 0 ? height : width;
    for (int row = 0; row < rows; row++) {
        for (int column = 0; column < columns; column++) {
            *out++ = plane[row * down + column * across];
        }
    }
    return out;
}

/* HatterCallVideo calls this on the camera thread for each image. U and V have the same
 * stride and step. */
JNIEXPORT void JNICALL
Java_me_jappie_hatter_HatterCallVideo_onFrame(JNIEnv *env, jclass cls, jobject y, jint y_stride, jobject u, jobject v,
                                              jint stride, jint step, jint width, jint height, jint rotation)
{
    (void)cls;
    call_video_frame_cb on_frame = g_on_frame;
    const int length = width * height * 3 / 2;
    uint8_t *i420 = on_frame == NULL ? NULL : malloc((size_t)length);
    if (i420 == NULL) {
        return;
    }
    uint8_t *end = turned(i420, (*env)->GetDirectBufferAddress(env, y), y_stride, 1, width, height, rotation);
    end = turned(end, (*env)->GetDirectBufferAddress(env, u), stride, step, width / 2, height / 2, rotation);
    turned(end, (*env)->GetDirectBufferAddress(env, v), stride, step, width / 2, height / 2, rotation);
    const int sideways = rotation % 180 != 0;
    on_frame(i420, length, sideways ? height : width, sideways ? width : height);
    free(i420);
}

/* Set up the bridge. Called from JNI_OnLoad. */
void setup_android_call_video_bridge(JNIEnv *env)
{
    static const CallVideoBridge bridge = {
        .camera_start = camera_start,
        .camera_stop = camera_stop,
        .show = show,
    };
    g_class = hatter_java_class(env, "me/jappie/hatter/HatterCallVideo");
    call_video_register_impl(&bridge);
}
