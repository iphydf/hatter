#ifndef HATTER_H
#define HATTER_H

#include <stddef.h>
#include <stdint.h>

/* GHC RTS initialization (call before any Haskell function) */
void hs_init(int *argc, char **argv[]);

/* Initialize the GHC RTS with RTS options via RtsConfig (avoids argv parsing).
 * rts_opts: space-separated RTS flags, e.g. "-M512m -xr4G".
 *           -M sets max heap; -xr sets virtual address space reservation
 *           (default 1 TiB — too large for iOS/watchOS).
 *           Pass NULL to use default RTS settings. */
void hatter_hs_init(const char *rts_opts);

/* Run the user's Haskell main :: IO (Ptr AppContext).
 * Uses the GHC RTS API to evaluate ZCMain_main_closure and capture
 * the returned context pointer — no foreign export ccall needed in
 * the user's Main.hs.
 * Call after hs_init(). Returns an opaque pointer to be passed to
 * all subsequent haskell* calls. */
void *haskellRunMain(void);

/* Get the pointer that haskellRunMain() returned, or NULL before that. */
void *hatter_context(void);

/* Platform-aware logging (Android logcat / Apple os_log / stderr) */
void hatterLog(const char *msg);

/* Lifecycle event codes */
#define LIFECYCLE_CREATE     0
#define LIFECYCLE_START      1
#define LIFECYCLE_RESUME     2
#define LIFECYCLE_PAUSE      3
#define LIFECYCLE_STOP       4
#define LIFECYCLE_DESTROY    5
#define LIFECYCLE_LOW_MEMORY 6

/* Notify Haskell of a lifecycle event. Unknown codes are silently ignored.
 * ctx must be a pointer returned by haskellRunMain(). */
void haskellOnLifecycle(void *ctx, int eventType);

/* Render the UI tree. Calls appView to get the widget description,
 * then issues ui_* calls through the registered bridge callbacks.
 * ctx must be a pointer returned by haskellRunMain(). */
void haskellRenderUI(void *ctx);

/* Dispatch a UI event (e.g. button click). Fires the callback
 * registered for the given callbackId, then re-renders.
 * ctx must be a pointer returned by haskellRunMain(). */
void haskellOnUIEvent(void *ctx, int32_t callbackId);

/* Dispatch a text change event. Fires the text-change callback
 * registered for the given callbackId with the new text value,
 * then re-renders.
 * ctx must be a pointer returned by haskellRunMain(). */
void haskellOnUITextChange(void *ctx, int32_t callbackId, const char *text);

/* Dispatch the position of a list. position is the number of a ListPosition. */
void haskellOnUIScroll(void *ctx, int32_t callbackId, int32_t position);

/* Forget all native views. Platforms call this after they dropped the views. The
 * next haskellRenderUI() creates new ones. */
void haskellResetUI(void *ctx);

/* Tell the app that the user pressed Back. Returns 0 if the platform has to handle
 * this, or 1 if the app did. */
int32_t haskellOnBack(void *ctx);

/* Render an item of a LazyColumn into the row rowId, or into a new one if this is 0.
 * Returns the node ID of the row, or 0 if there is nothing to show. */
int32_t haskellOnLazyBind(void *ctx, int32_t listId, int32_t rowId, int32_t position);

/* Get the key of a LazyColumn item. */
int64_t haskellLazyItemKey(void *ctx, int32_t listId, int32_t position);

/* Get the shape of a LazyColumn item. Items of the same shape can share a row. */
int64_t haskellLazyItemShape(void *ctx, int32_t listId, int32_t position);

/* Log the detected system locale via platformLog.
 * Called from platform bridges after setSystemLocale(). */
void haskellLogLocale(void);

/* Set the system locale string. Called by platform bridges during init.
 * The caller owns the memory (must be static or strdup'd). */
void setSystemLocale(const char *locale);

/* Get the system locale string. Returns the value set by setSystemLocale(),
 * or falls back to LANG env var (desktop) or "en" (default). */
const char* getSystemLocale(void);

/* Set the app files directory path. Called by platform bridges during init,
 * before haskellRunMain(). The caller owns the memory (must be strdup'd). */
void setAppFilesDir(const char *path);

/* Get the app files directory path. Returns the value set by setAppFilesDir(),
 * or falls back to "." (current directory) on desktop. */
const char* getAppFilesDir(void);

/* Register a function that gets the 32 bytes of the database key from the platform's
 * keystore. The first time, it makes the key. It returns 0 if the keystore failed.
 * Keystores can take seconds. We call this on the thread that asks for the key. */
void database_key_register_impl(int (*impl)(unsigned char *key));

/* Set the device model string. Called by platform bridges during init,
 * before haskellRunMain(). The caller owns the memory (must be strdup'd). */
void setDeviceModel(const char *value);

/* Get the device model string. Returns the value set by setDeviceModel(),
 * or falls back to "desktop". */
const char* getDeviceModel(void);

/* Set the name the user gave the device. Called by platform bridges during
 * init. The caller owns the memory (must be strdup'd). */
void setDeviceName(const char *value);

/* Get the device's name. Returns the value set by setDeviceName(), or falls
 * back to the model. */
const char* getDeviceName(void);

/* Set the OS name, e.g. "Android". Called by platform bridges during init. */
void setDeviceSystem(const char *value);

/* Get the OS name, or "" where the platform doesn't say. */
const char* getDeviceSystem(void);

/* Set the OS version string. Called by platform bridges during init. */
void setDeviceOsVersion(const char *value);

/* Get the OS version string, or "unknown" on desktop. */
const char* getDeviceOsVersion(void);

/* Set the screen density string. Called by platform bridges during init. */
void setDeviceScreenDensity(const char *value);

/* Get the screen density string, or "1.0" on desktop. */
const char* getDeviceScreenDensity(void);

/* Set how many layout units make a dp. Called by platform bridges during init,
 * where that isn't the screen density. */
void setDeviceLayoutDensity(const char *value);

/* Get how many layout units make a dp, or the screen density if it isn't set. */
const char* getDeviceLayoutDensity(void);

/* Set the screen width (pixels) as a string. */
void setDeviceScreenWidth(const char *value);

/* Get the screen width string, or "0" on desktop. */
const char* getDeviceScreenWidth(void);

/* Set the screen height (pixels) as a string. */
void setDeviceScreenHeight(const char *value);

/* Get the screen height string, or "0" on desktop. */
const char* getDeviceScreenHeight(void);

/* Set what draws the app's window, e.g. "OpenGL: <renderer>" or "software". */
void setDeviceGraphics(const char *value);

/* Get what draws the app's window, or "" where the platform doesn't say. */
const char* getDeviceGraphics(void);

/* Log all device info fields via platformLog.
 * Called from platform bridges after setDevice*() calls. */
void haskellLogDeviceInfo(void);

/* Dispatch a permission result from native code back to Haskell.
 * requestId: opaque ID from the original permission_request() call.
 * statusCode: PERMISSION_GRANTED (0) or PERMISSION_DENIED (1).
 * ctx must be a pointer returned by haskellRunMain(). */
void haskellOnPermissionResult(void *ctx, int32_t requestId, int32_t statusCode);

/* Dispatch a secure storage result from native code back to Haskell.
 * requestId: opaque ID from the original secure_storage_*() call.
 * statusCode: SECURE_STORAGE_SUCCESS (0), SECURE_STORAGE_NOT_FOUND (1),
 *             or SECURE_STORAGE_ERROR (2).
 * value:     null-terminated value string for read results, or NULL.
 * ctx must be a pointer returned by haskellCreateContext(). */
void haskellOnSecureStorageResult(void *ctx, int32_t requestId,
                                   int32_t statusCode, const char *value);

/* Dispatch a BLE scan result from native code back to Haskell.
 * name: device name (may be NULL for unnamed devices).
 * address: device address string.
 * rssi: received signal strength indicator.
 * ctx must be a pointer returned by haskellRunMain(). */
void haskellOnBleScanResult(void *ctx, const char *name, const char *address, int32_t rssi,
                            const uint8_t *advertisement, int32_t advertisement_length);

/* Dispatch a BLE connection event from native code back to Haskell.
 * event: one of the BLE_CONNECTION_* codes from BleBridge.h.
 * ctx must be a pointer returned by haskellRunMain(). */
void haskellOnBleConnectionEvent(void *ctx, int32_t event);

/* Dispatch one discovered GATT characteristic back to Haskell
 * (streamed during service discovery, before the discover completion).
 * properties: BLE_CHAR_PROP_* bit mask from BleBridge.h. */
void haskellOnBleCharacteristicDiscovered(void *ctx, const char *serviceUuid,
                                          const char *characteristicUuid,
                                          int32_t properties);

/* Dispatch a GATT operation completion back to Haskell.
 * operation: BLE_GATT_OP_* code; status: 0 = success.
 * data/length: read payload for BLE_GATT_OP_READ; for completions
 * without a payload (data == NULL) length carries the granted MTU for
 * BLE_GATT_OP_MTU and is 0 otherwise. */
void haskellOnBleGattResult(void *ctx, int32_t operation, int32_t status,
                            const uint8_t *data, int32_t length);

/* Dispatch characteristic notification data back to Haskell. */
void haskellOnBleNotification(void *ctx, const char *serviceUuid,
                              const char *characteristicUuid,
                              const uint8_t *data, int32_t length);

/* Dialog action codes */
#define DIALOG_BUTTON_1   0
#define DIALOG_BUTTON_2   1
#define DIALOG_BUTTON_3   2
#define DIALOG_DISMISSED  3

/* Dispatch a dialog result from native code back to Haskell.
 * requestId:  opaque ID from the original dialog_show() call.
 * actionCode: DIALOG_BUTTON_1 (0), DIALOG_BUTTON_2 (1),
 *             DIALOG_BUTTON_3 (2), or DIALOG_DISMISSED (3).
 * ctx must be a pointer returned by haskellRunMain(). */
void haskellOnDialogResult(void *ctx, int32_t requestId, int32_t actionCode);

/* Dispatch a location update from native code back to Haskell.
 * lat: latitude in degrees.
 * lon: longitude in degrees.
 * alt: altitude in metres above sea level.
 * acc: horizontal accuracy in metres.
 * ctx must be a pointer returned by haskellRunMain(). */
void haskellOnLocationUpdate(void *ctx, double lat, double lon, double alt, double acc);

/* Dispatch a network status change from native code back to Haskell.
 * connected: 1 or 0.
 * transport: NETWORK_TRANSPORT_* code from NetworkStatusBridge.h.
 * ctx must be a pointer returned by haskellRunMain(). */
void haskellOnNetworkStatusChange(void *ctx, int connected, int transport);

/* Auth session status codes */
#define AUTH_SESSION_SUCCESS    0
#define AUTH_SESSION_CANCELLED  1
#define AUTH_SESSION_ERROR      2

/* Dispatch an auth session result from native code back to Haskell.
 * requestId:   opaque ID from the original auth_session_start() call.
 * statusCode:  AUTH_SESSION_SUCCESS (0), AUTH_SESSION_CANCELLED (1),
 *              or AUTH_SESSION_ERROR (2).
 * redirectUrl: null-terminated redirect URL string for success, or NULL.
 * errorMessage: null-terminated error message for errors, or NULL.
 * ctx must be a pointer returned by haskellRunMain(). */
void haskellOnAuthSessionResult(void *ctx, int32_t requestId,
                                 int32_t statusCode,
                                 const char *redirectUrl,
                                 const char *errorMessage);

/* Platform sign-in status codes */
#define PLATFORM_SIGN_IN_SUCCESS    0
#define PLATFORM_SIGN_IN_CANCELLED  1
#define PLATFORM_SIGN_IN_ERROR      2

/* Platform sign-in provider codes */
#define PLATFORM_SIGN_IN_APPLE   0
#define PLATFORM_SIGN_IN_GOOGLE  1

/* Dispatch a platform sign-in result from native code back to Haskell.
 * requestId:     opaque ID from the original platform_sign_in_start() call.
 * statusCode:    PLATFORM_SIGN_IN_SUCCESS (0), CANCELLED (1), or ERROR (2).
 * identityToken: JWT (Apple) or OAuth2 token (Google), or NULL.
 * userId:        stable user ID string, or NULL.
 * email:         email address, or NULL.
 * fullName:      full name, or NULL.
 * provider:      PLATFORM_SIGN_IN_APPLE (0) or PLATFORM_SIGN_IN_GOOGLE (1).
 * ctx must be a pointer returned by haskellRunMain(). */
void haskellOnPlatformSignInResult(void *ctx, int32_t requestId,
                                    int32_t statusCode,
                                    const char *identityToken,
                                    const char *userId,
                                    const char *email,
                                    const char *fullName,
                                    int32_t provider);

/* Camera status codes */
#define CAMERA_SUCCESS           0
#define CAMERA_CANCELLED         1
#define CAMERA_PERMISSION_DENIED 2
#define CAMERA_UNAVAILABLE       3
#define CAMERA_ERROR             4

/* Dispatch a camera result from native code back to Haskell.
 * requestId:    opaque ID from the original camera capture call.
 * statusCode:   CAMERA_SUCCESS (0), CAMERA_CANCELLED (1),
 *               CAMERA_PERMISSION_DENIED (2), CAMERA_UNAVAILABLE (3),
 *               or CAMERA_ERROR (4).
 * imageData:    JPEG-encoded image bytes, or NULL.
 * imageDataLen: length of imageData in bytes, or 0.
 * width:        image width in pixels, or 0.
 * height:       image height in pixels, or 0.
 * ctx must be a pointer returned by haskellRunMain(). */
void haskellOnCameraResult(void *ctx, int32_t requestId,
                            int32_t statusCode,
                            const uint8_t *imageData, int32_t imageDataLen,
                            int32_t width, int32_t height);

/* Dispatch a video frame from native code back to Haskell.
 * requestId:    opaque ID from the startVideoCapture call.
 * frameData:    JPEG-encoded frame bytes.
 * frameDataLen: length of frameData in bytes.
 * width:        frame width in pixels.
 * height:       frame height in pixels.
 * ctx must be a pointer returned by haskellRunMain(). */
void haskellOnVideoFrame(void *ctx, int32_t requestId,
                          const uint8_t *frameData, int32_t frameDataLen,
                          int32_t width, int32_t height);

/* Dispatch an audio chunk from native code back to Haskell.
 * requestId:    opaque ID from the startVideoCapture call.
 * audioData:    raw PCM audio bytes.
 * audioDataLen: length of audioData in bytes.
 * ctx must be a pointer returned by haskellRunMain(). */
void haskellOnAudioChunk(void *ctx, int32_t requestId,
                          const uint8_t *audioData, int32_t audioDataLen);
/* HTTP result codes */
#define HTTP_RESULT_SUCCESS       0
#define HTTP_RESULT_NETWORK_ERROR 1
#define HTTP_RESULT_TIMEOUT       2

/* Dispatch an HTTP result from native code back to Haskell.
 * requestId:  opaque ID from the original http_request() call.
 * resultCode: HTTP_RESULT_SUCCESS (0), HTTP_RESULT_NETWORK_ERROR (1),
 *             or HTTP_RESULT_TIMEOUT (2).
 * httpStatus: HTTP status code (e.g. 200, 404) for success, or 0.
 * headers:    newline-delimited "Key: Value\n" response headers, or NULL.
 * body:       response body bytes, or NULL.
 * bodyLen:    length of body in bytes, or 0.
 * ctx must be a pointer returned by haskellRunMain(). */
void haskellOnHttpResult(void *ctx, int32_t requestId,
                          int32_t resultCode, int32_t httpStatus,
                          const char *headers,
                          const uint8_t *body, int32_t bodyLen);

/* Bottom sheet action codes */
#define BOTTOM_SHEET_DISMISSED -1
/* actionCode >= 0: 0-based index of the selected item */

/* Dispatch a bottom sheet result from native code back to Haskell.
 * requestId:  opaque ID from the original bottom_sheet_show() call.
 * actionCode: >= 0 for item index, BOTTOM_SHEET_DISMISSED (-1) for dismiss.
 * ctx must be a pointer returned by haskellRunMain(). */
void haskellOnBottomSheetResult(void *ctx, int32_t requestId, int32_t actionCode);

/* Dispatch an animation frame from native code back to Haskell.
 * Ticks all active tweens, applies interpolated properties, then
 * re-renders the UI.
 * timestampMs: frame timestamp in milliseconds.
 * ctx must be a pointer returned by haskellRunMain(). */
void haskellOnAnimationFrame(void *ctx, double timestampMs);

/* End all animations at once and show their last keyframes, without a render.
 * ctx must be a pointer returned by haskellRunMain(). */
void haskellEndAnimations(void *ctx);

/* Dispatch a tap on the notification with this key. */
void haskellOnNotificationOpened(void *ctx, const char *key);

/* Dispatch a button of a call notification: 0 answers, 1 declines and 2 hangs up. */
void haskellOnCallButton(void *ctx, const char *key, int32_t button);

/* Dispatch a push event. kind is one of the PUSH_* codes from PushBridge.h. */
void haskellOnPush(void *ctx, int32_t kind, const char *token, const char *text,
                   const uint8_t *message, int32_t length);

/* Dispatch a file that the user picked. purpose is the one from the request, path
 * is a copy for the app, and name is the name of the original. */
void haskellOnFilePicked(void *ctx, const char *purpose, const char *path, const char *name, int64_t size);

/* Dispatch a picture that the user picked. It is a square PNG. */
void haskellOnPicturePicked(void *ctx, const uint8_t *png, int32_t length);

#endif /* HATTER_H */
