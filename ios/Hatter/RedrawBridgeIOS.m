/*
 * iOS implementation of the redraw bridge.
 *
 * Uses GCD (dispatch_async_f) to post haskellRenderUI to the main
 * queue. This ensures JNI-equivalent thread safety: all UI bridge
 * callbacks run on the main thread.
 *
 * Compiled by Xcode, not GHC.
 */

#include "Hatter.h"
#include "RedrawBridge.h"
#include <dispatch/dispatch.h>
#include <stdatomic.h>
#include <stdbool.h>

#define LOG_TAG "RedrawBridge"
#include "LogIOS.h"

/* Whether a redraw is waiting for the main thread. It shows all changes made
 * until then, so one is enough. */
static atomic_bool g_waiting;

static void redraw_on_main(void *ctx)
{
    atomic_store(&g_waiting, false);
    haskellRenderUI(ctx);
}

static void ios_request_redraw(void *ctx)
{
    LOGI("ios_request_redraw()");
    if (!atomic_exchange(&g_waiting, true)) {
        dispatch_async_f(dispatch_get_main_queue(), ctx, redraw_on_main);
    }
}

/* ---- Public API ---- */

/*
 * Set up the iOS redraw bridge. Called from Swift during initialisation.
 * Registers callback with the platform-agnostic dispatcher.
 */
void setup_ios_redraw_bridge(void *haskellCtx)
{
    redraw_register_impl(ios_request_redraw);

    LOGI("iOS redraw bridge initialized");
}
