/*
 * Android implementation of the call audio bridge.
 *
 * We call static methods of HatterCallAudio with the Application. This works in any
 * thread and without an activity.
 */

#include "CallAudioBridge.h"
#include "jni_helpers.h"

static jclass g_class = NULL;

/* Set before recording starts and cleared after it stopped. */
static call_audio_frame_cb g_on_frame = NULL;
static call_audio_routes_cb g_on_routes = NULL;

static void start(int rate, int frame_samples, int speaker,
                  call_audio_frame_cb on_frame, call_audio_routes_cb on_routes)
{
    g_on_frame = on_frame;
    g_on_routes = on_routes;
    CALL_JAVA(g_class, "start", java_context(), java_int(rate), java_int(frame_samples), java_boolean(speaker));
}

static void stop(void)
{
    CALL_JAVA(g_class, "stop", java_context());
    g_on_frame = NULL;
    g_on_routes = NULL;
}

static int play(int rate, int channels, const int16_t *samples, int count)
{
    return CALL_JAVA_RETURNING(JAVA_INT, g_class, "play", java_int(rate), java_int(channels),
                               java_shorts(samples, count)).number;
}

static int latency(void) { return CALL_JAVA_RETURNING(JAVA_INT, g_class, "latency").number; }
static void route(int route) { CALL_JAVA(g_class, "route", java_context(), java_int(route)); }
static void tone(int tone) { CALL_JAVA(g_class, "tone", java_context(), java_int(tone)); }

/* Each recorded frame, from HatterCallAudio's recording thread. */
JNIEXPORT void JNICALL
Java_me_jappie_hatter_HatterCallAudio_onFrame(JNIEnv *env, jclass cls, jshortArray pcm, jint count)
{
    (void)cls;
    call_audio_frame_cb on_frame = g_on_frame;
    if (on_frame == NULL) {
        return;
    }
    jshort *samples = (*env)->GetShortArrayElements(env, pcm, NULL);
    if (samples == NULL) {
        return;
    }
    on_frame(samples, count);
    (*env)->ReleaseShortArrayElements(env, pcm, samples, JNI_ABORT);
}

/* The routes, from HatterCallAudio while the call's audio goes. */
JNIEXPORT void JNICALL
Java_me_jappie_hatter_HatterCallAudio_onRoutes(JNIEnv *env, jclass cls, jint route, jint available)
{
    (void)env;
    (void)cls;
    call_audio_routes_cb on_routes = g_on_routes;
    if (on_routes != NULL) {
        on_routes(route, available);
    }
}

/* Set up the bridge. Called from JNI_OnLoad. */
void setup_android_call_audio_bridge(JNIEnv *env)
{
    static const CallAudioBridge bridge = {
        .start = start,
        .stop = stop,
        .play = play,
        .latency = latency,
        .route = route,
        .tone = tone,
    };
    g_class = hatter_java_class(env, "me/jappie/hatter/HatterCallAudio");
    call_audio_register_impl(&bridge);
}
