/*
 * Android implementation of the UnifiedPush bridge.
 *
 * We call static methods of HatterPush with the Application. This works in any thread
 * and without an activity.
 */

#include "PushBridge.h"
#include "jni_helpers.h"

static jclass g_class = NULL;

static char *distributors(void)
{
    return CALL_JAVA_RETURNING(JAVA_BYTES, g_class, "distributors", java_context()).bytes;
}

static void register_with(const char *distributor, const char *token)
{
    CALL_JAVA(g_class, "register", java_context(), java_text(distributor), java_text(token));
}

static void unregister_from(const char *distributor, const char *token)
{
    CALL_JAVA(g_class, "unregister", java_context(), java_text(distributor), java_text(token));
}

/* Set up the bridge. Called from JNI_OnLoad. */
void setup_android_push_bridge(JNIEnv *env)
{
    static const PushBridge bridge = {
        .distributors = distributors,
        .register_with = register_with,
        .unregister_from = unregister_from,
    };
    g_class = hatter_java_class(env, "me/jappie/hatter/HatterPush");
    push_register_impl(&bridge);
}
