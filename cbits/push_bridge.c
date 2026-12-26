/*
 * Platform-agnostic push bridge dispatcher.
 *
 * Without a platform there are no push apps, and the calls are logged so
 * tests can see them.
 */

#include "PushBridge.h"
#include "bridge.h"

#define BRIDGE "PushBridge"

static const PushBridge *g_impl = NULL;

void push_register_impl(const PushBridge *impl)
{
    g_impl = impl;
}

char *push_distributors(void) { return CALL_PLATFORM_OR_DEFAULT(distributors, (), NULL); }

void push_register(const char *distributor, const char *token)
{
    CALL_PLATFORM_OR_LOG(register_with, (distributor, token), "register %s with %s", token, distributor);
}

void push_unregister(const char *distributor, const char *token)
{
    CALL_PLATFORM_OR_LOG(unregister_from, (distributor, token), "unregister %s from %s", token, distributor);
}

void push_share(const char *name, const uint8_t *value, int length) { CALL_PLATFORM(share, (name, value, length)); }
void push_unshare(const char *name) { CALL_PLATFORM(unshare, (name)); }
char *push_shared(void) { return CALL_PLATFORM_OR_DEFAULT(shared, (), NULL); }
