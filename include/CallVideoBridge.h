#ifndef CALL_VIDEO_BRIDGE_H
#define CALL_VIDEO_BRIDGE_H

#include <stdint.h>

/*
 * Platform-agnostic bridge for the video of calls.
 *
 * Frames are I420: the Y plane, then U and V at half the width and height.
 * The camera's go to a callback, upright, and frames are drawn into the
 * image views that show a stream by its key. Any thread may call these.
 * One camera at a time.
 *
 * Without a platform's implementation, the camera's start and stop are
 * logged, no frames come, and frames shown are dropped.
 */

/* Called on the platform's camera thread with each frame. */
typedef void (*call_video_frame_cb)(const uint8_t *i420, int length, int width, int height);

/* Haskell calls these functions of the platform as call_video_camera_start and so
 * on. If a platform leaves one out, calls to it do nothing. */
typedef struct CallVideoBridge {
    void (*camera_start)(int front, call_video_frame_cb on_frame);

    /* Stop the camera. After this returns, nobody calls on_frame any more. */
    void (*camera_stop)(void);

    void (*show)(const char *key, int width, int height, const uint8_t *i420, int length);
} CallVideoBridge;

/* Register the functions of the platform. The struct must stay valid. */
void call_video_register_impl(const CallVideoBridge *impl);

#endif /* CALL_VIDEO_BRIDGE_H */
