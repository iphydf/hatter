/*
 * Android implementation of the location (GPS) bridge callbacks.
 *
 * Uses JNI to call the static Activity.locationUpdates(), which starts or
 * stops updates on the main/UI thread. Compiled by NDK clang, not cabal.
 *
 * Starting and stopping may be called from any thread.
 */

#include <android/log.h>
#include "Hatter.h"
#include "JniBridge.h"
#include "LocationBridge.h"
#include "jni_helpers.h"

#define LOG_TAG "LocationBridge"
#define LOGI(...) __android_log_print(ANDROID_LOG_INFO, LOG_TAG, __VA_ARGS__)

/* ---- Global state (set on the UI thread during setup) ---- */
static jclass   g_activity_class = NULL;  /* global ref, kept for good */
static void    *g_haskell_ctx    = NULL;  /* stored for async JNI callback */

/* ---- Location bridge implementations ---- */

static void location_updates(int on)
{
    LOGI("location_updates(%d)", on);
    CALL_JAVA(g_activity_class, "locationUpdates", java_boolean(on));
}

static void android_location_start_updates(void *ctx)
{
    g_haskell_ctx = ctx;
    location_updates(1);
}

static void android_location_stop_updates(void)
{
    location_updates(0);
}

/* ---- Public API ---- */

/*
 * Set up the Android location bridge. Called from jni_bridge.c
 * during renderUI (after the Activity is available).
 */
void setup_android_location_bridge(JNIEnv *env, jobject activity, void *haskellCtx)
{
    g_haskell_ctx = haskellCtx;

    /* Only the class: another thread may be calling through it while a
     * recreated activity sets the bridge up again, so it is never replaced
     * or deleted. */
    if (g_activity_class) {
        return;
    }
    g_activity_class = (*env)->NewGlobalRef(env, (*env)->GetObjectClass(env, activity));

    location_register_impl(android_location_start_updates,
                           android_location_stop_updates);

    LOGI("Android location bridge initialized");
}

/* ---- JNI callback from Java location result ---- */

JNIEXPORT void JNICALL
JNI_METHOD(onLocationResult)(JNIEnv *env, jobject thiz,
                              jdouble lat, jdouble lon,
                              jdouble alt, jdouble acc)
{
    LOGI("onLocationResult(lat=%f, lon=%f, alt=%f, acc=%f)", lat, lon, alt, acc);
    haskellOnLocationUpdate(g_haskell_ctx, (double)lat, (double)lon,
                            (double)alt, (double)acc);
}
