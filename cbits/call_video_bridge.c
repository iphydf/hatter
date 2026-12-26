/*
 * Platform-agnostic call video bridge dispatcher.
 *
 * Without a platform, we log the camera calls and drop all frames.
 */

#include "CallVideoBridge.h"
#include "bridge.h"

#define BRIDGE "CallVideoBridge"

static const CallVideoBridge *g_impl = NULL;

void call_video_register_impl(const CallVideoBridge *impl)
{
    g_impl = impl;
}

void call_video_camera_start(int front, call_video_frame_cb on_frame)
{
    CALL_PLATFORM_OR_LOG(camera_start, (front, on_frame), "%s camera start", front ? "front" : "back");
}

void call_video_camera_stop(void) { CALL_PLATFORM_OR_LOG(camera_stop, (), "camera stop"); }

void call_video_show(const char *key, int width, int height, const uint8_t *i420, int length)
{
    CALL_PLATFORM(show, (key, width, height, i420, length));
}
