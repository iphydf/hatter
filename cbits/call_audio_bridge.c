/*
 * Platform-agnostic call audio bridge dispatcher.
 *
 * Without a platform, we log the calls and drop the audio.
 */

#include "CallAudioBridge.h"
#include "bridge.h"

#define BRIDGE "CallAudioBridge"

static const CallAudioBridge *g_impl = NULL;

void call_audio_register_impl(const CallAudioBridge *impl)
{
    g_impl = impl;
}

void call_audio_start(int rate, int frame_samples, int speaker,
                      call_audio_frame_cb on_frame, call_audio_routes_cb on_routes)
{
    CALL_PLATFORM_OR_LOG(start, (rate, frame_samples, speaker, on_frame, on_routes),
                         "start %d Hz, %d samples", rate, frame_samples);
}

void call_audio_stop(void) { CALL_PLATFORM_OR_LOG(stop, (), "stop"); }

int call_audio_play(int rate, int channels, const int16_t *samples, int count)
{
    return CALL_PLATFORM_OR_DEFAULT(play, (rate, channels, samples, count), 0);
}

int call_audio_latency(void) { return CALL_PLATFORM_OR_DEFAULT(latency, (), 0); }
void call_audio_route(int route) { CALL_PLATFORM_OR_LOG(route, (route), "route %d", route); }
void call_audio_tone(int tone) { CALL_PLATFORM_OR_LOG(tone, (tone), "tone %d", tone); }
