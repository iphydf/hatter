#ifndef CALL_AUDIO_BRIDGE_H
#define CALL_AUDIO_BRIDGE_H

#include <stdint.h>

/*
 * Platform-agnostic bridge for the audio of calls.
 *
 * Records the microphone in frames and plays the other side's audio, both
 * in the platform's voice call mode. Any thread may call these, also while
 * no screen is open. One call's audio at a time.
 *
 * Without a platform's implementation, starting and stopping are logged
 * and no frames come.
 */

/* Called on the platform's recording thread with each frame of mono
 * 16-bit samples. */
typedef void (*call_audio_frame_cb)(const int16_t *samples, int count);

/* Where a call's audio goes. */
enum {
    CALL_AUDIO_EARPIECE = 0,
    CALL_AUDIO_SPEAKER = 1,
    CALL_AUDIO_WIRED = 2,
    CALL_AUDIO_BLUETOOTH = 3,
};

/* Called with the route the audio takes and those there are, as a mask of
 * 1 << route, when they change. On any thread, also during
 * call_audio_start and call_audio_route. */
typedef void (*call_audio_routes_cb)(int route, int available);

/* Haskell calls these functions of the platform as call_audio_start and so on. If a
 * platform leaves one out, calls to it do nothing. */
typedef struct CallAudioBridge {
    /* Start the audio of a call. Without a headset, we use the loudspeaker (speaker is
     * 1) or the earpiece (0). If a headset connects, we switch to it. */
    void (*start)(int rate, int frame_samples, int speaker,
                  call_audio_frame_cb on_frame, call_audio_routes_cb on_routes);

    /* Stop the audio. After this returns, nobody calls on_frame any more. */
    void (*stop)(void);

    /* Play interleaved 16-bit samples as they come. Returns the milliseconds of audio
     * that we still have to play, including these samples. This is 0 if the platform
     * doesn't know it. */
    int (*play)(int rate, int channels, const int16_t *samples, int count);

    /* Get the delay in milliseconds between playing audio and hearing it. This is 0
     * until the platform knows it. Some platforms never do. */
    int (*latency)(void);

    /* Switch to a route that the user chose. We use it until it disappears or a headset
     * connects. */
    void (*route)(int route);

    /* Play the ringtone of an incoming call (1) or the ring-back tone of an outgoing
     * one (2), or stop it (0). This isn't part of the audio of the call. */
    void (*tone)(int tone);
} CallAudioBridge;

/* Register the functions of the platform. The struct must stay valid. */
void call_audio_register_impl(const CallAudioBridge *impl);

#endif /* CALL_AUDIO_BRIDGE_H */
