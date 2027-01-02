/*
 * JNI bridge between Android Java and Haskell FFI exports.
 *
 * This file is compiled by NDK clang (not cabal), and linked into
 * libhatter.so alongside the Haskell static library.
 *
 * The Java package name is controlled by -DJNI_PACKAGE at compile time;
 * see include/JniBridge.h for defaults.
 */

#include <jni.h>
#include <stdarg.h>
#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <android/log.h>
#include "HsFFI.h"
#include "Hatter.h"
#include "JniBridge.h"
#include "jni_helpers.h"

/* Deduplicate registerForeignExports to prevent OOM on armv7a.
 *
 * When --whole-archive pulls in GHC boot libraries, duplicate .init_array
 * entries can cause registerForeignExports to be called twice with the
 * same ForeignExportsList struct.  The second call creates a self-referencing
 * linked list (struct->next = &struct).  processForeignExports then loops
 * infinitely, calling getStablePtr billions of times and doubling
 * enlargeStablePtrTable until the 32-bit address space is exhausted.
 *
 * Linked via -Wl,--wrap=registerForeignExports (unconditional in lib.nix).
 *
 * See: https://github.com/jappeace/hatter/issues/163
 */
struct ForeignExportsList {
    struct ForeignExportsList *next;
    int n_entries;
    void *exports[];
};

extern void __real_registerForeignExports(struct ForeignExportsList *exports);

static struct ForeignExportsList *g_seen_fexports[64];
static int g_seen_fexports_count = 0;

void __wrap_registerForeignExports(struct ForeignExportsList *exports) {
    for (int i = 0; i < g_seen_fexports_count; i++) {
        if (g_seen_fexports[i] == exports) {
            __android_log_print(ANDROID_LOG_WARN, "HatterInit",
                "registerForeignExports: duplicate struct %p — skipping",
                (void*)exports);
            return;
        }
    }
    if (g_seen_fexports_count < 64) {
        g_seen_fexports[g_seen_fexports_count++] = exports;
    }
    __real_registerForeignExports(exports);
}

/* These bridges don't need an activity. */
extern void setup_android_notification_bridge(JNIEnv *env);
extern void setup_android_push_bridge(JNIEnv *env);
extern void setup_android_call_audio_bridge(JNIEnv *env);
extern void setup_android_picture_bridge(JNIEnv *env);
extern void setup_android_call_video_bridge(JNIEnv *env);
extern void setup_android_ui_bridge(JNIEnv *env);

/* Android permission bridge (from permission_bridge_android.c) */
extern void setup_android_permission_bridge(JNIEnv *env, jobject activity, void *haskellCtx);

/* Android secure storage bridge (from secure_storage_android.c) */
extern void setup_android_secure_storage_bridge(JNIEnv *env, jobject activity, void *haskellCtx);

/* Android BLE bridge (from ble_bridge_android.c) */
extern void setup_android_ble_bridge(JNIEnv *env, jobject activity, void *haskellCtx);

/* Android dialog bridge (from dialog_bridge_android.c) */
extern void setup_android_dialog_bridge(JNIEnv *env, jobject activity, void *haskellCtx);

/* Android location bridge (from location_bridge_android.c) */
extern void setup_android_location_bridge(JNIEnv *env, jobject activity, void *haskellCtx);

/* Android auth session bridge (from auth_session_android.c) */
extern void setup_android_auth_session_bridge(JNIEnv *env, jobject activity, void *haskellCtx);

/* Android camera bridge (from camera_bridge_android.c) */
extern void setup_android_camera_bridge(JNIEnv *env, jobject activity, void *haskellCtx);
/* Android bottom sheet bridge (from bottom_sheet_android.c) */
extern void setup_android_bottom_sheet_bridge(JNIEnv *env, jobject activity, void *haskellCtx);

/* Android HTTP bridge (from http_bridge_android.c) */
extern void setup_android_http_bridge(JNIEnv *env, jobject activity, void *haskellCtx);

/* Android network status bridge (from network_status_android.c) */
extern void setup_android_network_status_bridge(JNIEnv *env, jobject activity, void *haskellCtx);

/* Android animation bridge (from animation_bridge_android.c) */
extern void setup_android_animation_bridge(JNIEnv *env, jobject activity, void *haskellCtx);

/* Android redraw bridge (from redraw_bridge_android.c) */
extern void setup_android_redraw_bridge(JNIEnv *env, jobject activity, void *haskellCtx);

/* Android platform sign-in bridge (from platform_sign_in_android.c) */
extern void setup_android_platform_sign_in_bridge(JNIEnv *env, jobject activity, void *haskellCtx);

/* The runtime's messages, as an uncaught exception's, which it writes to
 * stderr, where Android keeps nothing of an app's. */
typedef void RtsMsgFunction(const char *format, va_list args);
extern RtsMsgFunction *errorMsgFn;
extern RtsMsgFunction *fatalInternalErrorFn;

static void log_rts_error(const char *format, va_list args)
{
    __android_log_vprint(ANDROID_LOG_ERROR, "Hatter", format, args);
}

/* Set by the app's build, like iOS passes its own to hatter_hs_init. */
#ifndef HATTER_RTS_OPTS
#define HATTER_RTS_OPTS NULL
#endif

/* Opaque Haskell context pointer, created during JNI_OnLoad */
static void *g_haskell_ctx = NULL;

/* Set the screen density, width and height from a Resources object. */
static void
set_display_metrics(JNIEnv *env, jobject resources)
{
    static char densityBuf[32];
    static char widthBuf[32];
    static char heightBuf[32];

    jclass resourcesClass = (*env)->FindClass(env, "android/content/res/Resources");
    jmethodID getDisplayMetrics = (*env)->GetMethodID(env, resourcesClass,
        "getDisplayMetrics", "()Landroid/util/DisplayMetrics;");
    jobject metrics = (*env)->CallObjectMethod(env, resources, getDisplayMetrics);
    jclass dmClass = (*env)->FindClass(env, "android/util/DisplayMetrics");

    snprintf(densityBuf, sizeof(densityBuf), "%.2f",
        (*env)->GetFloatField(env, metrics, (*env)->GetFieldID(env, dmClass, "density", "F")));
    setDeviceScreenDensity(densityBuf);
    snprintf(widthBuf, sizeof(widthBuf), "%d",
        (*env)->GetIntField(env, metrics, (*env)->GetFieldID(env, dmClass, "widthPixels", "I")));
    setDeviceScreenWidth(widthBuf);
    snprintf(heightBuf, sizeof(heightBuf), "%d",
        (*env)->GetIntField(env, metrics, (*env)->GetFieldID(env, dmClass, "heightPixels", "I")));
    setDeviceScreenHeight(heightBuf);

    (*env)->DeleteLocalRef(env, dmClass);
    (*env)->DeleteLocalRef(env, metrics);
    (*env)->DeleteLocalRef(env, resourcesClass);
}

static jclass g_database_key = NULL;

static int android_database_key(unsigned char *out)
{
    const JavaResult key = CALL_JAVA_RETURNING(JAVA_BYTES, g_database_key, "get", java_context());
    const int ok = key.length == 32;
    if (ok) {
        memcpy(out, key.bytes, 32);
    }
    free(key.bytes);
    return ok;
}

JNIEXPORT jint JNICALL
JNI_OnLoad(JavaVM *vm, void *reserved)
{
    errorMsgFn = log_rts_error;
    fatalInternalErrorFn = log_rts_error;
    hatter_hs_init(HATTER_RTS_OPTS);

    /* Pre-haskellRunMain platform init: set globals that Haskell code may
       read immediately (e.g. in startMobileApp callbacks). */
    {
        JNIEnv *env;
        (*vm)->GetEnv(vm, (void**)&env, JNI_VERSION_1_6);
        hatter_java_init(vm, env);

        /* Locale: Locale.getDefault().toLanguageTag() (static, no context needed) */
        jclass localeClass = (*env)->FindClass(env, "java/util/Locale");
        jmethodID getDefault = (*env)->GetStaticMethodID(env, localeClass,
            "getDefault", "()Ljava/util/Locale;");
        jobject locale = (*env)->CallStaticObjectMethod(env, localeClass, getDefault);
        jmethodID toLanguageTag = (*env)->GetMethodID(env, localeClass,
            "toLanguageTag", "()Ljava/lang/String;");
        jstring jtag = (*env)->CallObjectMethod(env, locale, toLanguageTag);
        const char *ctag = (*env)->GetStringUTFChars(env, jtag, NULL);
        setSystemLocale(strdup(ctag));
        (*env)->ReleaseStringUTFChars(env, jtag, ctag);

        /* Files dir: ActivityThread.currentApplication().getFilesDir().
           The Application exists before any Activity, so this is available
           during JNI_OnLoad (called from System.loadLibrary). */
        jobject app = hatter_application;
        if (app) {
            jclass ctxClass = (*env)->FindClass(env, "android/content/Context");
            jmethodID getFilesDir = (*env)->GetMethodID(env, ctxClass,
                "getFilesDir", "()Ljava/io/File;");
            jobject filesDir = (*env)->CallObjectMethod(env, app, getFilesDir);
            if (filesDir) {
                jclass fileClass = (*env)->FindClass(env, "java/io/File");
                jmethodID getAbsPath = (*env)->GetMethodID(env, fileClass,
                    "getAbsolutePath", "()Ljava/lang/String;");
                jstring jpath = (*env)->CallObjectMethod(env, filesDir, getAbsPath);
                const char *cpath = (*env)->GetStringUTFChars(env, jpath, NULL);
                setAppFilesDir(strdup(cpath));
                (*env)->ReleaseStringUTFChars(env, jpath, cpath);
            }
        }

        /* Register this here, because a service can start the app without an
           activity. */
        g_database_key = hatter_java_class(env, "me/jappie/hatter/HatterDatabaseKey");
        database_key_register_impl(android_database_key);

        /* Device info: Build.MODEL */
        {
            jclass buildClass = (*env)->FindClass(env, "android/os/Build");
            jfieldID modelField = (*env)->GetStaticFieldID(env, buildClass,
                "MODEL", "Ljava/lang/String;");
            jstring jmodel = (*env)->GetStaticObjectField(env, buildClass, modelField);
            const char *cmodel = (*env)->GetStringUTFChars(env, jmodel, NULL);
            setDeviceModel(strdup(cmodel));
            (*env)->ReleaseStringUTFChars(env, jmodel, cmodel);
        }

        /* Device info: the name the user gave the device in the system
           settings (Settings.Global "device_name"). Not every device has
           one, and then the model stands in. */
        if (app) {
            jclass ctxClass = (*env)->FindClass(env, "android/content/Context");
            jmethodID getResolver = (*env)->GetMethodID(env, ctxClass,
                "getContentResolver", "()Landroid/content/ContentResolver;");
            jobject resolver = (*env)->CallObjectMethod(env, app, getResolver);
            jclass globalClass = (*env)->FindClass(env, "android/provider/Settings$Global");
            jmethodID getString = (*env)->GetStaticMethodID(env, globalClass, "getString",
                "(Landroid/content/ContentResolver;Ljava/lang/String;)Ljava/lang/String;");
            jstring jkeyName = (*env)->NewStringUTF(env, "device_name");
            jstring jname = (*env)->CallStaticObjectMethod(env, globalClass, getString,
                resolver, jkeyName);
            if ((*env)->ExceptionCheck(env)) {
                (*env)->ExceptionClear(env);
                jname = NULL;
            }
            if (jname) {
                const char *cname = (*env)->GetStringUTFChars(env, jname, NULL);
                if (cname[0] != '\0') {
                    setDeviceName(strdup(cname));
                }
                (*env)->ReleaseStringUTFChars(env, jname, cname);
            }
        }

        /* Device info: Build.VERSION.RELEASE */
        {
            jclass versionClass = (*env)->FindClass(env, "android/os/Build$VERSION");
            jfieldID releaseField = (*env)->GetStaticFieldID(env, versionClass,
                "RELEASE", "Ljava/lang/String;");
            jstring jrelease = (*env)->GetStaticObjectField(env, versionClass, releaseField);
            const char *crelease = (*env)->GetStringUTFChars(env, jrelease, NULL);
            setDeviceSystem("Android");
            setDeviceOsVersion(strdup(crelease));
            (*env)->ReleaseStringUTFChars(env, jrelease, crelease);
        }

        /* Device info: DisplayMetrics (density, width, height) */
        {
            jclass resourcesClass = (*env)->FindClass(env, "android/content/res/Resources");
            jmethodID getSystem = (*env)->GetStaticMethodID(env, resourcesClass,
                "getSystem", "()Landroid/content/res/Resources;");
            set_display_metrics(env,
                (*env)->CallStaticObjectMethod(env, resourcesClass, getSystem));
        }

        setup_android_notification_bridge(env);
        setup_android_push_bridge(env);
        setup_android_call_audio_bridge(env);
        setup_android_picture_bridge(env);
        setup_android_call_video_bridge(env);
        setup_android_ui_bridge(env);
    }

    g_haskell_ctx = haskellRunMain();
    haskellLogLocale();
    haskellLogDeviceInfo();

    return JNI_VERSION_1_6;
}

JNIEXPORT void JNICALL
JNI_OnUnload(JavaVM *vm, void *reserved)
{
    hs_exit();
}

/* --- UI bridge JNI methods --- */

JNIEXPORT void JNICALL
JNI_METHOD(renderUI)(JNIEnv *env, jobject thiz)
{
    /* The bridge setups run once per activity: they resolve JNI method
     * IDs, cache the activity, and register callbacks.
     *
     * renderUI() is called both for the initial render and for every
     * subsequent redraw (Activity.requestRedraw -> renderUI).
     *
     * Android recreates the activity in the same process after Back or a
     * rotation, and the views went with the old one. The bridges then take
     * the new activity, and Haskell forgets its views to create them all
     * again. So it does for the first one, as an error may have been rendered
     * before, for a push without an activity. */
    static jobject g_bridges_activity = NULL;
    if (!g_bridges_activity || !(*env)->IsSameObject(env, thiz, g_bridges_activity)) {
        if (g_bridges_activity) {
            (*env)->DeleteGlobalRef(env, g_bridges_activity);
        }
        haskellResetUI(g_haskell_ctx);
        g_bridges_activity = (*env)->NewGlobalRef(env, thiz);
        /* A rotated or resized window comes with a new activity. */
        jclass activityClass = (*env)->GetObjectClass(env, thiz);
        jmethodID getResources = (*env)->GetMethodID(env, activityClass,
            "getResources", "()Landroid/content/res/Resources;");
        set_display_metrics(env, (*env)->CallObjectMethod(env, thiz, getResources));
        setup_android_permission_bridge(env, thiz, g_haskell_ctx);
        setup_android_secure_storage_bridge(env, thiz, g_haskell_ctx);
        setup_android_ble_bridge(env, thiz, g_haskell_ctx);
        setup_android_dialog_bridge(env, thiz, g_haskell_ctx);
        setup_android_location_bridge(env, thiz, g_haskell_ctx);
        setup_android_auth_session_bridge(env, thiz, g_haskell_ctx);
        setup_android_camera_bridge(env, thiz, g_haskell_ctx);
        setup_android_bottom_sheet_bridge(env, thiz, g_haskell_ctx);
        setup_android_http_bridge(env, thiz, g_haskell_ctx);
        setup_android_network_status_bridge(env, thiz, g_haskell_ctx);
        setup_android_animation_bridge(env, thiz, g_haskell_ctx);
        setup_android_redraw_bridge(env, thiz, g_haskell_ctx);
        setup_android_platform_sign_in_bridge(env, thiz, g_haskell_ctx);
    }
    haskellRenderUI(g_haskell_ctx);
}

JNIEXPORT void JNICALL
JNI_METHOD_NAME2(JNI_PACKAGE, HatterViews, onEvent)(JNIEnv *env, jclass clazz, jint callbackId)
{
    haskellOnUIEvent(g_haskell_ctx, callbackId);
}

JNIEXPORT void JNICALL
JNI_METHOD_NAME2(JNI_PACKAGE, HatterViews, onTextChange)(JNIEnv *env, jclass clazz, jint callbackId, jbyteArray jtext)
{
    char *text = hatter_bytes(env, jtext);
    haskellOnUITextChange(g_haskell_ctx, callbackId, text);
    free(text);
}

/* Where a list is, by Hatter.Action.ListPosition's number. */
JNIEXPORT void JNICALL
JNI_METHOD_NAME2(JNI_PACKAGE, HatterList, onScrolled)(JNIEnv *env, jclass clazz, jint callbackId, jint position)
{
    haskellOnUIScroll(g_haskell_ctx, callbackId, position);
}

/* Lifecycle JNI callbacks */
JNIEXPORT void JNICALL
JNI_METHOD(onLifecycleCreate)(JNIEnv *env, jobject thiz)
{
    haskellOnLifecycle(g_haskell_ctx, LIFECYCLE_CREATE);
}

JNIEXPORT void JNICALL
JNI_METHOD(onLifecycleStart)(JNIEnv *env, jobject thiz)
{
    haskellOnLifecycle(g_haskell_ctx, LIFECYCLE_START);
}

JNIEXPORT void JNICALL
JNI_METHOD(onLifecycleResume)(JNIEnv *env, jobject thiz)
{
    haskellOnLifecycle(g_haskell_ctx, LIFECYCLE_RESUME);
}

JNIEXPORT void JNICALL
JNI_METHOD(onLifecyclePause)(JNIEnv *env, jobject thiz)
{
    haskellOnLifecycle(g_haskell_ctx, LIFECYCLE_PAUSE);
}

JNIEXPORT void JNICALL
JNI_METHOD(onLifecycleStop)(JNIEnv *env, jobject thiz)
{
    haskellOnLifecycle(g_haskell_ctx, LIFECYCLE_STOP);
}

JNIEXPORT void JNICALL
JNI_METHOD(onLifecycleDestroy)(JNIEnv *env, jobject thiz)
{
    haskellOnLifecycle(g_haskell_ctx, LIFECYCLE_DESTROY);
}

JNIEXPORT jboolean JNICALL
JNI_METHOD(onBackPressedNative)(JNIEnv *env, jobject thiz)
{
    return haskellOnBack(g_haskell_ctx) ? JNI_TRUE : JNI_FALSE;
}

JNIEXPORT void JNICALL
JNI_METHOD(onNotificationOpenedNative)(JNIEnv *env, jobject thiz, jbyteArray jkey)
{
    char *key = hatter_bytes(env, jkey);
    haskellOnNotificationOpened(g_haskell_ctx, key);
    free(key);
}

/* Pass a button of a call notification to Haskell: 0 answers, 1 declines and 2
 * hangs up. Any thread can call this. */
JNIEXPORT void JNICALL
JNI_METHOD_NAME2(JNI_PACKAGE, HatterNotifications, onCallButton)(JNIEnv *env, jclass clazz, jbyteArray jkey, jint button)
{
    char *key = hatter_bytes(env, jkey);
    haskellOnCallButton(g_haskell_ctx, key, button);
    free(key);
}

/* Pass a push app's broadcast to Haskell. kind is one of PUSH_*. */
JNIEXPORT void JNICALL
JNI_METHOD_NAME2(JNI_PACKAGE, HatterPush, onPush)(JNIEnv *env, jclass clazz, jint kind, jbyteArray jtoken,
                                                   jbyteArray jtext, jbyteArray jmessage)
{
    char *token = hatter_bytes(env, jtoken);
    char *text = hatter_bytes(env, jtext);
    char *message = hatter_bytes(env, jmessage);
    haskellOnPush(g_haskell_ctx, kind, token, text, (const uint8_t *)message, (*env)->GetArrayLength(env, jmessage));
    free(token);
    free(text);
    free(message);
}

/* Render a lazy column's item at the position into a row: the row given
 * (0 for none) or a new one, or 0 for nothing to show. */
JNIEXPORT jint JNICALL
JNI_METHOD_NAME2(JNI_PACKAGE, HatterList, bindRow)(JNIEnv *env, jclass clazz, jint listId, jint rowId, jint position)
{
    return haskellOnLazyBind(g_haskell_ctx, listId, rowId, position);
}

/* The key of a lazy column's item, as the adapter's stable ID for it. */
JNIEXPORT jlong JNICALL
JNI_METHOD_NAME2(JNI_PACKAGE, HatterList, itemKey)(JNIEnv *env, jclass clazz, jint listId, jint position)
{
    return haskellLazyItemKey(g_haskell_ctx, listId, position);
}

/* Get the shape of a lazy column item for the adapter's view type. */
JNIEXPORT jlong JNICALL
JNI_METHOD_NAME2(JNI_PACKAGE, HatterList, itemShape)(JNIEnv *env, jclass clazz, jint listId, jint position)
{
    return haskellLazyItemShape(g_haskell_ctx, listId, position);
}

JNIEXPORT void JNICALL
JNI_METHOD_NAME2(JNI_PACKAGE, HatterFiles, onPicturePicked)(JNIEnv *env, jclass clazz, jbyteArray jpng)
{
    char *png = hatter_bytes(env, jpng);
    haskellOnPicturePicked(g_haskell_ctx, (const uint8_t *)png, (*env)->GetArrayLength(env, jpng));
    free(png);
}

/* Pass the copy of a file that the user picked to Haskell. The texts are in
 * UTF-8. */
JNIEXPORT void JNICALL
JNI_METHOD_NAME2(JNI_PACKAGE, HatterFiles, onPicked)(JNIEnv *env, jclass clazz, jbyteArray jpurpose,
                                                     jbyteArray jpath, jbyteArray jname, jlong size)
{
    char *purpose = hatter_bytes(env, jpurpose);
    char *path = hatter_bytes(env, jpath);
    char *name = hatter_bytes(env, jname);
    haskellOnFilePicked(g_haskell_ctx, purpose, path, name, (int64_t)size);
    free(purpose);
    free(path);
    free(name);
}

JNIEXPORT void JNICALL
JNI_METHOD(onLifecycleLowMemory)(JNIEnv *env, jobject thiz)
{
    haskellOnLifecycle(g_haskell_ctx, LIFECYCLE_LOW_MEMORY);
}
