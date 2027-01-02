/*
 * Android implementation of the redraw bridge.
 *
 * Uses JNI to call the static Activity.requestRedraw(), which runs
 * renderUI() on the main/UI thread for the activity alive then.
 * Compiled by NDK clang, not cabal.
 *
 * request_redraw() may be called from any thread (e.g. a Haskell
 * background thread doing network sync). The Java side ensures
 * the actual rendering happens on the UI thread.
 */

#include <android/log.h>
#include "RedrawBridge.h"
#include "jni_helpers.h"

#define LOG_TAG "RedrawBridge"
#define LOGI(...) __android_log_print(ANDROID_LOG_INFO, LOG_TAG, __VA_ARGS__)

/* Each redraw asked for, only when asked for (see hatter_debug_logs). As info,
 * like the UI bridge's. */
static int g_log_requests;

static jclass g_activity_class = NULL; /* global ref, kept for good */

/* ---- Redraw bridge implementation ---- */

static void android_request_redraw(void *ctx)
{
    if (g_log_requests) {
        LOGI("request_redraw()");
    }
    CALL_JAVA(g_activity_class, "requestRedraw");
}

/* ---- Public API ---- */

/*
 * Set up the Android redraw bridge. Called from jni_bridge.c
 * during renderUI (after the Activity is available).
 */
void setup_android_redraw_bridge(JNIEnv *env, jobject activity, void *haskellCtx)
{
    /* Only the class: a background thread may be calling through it while
     * a recreated activity sets the bridge up again, so it is never
     * replaced or deleted. */
    if (g_activity_class) {
        return;
    }
    g_activity_class = (*env)->NewGlobalRef(env, (*env)->GetObjectClass(env, activity));
    g_log_requests = hatter_debug_logs(LOG_TAG);
    redraw_register_impl(android_request_redraw);

    LOGI("Android redraw bridge initialized");
}
