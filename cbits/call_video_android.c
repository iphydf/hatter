/*
 * Android implementation of the call video bridge.
 *
 * We call static methods of HatterCallVideo. This works in any thread and without an
 * activity.
 */

#include "CallVideoBridge.h"
#include "jni_helpers.h"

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
    CALL_JAVA(g_class, "show", java_text(key), java_int(width), java_int(height), java_bytes(i420, length));
}

/* Each camera frame, from HatterCallVideo's camera thread. */
JNIEXPORT void JNICALL
Java_me_jappie_hatter_HatterCallVideo_onFrame(JNIEnv *env, jclass cls, jbyteArray i420, jint width, jint height)
{
    (void)cls;
    call_video_frame_cb on_frame = g_on_frame;
    if (on_frame == NULL) {
        return;
    }
    jsize length = (*env)->GetArrayLength(env, i420);
    jbyte *bytes = (*env)->GetByteArrayElements(env, i420, NULL);
    if (bytes == NULL) {
        return;
    }
    on_frame((const uint8_t *)bytes, length, width, height);
    (*env)->ReleaseByteArrayElements(env, i420, bytes, JNI_ABORT);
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
