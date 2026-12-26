/*
 * A Hatter app's program on Qt. The app's Main module has the same
 * main :: IO (Ptr AppContext) as on Android, and is linked with -no-hs-main:
 * this starts Qt and the app, as Android's activity does, and shows the app.
 */

#include "Absent.h"
#include "AnimationBridge.h"
#include "BottomSheetBridge.h"
#include "DialogBridge.h"
#include "Hatter.h"
#include "HttpBridge.h"
#include "PermissionBridge.h"
#include "PictureBridge.h"
#include "RedrawBridge.h"
#include "Rts.h"
#include "hatter_qt.h"

/* The program's Main.main. */
extern StgClosure ZCMain_main_closure;

/* Runs the app's main, for its context, as cbits/run_main.c does. */
static void *start_app(void)
{
    Capability *cap = rts_lock();
    HaskellObj result;
    rts_evalIO(&cap, &ZCMain_main_closure, &result);
    rts_checkSchedStatus("start_app", cap);
    void *ctx = rts_getPtr(result);
    rts_unlock(cap);
    return ctx;
}

int main(int argc, char *argv[])
{
    /* The runtime takes its options (+RTS ... -RTS) before Qt sees them. */
    RtsConfig conf = defaultRtsConfig;
    conf.rts_opts_enabled = RtsOptsAll;
    hs_init_ghc(&argc, &argv, conf);
    hatter_qt_init(&argc, argv);

    setAppFilesDir(hatter_qt_files_dir());
    HatterQtDevice device = hatter_qt_device();
    setDeviceModel(device.model);
    if (device.name[0] != '\0') {
        setDeviceName(device.name);
    }
    setDeviceOsVersion(device.osVersion);
    setDeviceScreenDensity(device.density);
    setDeviceScreenWidth(device.width);
    setDeviceScreenHeight(device.height);
    setDeviceGraphics(device.graphics);
    database_key_register_impl(hatter_qt_database_key);

    /* Some systems ask the user later, when we use these. */
    hatter_register_absent(1 << PERMISSION_CAMERA | 1 << PERMISSION_MICROPHONE | 1 << PERMISSION_STORAGE);
    ui_register_callbacks(hatter_qt_ui());
    redraw_register_impl(hatter_qt_redraw);
    animation_register_impl(hatter_qt_animation_start, hatter_qt_animation_stop);
    dialog_register_impl(hatter_qt_dialog);
    bottom_sheet_register_impl(hatter_qt_sheet);
    picture_register_impl(hatter_qt_picture_pixels, hatter_qt_picture_shrink);
    http_register_impl(hatter_qt_http_request);
    notification_register_impl(hatter_qt_notifications());
    call_audio_register_impl(hatter_qt_call_audio());
    call_video_register_impl(hatter_qt_call_video());

    HatterQtApp app = {
        .ctx = start_app(),
        .render = haskellRenderUI,
        .event = haskellOnUIEvent,
        .text = haskellOnUITextChange,
        .scroll = haskellOnUIScroll,
        .bind = haskellOnLazyBind,
        .key = haskellLazyItemKey,
        .lifecycle = haskellOnLifecycle,
        .back = haskellOnBack,
        .dialog = haskellOnDialogResult,
        .sheet = haskellOnBottomSheetResult,
        .picked = haskellOnFilePicked,
        .picture = haskellOnPicturePicked,
        .notified = haskellOnNotificationOpened,
        .frame = haskellOnAnimationFrame,
        .http = haskellOnHttpResult,
    };
    int status = hatter_qt_run(&app);
    /* Don't wait for foreign calls because some may never return. */
    hs_exit_nowait();
    return status;
}
