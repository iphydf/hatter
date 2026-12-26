/*
 * The app's database key, from the platform's keystore.
 */

#include "Hatter.h"

static int (*g_impl)(unsigned char *key) = NULL;

void database_key_register_impl(int (*impl)(unsigned char *key))
{
    g_impl = impl;
}

/* Get the 32 bytes of the key. Returns 1 on success, 0 without a keystore, and -1 if
 * the keystore failed. */
int getDatabaseKey(unsigned char *key)
{
    if (!g_impl) {
        return 0;
    }
    return g_impl(key) ? 1 : -1;
}
