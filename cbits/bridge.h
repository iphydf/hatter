/*
 * Passes calls from Haskell on to the platform:
 *
 *   void notification_cancel(const char *key) { CALL_PLATFORM_OR_LOG(cancel, (key), "cancel %s", key); }
 *
 * This calls the function cancel(key) of the platform. If there is no platform, as
 * in the tests, it logs a line.
 *
 * The C file of a bridge defines BRIDGE and g_impl. BRIDGE is the name in the log.
 * g_impl is the registered struct. If the platform left out a function, calls to it
 * do nothing.
 */
#ifndef HATTER_BRIDGE_H
#define HATTER_BRIDGE_H

#include <stdio.h>

#define CALL_PLATFORM(function, arguments) \
    do { \
        if (g_impl != NULL && g_impl->function != NULL) { \
            g_impl->function arguments; \
        } \
    } while (0)

#define CALL_PLATFORM_OR_LOG(function, arguments, format, ...) \
    do { \
        CALL_PLATFORM(function, arguments); \
        if (g_impl == NULL) { \
            fprintf(stderr, "[" BRIDGE " stub] " format "\n", ##__VA_ARGS__); \
        } \
    } while (0)

/* This is an expression. The default is for a missing platform or function. */
#define CALL_PLATFORM_OR_DEFAULT(function, arguments, otherwise) \
    (g_impl != NULL && g_impl->function != NULL ? g_impl->function arguments : (otherwise))

#endif /* HATTER_BRIDGE_H */
