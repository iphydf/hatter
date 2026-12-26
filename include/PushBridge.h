#ifndef PUSH_BRIDGE_H
#define PUSH_BRIDGE_H

#include <stdint.h>

/*
 * Platform-agnostic push bridge, for UnifiedPush on Android and for Apple on
 * iOS.
 *
 * Lists the push apps (distributors) on the device and registers the app
 * with one of them under a connection token. Replies reach the app's onPush
 * with the token.
 *
 * Without a platform's implementation there are no push apps, and the
 * calls are logged.
 */

/* Kinds of push events (must match Hatter.Push). */
enum {
    PUSH_ENDPOINT = 0,
    PUSH_MESSAGE = 1,
    PUSH_UNREGISTERED = 2,
    PUSH_FAILED = 3,
    PUSH_UNAVAILABLE = 4,
    PUSH_NOT_ALLOWED = 5,
};

/* Haskell calls these functions of the platform as push_distributors, push_register
 * and so on. If a platform leaves one out, calls to it do nothing. */
typedef struct PushBridge {
    /* Get the push apps as "package\tlabel\n" lines. The caller frees them. Returns NULL
     * if there are none. */
    char *(*distributors)(void);
    void (*register_with)(const char *distributor, const char *token);
    void (*unregister_from)(const char *distributor, const char *token);

    /*
     * Share values with the extension of the app on iOS. It can use them to decrypt
     * pushes while the app isn't running. Only platforms with extensions have these.
     */
    void (*share)(const char *name, const uint8_t *value, int length);
    void (*unshare)(const char *name);

    /* Get the names of the shared values as lines. The caller frees them. Returns NULL if
     * there are none. */
    char *(*shared)(void);
} PushBridge;

/* Register the functions of the platform. The struct must stay valid. */
void push_register_impl(const PushBridge *impl);

#endif /* PUSH_BRIDGE_H */
