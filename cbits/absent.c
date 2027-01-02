/*
 * Tell the app that the platform doesn't have a feature.
 */

#include "Absent.h"

#include "AnimationBridge.h"
#include "AuthSessionBridge.h"
#include "BleBridge.h"
#include "CameraBridge.h"
#include "Hatter.h"
#include "HttpBridge.h"
#include "LocationBridge.h"
#include "NetworkStatusBridge.h"
#include "NotificationBridge.h"
#include "PermissionBridge.h"
#include "PlatformSignInBridge.h"
#include "SecureStorageBridge.h"
#include <stddef.h>

/* We don't need the parameters here. */
#pragma GCC diagnostic ignored "-Wunused-parameter"

static uint32_t g_granted;

static int32_t permitted(int32_t permission)
{
    return g_granted >> permission & 1 ? PERMISSION_GRANTED : PERMISSION_DENIED;
}

static void permit(void *ctx, int32_t permission, int32_t request)
{
    haskellOnPermissionResult(ctx, request, permitted(permission));
}

static void no_http(void *ctx, int32_t request, int32_t method, const char *url, const char *headers,
                    const char *body, int32_t length)
{
    haskellOnHttpResult(ctx, request, HTTP_RESULT_NETWORK_ERROR, 0, "This platform has no HTTP", NULL, 0);
}

static void no_session(void *ctx, int32_t request, const char *url, const char *scheme)
{
    haskellOnAuthSessionResult(ctx, request, AUTH_SESSION_ERROR, NULL, "This platform has no sign-in pages");
}

static void no_sign_in(void *ctx, int32_t request, int32_t provider)
{
    haskellOnPlatformSignInResult(ctx, request, PLATFORM_SIGN_IN_ERROR, NULL, NULL, NULL,
                                  "This platform has no sign-in", provider);
}

static void no_picture(void *ctx, int32_t request)
{
    haskellOnCameraResult(ctx, request, CAMERA_UNAVAILABLE, NULL, 0, 0, 0);
}

static void no_write(void *ctx, int32_t request, const char *key, const char *value)
{
    haskellOnSecureStorageResult(ctx, request, SECURE_STORAGE_ERROR, NULL);
}

static void no_read(void *ctx, int32_t request, const char *key)
{
    haskellOnSecureStorageResult(ctx, request, SECURE_STORAGE_ERROR, NULL);
}

static int32_t no_bluetooth(void)
{
    return BLE_ADAPTER_UNSUPPORTED;
}

/* These bridges have no way to report a failure. */
static void nothing(void) {}
static void no_updates(void *ctx) {}
static void no_camera(void *ctx, int32_t source) {}
static const NotificationBridge no_notifications = {0};

void hatter_register_absent(uint32_t granted)
{
    g_granted = granted;
    permission_register_impl(permit, permitted);
    http_register_impl(no_http);
    auth_session_register_impl(no_session);
    platform_sign_in_register_impl(no_sign_in);
    camera_register_impl(no_camera, nothing, no_picture, no_picture, nothing);
    secure_storage_register_impl(no_write, no_read, no_read);
    location_register_impl(no_updates, nothing);
    network_status_register_impl(no_updates, nothing);
    /* The stubs already find no devices and refuse connections. */
    ble_register_impl(no_bluetooth, NULL, NULL);
    animation_register_impl(haskellEndAnimations, nothing);
    notification_register_impl(&no_notifications);
}
