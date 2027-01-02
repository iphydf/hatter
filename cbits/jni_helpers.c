/*
 * JNI helpers for the Android bridges.
 */

#include "jni_helpers.h"

#include <android/log.h>
#include <pthread.h>
#include <stdio.h>
#include <stdlib.h>
#include <sys/system_properties.h>

#define LOGE(...) __android_log_print(ANDROID_LOG_ERROR, "Hatter", __VA_ARGS__)

jobject hatter_application = NULL;

static JavaVM *g_vm = NULL;

/* Threads that we attached have a value for this key. */
static pthread_key_t g_attached;

/* Detach a thread that we attached. pthread calls this when the thread ends. */
static void detach(void *env)
{
    (void)env;
    (*g_vm)->DetachCurrentThread(g_vm);
}

void hatter_java_init(JavaVM *vm, JNIEnv *env)
{
    g_vm = vm;
    pthread_key_create(&g_attached, detach);

    jclass atClass = (*env)->FindClass(env, "android/app/ActivityThread");
    jmethodID currentApp = (*env)->GetStaticMethodID(env, atClass,
        "currentApplication", "()Landroid/app/Application;");
    hatter_application = (*env)->NewGlobalRef(env, (*env)->CallStaticObjectMethod(env, atClass, currentApp));
}

/* Get the current thread's JNIEnv. A thread stays attached until it ends, because
 * some call Java for each frame of a call. */
static JNIEnv *thread_env(void)
{
    JNIEnv *env = NULL;
    if ((*g_vm)->GetEnv(g_vm, (void **)&env, JNI_VERSION_1_6) == JNI_EDETACHED) {
        if ((*g_vm)->AttachCurrentThread(g_vm, &env, NULL) != JNI_OK) {
            LOGE("AttachCurrentThread failed");
            return NULL;
        }
        pthread_setspecific(g_attached, env);
    }
    return env;
}

/* Logs and clears a Java exception thrown in what: 1 if there was one. */
static int check_exception(JNIEnv *env, const char *what)
{
    if (!(*env)->ExceptionCheck(env)) {
        return 0;
    }
    LOGE("%s: Java exception thrown", what);
    (*env)->ExceptionDescribe(env);
    (*env)->ExceptionClear(env);
    return 1;
}

jclass hatter_java_class(JNIEnv *env, const char *name)
{
    jclass cls = (*env)->FindClass(env, name);
    return check_exception(env, name) ? NULL : (*env)->NewGlobalRef(env, cls);
}

static jbyteArray new_bytes(JNIEnv *env, const void *bytes, jsize length)
{
    jbyteArray array = (*env)->NewByteArray(env, length);
    if (array != NULL) {
        (*env)->SetByteArrayRegion(env, array, 0, length, bytes);
    }
    return array;
}

static jshortArray new_shorts(JNIEnv *env, const void *shorts, jsize count)
{
    jshortArray array = (*env)->NewShortArray(env, count);
    if (array != NULL) {
        (*env)->SetShortArrayRegion(env, array, 0, count, shorts);
    }
    return array;
}

/* Look up a method by name and types. */
static jmethodID look_up(JNIEnv *env, JavaType returns, jclass cls, const char *method,
                         const JavaArgument *arguments, size_t count)
{
    static const char *const signatures[] = {
        [JAVA_VOID] = "V",
        [JAVA_INT] = "I",
        [JAVA_LONG] = "J",
        [JAVA_DOUBLE] = "D",
        [JAVA_BOOLEAN] = "Z",
        [JAVA_BYTES] = "[B",
        [JAVA_SHORTS] = "[S",
        [JAVA_BUFFER] = "Ljava/nio/ByteBuffer;",
        [JAVA_CONTEXT] = "Landroid/content/Context;",
    };
    char signature[128] = "(";
    for (size_t i = 0; i < count; i++) {
        strlcat(signature, signatures[arguments[i].type], sizeof signature);
    }
    strlcat(signature, ")", sizeof signature);
    strlcat(signature, signatures[returns], sizeof signature);
    return (*env)->GetStaticMethodID(env, cls, method, signature);
}

/* Call the method with this ID. This leaves an exception for the caller. */
static JavaResult call(JNIEnv *env, jmethodID id, JavaType returns, jclass cls, const JavaArgument *arguments,
                       size_t count)
{
    JavaResult result = {0};
    jvalue values[count + 1];
    for (size_t i = 0; i < count; i++) {
        const JavaArgument *argument = &arguments[i];
        values[i] = argument->value;
        if (argument->type == JAVA_BYTES) {
            values[i].l = new_bytes(env, argument->elements, argument->count);
        } else if (argument->type == JAVA_SHORTS) {
            values[i].l = new_shorts(env, argument->elements, argument->count);
        } else if (argument->type == JAVA_BUFFER) {
            values[i].l = (*env)->NewDirectByteBuffer(env, (void *)argument->elements, argument->count);
        }
        if ((*env)->ExceptionCheck(env)) {
            return result;
        }
    }
    if (returns == JAVA_INT) {
        result.number = (*env)->CallStaticIntMethodA(env, cls, id, values);
    } else if (returns == JAVA_BOOLEAN) {
        result.number = (*env)->CallStaticBooleanMethodA(env, cls, id, values);
    } else if (returns == JAVA_BYTES) {
        jbyteArray array = (*env)->CallStaticObjectMethodA(env, cls, id, values);
        if (!(*env)->ExceptionCheck(env) && array != NULL) {
            result.bytes = hatter_bytes(env, array);
            result.length = (*env)->GetArrayLength(env, array);
        }
    } else {
        (*env)->CallStaticVoidMethodA(env, cls, id, values);
    }
    return result;
}

JavaResult hatter_call_java(_Atomic(jmethodID) *id, JavaType returns, jclass cls, const char *method,
                            const JavaArgument *arguments, size_t count)
{
    const JavaResult failure = {.failed = 1};
    JNIEnv *env = thread_env();
    if (env == NULL || cls == NULL) {
        return failure;
    }
    if (*id == NULL) {
        *id = look_up(env, returns, cls, method, arguments, count);
    }
    JavaResult result = {0};
    /* This frees the arrays. An attached thread would keep them until it ends. */
    if (*id != NULL && (*env)->PushLocalFrame(env, 16) == 0) {
        result = call(env, *id, returns, cls, arguments, count);
        (*env)->PopLocalFrame(env, NULL);
    }
    return check_exception(env, method) ? failure : result;
}

char *hatter_bytes(JNIEnv *env, jbyteArray array)
{
    const jsize length = (*env)->GetArrayLength(env, array);
    char *bytes = malloc((size_t)length + 1);
    if (bytes != NULL) {
        (*env)->GetByteArrayRegion(env, array, 0, length, (jbyte *)bytes);
        bytes[length] = '\0';
    }
    return bytes;
}

jbyteArray hatter_utf8_bytes(JNIEnv *env, const char *s)
{
    return new_bytes(env, s, (jsize)strlen(s));
}

int hatter_debug_logs(const char *tag)
{
    char key[PROP_NAME_MAX];
    char level[PROP_VALUE_MAX] = "";
    snprintf(key, sizeof key, "log.tag.%s", tag);
    __system_property_get(key, level);
    return level[0] == 'D' || level[0] == 'V';
}
