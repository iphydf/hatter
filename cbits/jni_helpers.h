/*
 * JNI helpers for the Android bridges. Any thread can use them to call static
 * methods of our Java classes.
 */
#ifndef HATTER_JNI_HELPERS_H
#define HATTER_JNI_HELPERS_H

#include <jni.h>
#include <stddef.h>
#include <stdint.h>
#include <string.h>

/* The Application, which exists before any activity. */
extern jobject hatter_application;

/* Prepare the functions below. JNI_OnLoad calls this first. */
void hatter_java_init(JavaVM *vm, JNIEnv *env);

/* Find one of our classes and keep it. Call this in JNI_OnLoad. Threads that we
 * attach can't find our classes. */
jclass hatter_java_class(JNIEnv *env, const char *name);

/* The Java types that we use in our methods. */
typedef enum JavaType {
    JAVA_VOID,
    JAVA_INT,
    JAVA_LONG,
    JAVA_DOUBLE,
    JAVA_BOOLEAN,
    JAVA_BYTES,
    JAVA_SHORTS,
    JAVA_BUFFER,
    JAVA_CONTEXT,
} JavaType;

/* An argument for a Java method, from one of the functions below. */
typedef struct JavaArgument {
    JavaType type;
    jvalue value;
    /* We copy an array into a new Java array. A buffer isn't copied. */
    const void *elements;
    jsize count;
} JavaArgument;

static inline JavaArgument java_int(int value) { return (JavaArgument){.type = JAVA_INT, .value.i = value}; }
static inline JavaArgument java_long(long long value) { return (JavaArgument){.type = JAVA_LONG, .value.j = value}; }
static inline JavaArgument java_double(double value) { return (JavaArgument){.type = JAVA_DOUBLE, .value.d = value}; }
static inline JavaArgument java_boolean(int value) { return (JavaArgument){.type = JAVA_BOOLEAN, .value.z = value != 0}; }
static inline JavaArgument java_context(void) { return (JavaArgument){.type = JAVA_CONTEXT, .value.l = hatter_application}; }

static inline JavaArgument java_bytes(const uint8_t *bytes, int length)
{
    return (JavaArgument){.type = JAVA_BYTES, .elements = bytes, .count = length};
}

static inline JavaArgument java_shorts(const int16_t *shorts, int count)
{
    return (JavaArgument){.type = JAVA_SHORTS, .elements = shorts, .count = count};
}

/* Pass bytes as a direct ByteBuffer. Java can't use it after the call. */
static inline JavaArgument java_buffer(const uint8_t *bytes, int length)
{
    return (JavaArgument){.type = JAVA_BUFFER, .elements = bytes, .count = length};
}

/* Pass text as a byte array in UTF-8. Strings in JNI use modified UTF-8. */
static inline JavaArgument java_text(const char *text)
{
    return java_bytes((const uint8_t *)text, (int)strlen(text));
}

/* The result of a Java method. */
typedef struct JavaResult {
    /* 1 if Java threw an exception or we couldn't call it. The rest is then 0. */
    int failed;
    /* The returned int or boolean. */
    int number;
    /* The returned bytes and a NUL, allocated with malloc. NULL if Java returned
     * null. */
    char *bytes;
    int length;
} JavaResult;

/* The first call looks up the method and keeps its ID in id. */
JavaResult hatter_call_java(_Atomic(jmethodID) *id, JavaType returns, jclass cls, const char *method,
                            const JavaArgument *arguments, size_t count);

/* Call a static method that returns nothing, like show(Context, byte[], int):
 *
 *   CALL_JAVA(g_class, "show", java_context(), java_text(text), java_int(kind));
 *
 * The class must have a method with this name and exactly these types. We log
 * all exceptions, also the one for a missing method. Each use of the macro looks up
 * its method only once. That's why the name must be a literal. */
#define CALL_JAVA(cls, method, ...) CALL_JAVA_RETURNING(JAVA_VOID, cls, method, ##__VA_ARGS__)

/* Call a static method that returns JAVA_INT, JAVA_BOOLEAN or JAVA_BYTES. */
#define CALL_JAVA_RETURNING(returns, cls, method, ...) \
    ({ \
        static _Atomic(jmethodID) id; \
        hatter_call_java(&id, returns, cls, "" method, (const JavaArgument[]){__VA_ARGS__}, \
                         sizeof((const JavaArgument[]){__VA_ARGS__}) / sizeof(JavaArgument)); \
    })

/* Copy Java bytes into a malloc'd C string. */
char *hatter_bytes(JNIEnv *env, jbyteArray array);

/* Make a Java byte array from text. Strings in JNI use modified UTF-8. */
jbyteArray hatter_utf8_bytes(JNIEnv *env, const char *s);

/* Whether a tag's debug logs were asked for before the app started, with
 * "adb shell setprop log.tag.TAG D" (or V). */
int hatter_debug_logs(const char *tag);

#endif /* HATTER_JNI_HELPERS_H */
