/*
 * Registers the functions of the page with Hatter's bridges. They are in
 * browser/host/src/app/page.ts.
 */

#include <stdio.h>

#include "Absent.h"
#include "BottomSheetBridge.h"
#include "CallAudioBridge.h"
#include "CallVideoBridge.h"
#include "DialogBridge.h"
#include "Hatter.h"
#include "PermissionBridge.h"
#include "RedrawBridge.h"
#include "UIBridge.h"

/* Declares a function that we import from the page. We can't name a module to import it
 * from, because GHC doesn't load such code for Template Haskell. */
#define PAGE(name) __attribute__((import_name("page_" #name))) page_##name

/* The page has these functions of UIBridgeCallbacks. */
#define UI_FUNCTIONS(X) \
    X(createNode) X(setStrProp) X(setNumProp) X(setImageData) X(setHandler) \
    X(addChild) X(removeChild) X(destroyNode) X(setRoot) X(clear) \
    X(darkMode) X(systemColors) X(clock24) X(copyText) X(openUri) X(pickFile) \
    X(pickFiles) X(capturePicture) X(pickPicture) X(saveFile) X(openFile) \
    X(imageSize)

#define DECLARE(name) __typeof__(*((UIBridgeCallbacks *)0)->name) PAGE(name);
#define MEMBER(name) .name = page_##name,

UI_FUNCTIONS(DECLARE)
static UIBridgeCallbacks g_ui = {UI_FUNCTIONS(MEMBER)};

void PAGE(redraw)(void *ctx);
void PAGE(dialog)(void *ctx, int32_t requestId, const char *title, const char *message,
                  const char *button1, const char *button2, const char *button3);
void PAGE(sheet)(void *ctx, int32_t requestId, const char *title, const char *items);

void PAGE(callAudioStart)(int rate, int frame_samples);
void PAGE(callAudioStop)(void);
int PAGE(callAudioPlay)(int rate, int channels, const int16_t *samples, int count);
int PAGE(callAudioLatency)(void);
void PAGE(callAudioTone)(int tone);

static call_audio_frame_cb g_on_audio_frame;

static void start_audio(int rate, int frame_samples, int speaker,
                        call_audio_frame_cb on_frame,
                        call_audio_routes_cb on_routes)
{
    (void)speaker;
    g_on_audio_frame = on_frame;
    page_callAudioStart(rate, frame_samples);
    /* The page plays it where the device plays all its sound. */
    on_routes(CALL_AUDIO_SPEAKER, 1 << CALL_AUDIO_SPEAKER);
}

static void stop_audio(void)
{
    page_callAudioStop();
    g_on_audio_frame = NULL;
}

/* Browser.hs calls this with each frame that the page recorded. */
void hatter_browser_call_audio_frame(const int16_t *samples, int count)
{
    if (g_on_audio_frame) {
        g_on_audio_frame(samples, count);
    }
}

static const CallAudioBridge g_audio = {
    .start = start_audio,
    .stop = stop_audio,
    .play = page_callAudioPlay,
    .latency = page_callAudioLatency,
    .tone = page_callAudioTone,
};

void PAGE(cameraStart)(int front);
void PAGE(cameraStop)(void);
void PAGE(showFrame)(const char *key, int width, int height, const uint8_t *i420, int length);

static call_video_frame_cb g_on_camera_frame;

static void start_camera(int front, call_video_frame_cb on_frame)
{
    g_on_camera_frame = on_frame;
    page_cameraStart(front);
}

static void stop_camera(void)
{
    page_cameraStop();
    g_on_camera_frame = NULL;
}

/* Browser.hs calls this with each frame that the page filmed. */
void hatter_browser_camera_frame(const uint8_t *i420, int length, int width, int height)
{
    if (g_on_camera_frame) {
        g_on_camera_frame(i420, length, width, height);
    }
}

static const CallVideoBridge g_video = {
    .camera_start = start_camera,
    .camera_stop = stop_camera,
    .show = page_showFrame,
};

void hatter_browser_register(void)
{
    /* wasm.ts keeps the files in this directory. */
    setAppFilesDir("/data");
    /* The page uses CSS pixels everywhere. */
    setDeviceScreenDensity("1");

    /* The browser asks for permission when the page uses these. */
    hatter_register_absent(1 << PERMISSION_CAMERA | 1 << PERMISSION_MICROPHONE);
    ui_register_callbacks(&g_ui);
    redraw_register_impl(page_redraw);
    dialog_register_impl(page_dialog);
    bottom_sheet_register_impl(page_sheet);
    call_audio_register_impl(&g_audio);
    call_video_register_impl(&g_video);
}

/* Set the size of the page in CSS pixels. */
void hatter_browser_set_size(int width, int height)
{
    static char w[12], h[12];
    snprintf(w, sizeof w, "%d", width);
    snprintf(h, sizeof h, "%d", height);
    setDeviceScreenWidth(w);
    setDeviceScreenHeight(h);
}
