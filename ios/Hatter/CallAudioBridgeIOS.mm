/*
 * iOS implementation of the call audio bridge.
 *
 * This uses AVAudioEngine and Apple's voice processing to cancel the echo.
 * Xcode compiles it, not GHC. Hatter can call it from any thread.
 */

#import <AVFoundation/AVFoundation.h>
#import <AudioToolbox/AudioToolbox.h>
#import <UIKit/UIKit.h>
#import <mach/mach_time.h>

#include <algorithm>
#include <atomic>
#include <cmath>
#include <memory>
#include <pthread.h>
#include <thread>
#include <vector>

extern "C" {
#include "CallAudioBridge.h"

void setup_ios_call_audio_bridge(void);
}

#define LOG_TAG "CallAudioBridge"
#include "LogIOS.h"

namespace {

/* Starting and stopping happen on this queue, because they take a while. */
dispatch_queue_t queue;

/* Queue of samples between two threads. One of them is the Core Audio thread,
 * which must not block. */
class Ring {
public:
    explicit Ring(size_t size) : samples(size) {}

    size_t waiting() const
    {
        return written.load(std::memory_order_acquire) - taken.load(std::memory_order_acquire);
    }

    /* Drop samples that don't fit, because they are already late. */
    void write(const float *from, size_t count)
    {
        const size_t at = written.load(std::memory_order_relaxed);
        count = std::min(count, samples.size() - waiting());
        for (size_t i = 0; i < count; ++i) {
            samples[(at + i) % samples.size()] = from[i];
        }
        written.store(at + count, std::memory_order_release);
    }

    /* Returns how many samples there were. */
    size_t read(float *to, size_t count)
    {
        const size_t at = taken.load(std::memory_order_relaxed);
        count = std::min(count, waiting());
        for (size_t i = 0; i < count; ++i) {
            to[i] = samples[(at + i) % samples.size()];
        }
        taken.store(at + count, std::memory_order_release);
        return count;
    }

private:
    std::vector<float> samples;
    std::atomic<size_t> written{0}, taken{0};
};

/* Stereo samples to play at the sample rate of the call. */
struct Playback {
    explicit Playback(int callRate) : rate(callRate), ring(size_t(callRate)) {}

    const int rate;
    Ring ring;
};

/* The call going on. Read and changed with atomic_load and atomic_store. */
std::shared_ptr<Playback> playback;

/* Pass microphone samples to the app on a separate thread. The app may block
 * for longer than Core Audio allows. */
class Recorder {
public:
    Recorder(int callRate, int frameSamples, call_audio_frame_cb callback)
        : rate(callRate), frame(size_t(frameSamples)), onFrame(callback), ring(size_t(callRate)),
          arrived(dispatch_semaphore_create(0)), thread([this] { run(); })
    {
    }

    ~Recorder() { finish(); }

    /* Wait until the app receives no more frames. */
    void finish()
    {
        running = false;
        dispatch_semaphore_signal(arrived);
        if (thread.joinable()) {
            thread.join();
        }
    }

    /* Sample rate of the microphone. Without voice processing, this can differ
     * from the rate of the call. */
    std::atomic<double> recordedRate{0};

    void take(const float *samples, size_t count)
    {
        ring.write(samples, count);
        dispatch_semaphore_signal(arrived);
    }

private:
    const int rate;
    const size_t frame;
    const call_audio_frame_cb onFrame;
    Ring ring;
    const dispatch_semaphore_t arrived;
    std::atomic<bool> running{true};
    std::thread thread;

    void run()
    {
        pthread_set_qos_class_self_np(QOS_CLASS_USER_INTERACTIVE, 0);
        std::vector<float> samples;
        std::vector<int16_t> pcm(frame);
        while (true) {
            dispatch_semaphore_wait(arrived, DISPATCH_TIME_FOREVER);
            if (!running) {
                return;
            }
            const double from = recordedRate;
            samples.resize(from > 0 ? size_t(std::lround(double(frame) * from / rate)) : frame);
            while (running && ring.waiting() >= samples.size()) {
                ring.read(samples.data(), samples.size());
                for (size_t i = 0; i < frame; ++i) {
                    const float sample = samples[i * samples.size() / frame];
                    pcm[i] = int16_t(std::lround(std::clamp(sample, -1.0f, 1.0f) * 32767));
                }
                onFrame(pcm.data(), int(frame));
            }
        }
    }
};

int routeOf(AVAudioSessionPortDescription *port)
{
    NSString *type = port.portType;
    if ([type isEqualToString:AVAudioSessionPortBuiltInReceiver] || [type isEqualToString:AVAudioSessionPortBuiltInMic]) {
        return CALL_AUDIO_EARPIECE;
    }
    if ([type isEqualToString:AVAudioSessionPortBuiltInSpeaker]) {
        return CALL_AUDIO_SPEAKER;
    }
    if ([type isEqualToString:AVAudioSessionPortBluetoothHFP] || [type isEqualToString:AVAudioSessionPortBluetoothA2DP]
        || [type isEqualToString:AVAudioSessionPortBluetoothLE]) {
        return CALL_AUDIO_BLUETOOTH;
    }
    return CALL_AUDIO_WIRED;
}

void logged(NSString *what, NSError *error)
{
    LOGE("%{public}@: %{public}@", what, error.localizedDescription);
}

/* AVFoundation throws when it doesn't like a format. We'd rather have a call
 * without audio than none. */
BOOL tried(BOOL (^act)(void))
{
    @try {
        return act();
    } @catch (NSException *exception) {
        LOGE("the audio engine: %{public}@", exception.reason);
        return NO;
    }
}

} // namespace

/* The audio of one call. All of this runs on the queue. */
@interface HatterVoice : NSObject
- (instancetype)initWithRate:(int)rate
                       frame:(int)samples
                     speaker:(BOOL)speaker
                     onFrame:(call_audio_frame_cb)onFrame
                    onRoutes:(call_audio_routes_cb)onRoutes;
- (void)stop;
- (void)choose:(int)route;
@end

static HatterVoice *g_voice;

@implementation HatterVoice {
    AVAudioEngine *_engine;
    std::shared_ptr<Playback> _playback;
    std::shared_ptr<Recorder> _recorder;
    call_audio_routes_cb _onRoutes;
    int _rate;
    /* Whether the call uses the loudspeaker if there's no headset. */
    BOOL _speaker;
    /* Host time when we last started the engine. */
    uint64_t _started;
    /* The last route and routes we told the app. */
    int _route, _available;
    NSArray<id<NSObject>> *_observers;
}

- (instancetype)initWithRate:(int)rate
                       frame:(int)samples
                     speaker:(BOOL)speaker
                     onFrame:(call_audio_frame_cb)onFrame
                    onRoutes:(call_audio_routes_cb)onRoutes
{
    if ((self = [super init])) {
        _rate = rate;
        _speaker = speaker;
        _route = -1;
        _onRoutes = onRoutes;
        _playback = std::make_shared<Playback>(rate);
        _recorder = std::make_shared<Recorder>(rate, samples, onFrame);
        std::atomic_store(&playback, _playback);
        [self observe];
        [self start];
        [self tellRoutes];
    }
    return self;
}

- (void)start
{
    [self activate];
    [self build];
}

/* Check if iOS stopped the engine. It does that when another app plays
 * something or when it suspends us. The engine may still say that it's running,
 * so we check when it last played. */
- (BOOL)stopped
{
    AVAudioTime *last = _engine.outputNode.lastRenderTime;
    const uint64_t played = last.hostTimeValid ? std::max(_started, last.hostTime) : _started;
    /* The last render time can be in the future, so we can't subtract the
     * unsigned host times. */
    return [AVAudioTime secondsForHostTime:mach_absolute_time()] - [AVAudioTime secondsForHostTime:played] > 0.5;
}

- (void)activate
{
    /* Allow Bluetooth headsets. We use the number, because the constant has a
     * different name in older SDKs. */
    constexpr AVAudioSessionCategoryOptions handsFree = 0x4;
    AVAudioSession *session = AVAudioSession.sharedInstance;
    NSError *error = nil;
    if (![session setCategory:AVAudioSessionCategoryPlayAndRecord
                         mode:AVAudioSessionModeVoiceChat
                      options:handsFree
                        error:&error]) {
        logged(@"choosing the call's category", error);
    }
    [session setPreferredSampleRate:_rate error:nil];
    [session setPreferredIOBufferDuration:0.01 error:nil];
    if (![session setActive:YES error:&error]) {
        logged(@"activating the audio session", error);
    }
    /* Don't override the route if a headset is connected. */
    if (_speaker && routeOf(session.currentRoute.outputs.firstObject) == CALL_AUDIO_EARPIECE) {
        [session overrideOutputAudioPort:AVAudioSessionPortOverrideSpeaker error:nil];
    }
}

- (void)build
{
    [_engine stop];
    _engine = [[AVAudioEngine alloc] init];
    tried(^{
        [self connect];
        return [self run];
    });
}

- (BOOL)run
{
    NSError *error = nil;
    const BOOL runs = [_engine startAndReturnError:&error];
    if (!runs) {
        logged(@"starting the audio engine", error);
    }
    _started = mach_absolute_time();
    return runs;
}

- (void)connect
{
    AVAudioInputNode *microphone = _engine.inputNode;
    NSError *error = nil;
    /* The simulator has no voice processing. */
    const BOOL processed = [microphone setVoiceProcessingEnabled:YES error:&error];
    if (!processed) {
        logged(@"cancelling the echo", error);
    }
    if (@available(iOS 17, *)) {
        /* By default, voice processing lowers the volume of everything else,
         * including our ring-back tone. */
        microphone.voiceProcessingOtherAudioDuckingConfiguration = {
            .enableAdvancedDucking = NO,
            .duckingLevel = AVAudioVoiceProcessingOtherAudioDuckingLevelMin,
        };
    }
    AVAudioFormat *hardware = [microphone outputFormatForBus:0];
    if (hardware.sampleRate > 0 && hardware.channelCount > 0) {
        /* Only voice processing converts the sample rate. */
        AVAudioFormat *recorded =
            processed ? [[AVAudioFormat alloc] initStandardFormatWithSampleRate:_rate channels:1] : hardware;
        _recorder->recordedRate = recorded.sampleRate;
        std::shared_ptr<Recorder> recorder = _recorder;
        AVAudioSinkNode *sink = [[AVAudioSinkNode alloc]
            initWithReceiverBlock:^OSStatus(const AudioTimeStamp *, AVAudioFrameCount count, const AudioBufferList *input) {
                recorder->take(static_cast<const float *>(input->mBuffers[0].mData), count);
                return noErr;
            }];
        [_engine attachNode:sink];
        [_engine connect:microphone to:sink format:recorded];
    }

    AVAudioFormat *played = [[AVAudioFormat alloc] initWithCommonFormat:AVAudioPCMFormatFloat32
                                                             sampleRate:_rate
                                                               channels:2
                                                            interleaved:NO];
    std::shared_ptr<Playback> playing = _playback;
    AVAudioSourceNode *source = [[AVAudioSourceNode alloc]
        initWithFormat:played
           renderBlock:^OSStatus(BOOL *silent, const AudioTimeStamp *, AVAudioFrameCount count, AudioBufferList *output) {
               float *left = static_cast<float *>(output->mBuffers[0].mData);
               float *right = static_cast<float *>(output->mBuffers[1].mData);
               AVAudioFrameCount done = 0;
               for (float both[2]; done < count && playing->ring.waiting() >= 2; ++done) {
                   playing->ring.read(both, 2);
                   left[done] = both[0];
                   right[done] = both[1];
               }
               std::fill(left + done, left + count, 0.0f);
               std::fill(right + done, right + count, 0.0f);
               *silent = done == 0;
               return noErr;
           }];
    [_engine attachNode:source];
    [_engine connect:source to:_engine.mainMixerNode format:played];
}

- (void)observe
{
    __weak HatterVoice *weak = self;
    NSNotificationCenter *centre = NSNotificationCenter.defaultCenter;
    /* The blocks run later, so we copy what they need. */
    const auto on = [centre, weak](NSNotificationName name, void (^act)(HatterVoice *voice, NSNotification *what)) {
        return [centre addObserverForName:name object:nil queue:nil usingBlock:^(NSNotification *what) {
            dispatch_async(queue, ^{
                HatterVoice *voice = weak;
                if (voice && voice == g_voice) {
                    act(voice, what);
                }
            });
        }];
    };
    _observers = @[
        on(AVAudioSessionRouteChangeNotification, ^(HatterVoice *voice, NSNotification *) { [voice tellRoutes]; }),
        /* The engine stops when the hardware changes. This also happens right
         * after we start a new engine, so we have to keep the same one. */
        on(AVAudioEngineConfigurationChangeNotification, ^(HatterVoice *voice, NSNotification *what) {
            if (what.object == voice->_engine && !tried(^{ return [voice run]; })) {
                [voice build];
            }
        }),
        /* Continue after an interruption (e.g. a phone call). */
        on(AVAudioSessionInterruptionNotification, ^(HatterVoice *voice, NSNotification *what) {
            if ([what.userInfo[AVAudioSessionInterruptionTypeKey] unsignedIntegerValue] == AVAudioSessionInterruptionTypeEnded) {
                [voice start];
            }
        }),
        /* iOS doesn't always tell us that an interruption ended. */
        on(UIApplicationDidBecomeActiveNotification, ^(HatterVoice *voice, NSNotification *) {
            if (voice.stopped) {
                [voice start];
            }
        }),
    ];
}

- (void)stop
{
    for (id<NSObject> observer in _observers) {
        [NSNotificationCenter.defaultCenter removeObserver:observer];
    }
    [_engine stop];
    _engine = nil;
    std::atomic_store(&playback, std::shared_ptr<Playback>());
    _recorder->finish();
    [AVAudioSession.sharedInstance setActive:NO
                                 withOptions:AVAudioSessionSetActiveOptionNotifyOthersOnDeactivation
                                       error:nil];
    dispatch_async(dispatch_get_main_queue(), ^{ UIDevice.currentDevice.proximityMonitoringEnabled = NO; });
}

- (AVAudioSessionPortDescription *)inputFor:(int)route
{
    for (AVAudioSessionPortDescription *port in AVAudioSession.sharedInstance.availableInputs) {
        if (routeOf(port) == route) {
            return port;
        }
    }
    return nil;
}

- (void)choose:(int)route
{
    AVAudioSession *session = AVAudioSession.sharedInstance;
    _speaker = route == CALL_AUDIO_SPEAKER;
    if (_speaker) {
        [session overrideOutputAudioPort:AVAudioSessionPortOverrideSpeaker error:nil];
    } else {
        [session overrideOutputAudioPort:AVAudioSessionPortOverrideNone error:nil];
        /* iOS chooses the output that belongs to this input. */
        [session setPreferredInput:[self inputFor:route] error:nil];
    }
    [self tellRoutes];
}

- (void)tellRoutes
{
    const int route = routeOf(AVAudioSession.sharedInstance.currentRoute.outputs.firstObject);
    const bool wired = route == CALL_AUDIO_WIRED || [self inputFor:CALL_AUDIO_WIRED];
    int available = 1 << CALL_AUDIO_SPEAKER | 1 << route;
    /* iOS doesn't use the earpiece while something is plugged in. */
    available |= wired ? 1 << CALL_AUDIO_WIRED : 1 << CALL_AUDIO_EARPIECE;
    if ([self inputFor:CALL_AUDIO_BLUETOOTH]) {
        available |= 1 << CALL_AUDIO_BLUETOOTH;
    }
    if (route == _route && available == _available) {
        return;
    }
    _route = route;
    _available = available;
    if (_onRoutes) {
        _onRoutes(route, available);
    }
    /* Turn the screen off when the phone is near the ear. */
    dispatch_async(dispatch_get_main_queue(), ^{
        UIDevice.currentDevice.proximityMonitoringEnabled = route == CALL_AUDIO_EARPIECE;
    });
}

@end

/* ---- Tones ---- */

namespace {

/* A note of a tone. Without a frequency, it's a pause. */
struct Note {
    double hz, seconds;
};

/* We use the same tones on the desktop. */
const std::vector<Note> ringtone{{659, 0.4}, {880, 0.4}, {0, 2}};
const std::vector<Note> ringback{{425, 1}, {0, 4}};

/* The notes as a WAV file. */
NSData *wav(const std::vector<Note> &notes)
{
    constexpr uint32_t rate = 24000;
    std::vector<int16_t> samples;
    for (const Note &note : notes) {
        const int length = int(note.seconds * rate);
        /* Fade in and out over 10 ms to avoid clicks. */
        const double fade = std::min(length / 2.0, rate / 100.0);
        for (int i = 0; i < length; ++i) {
            const double level = note.hz > 0 ? std::min({1.0, i / fade, (length - i) / fade}) : 0;
            samples.push_back(int16_t(0.2 * 32767 * level * std::sin(2 * M_PI * note.hz * i / rate)));
        }
    }
    const uint32_t size = uint32_t(samples.size() * sizeof(int16_t));
    struct {
        char riff[4] = {'R', 'I', 'F', 'F'};
        uint32_t rest;
        char wave[8] = {'W', 'A', 'V', 'E', 'f', 'm', 't', ' '};
        uint32_t formatSize = 16;
        uint16_t pcm = 1, channels = 1;
        uint32_t samplesPerSecond = rate, bytesPerSecond = rate * 2;
        uint16_t bytesPerFrame = 2, bits = 16;
        char data[4] = {'d', 'a', 't', 'a'};
        uint32_t dataSize;
    } header;
    header.rest = uint32_t(sizeof(header) - 8 + size);
    header.dataSize = size;
    NSMutableData *file = [NSMutableData dataWithBytes:&header length:sizeof(header)];
    [file appendBytes:samples.data() length:size];
    return file;
}

AVAudioPlayer *ringing;
dispatch_source_t shaking;

void quiet()
{
    [ringing stop];
    ringing = nil;
    if (shaking) {
        dispatch_source_cancel(shaking);
        shaking = nil;
    }
}

void ring(int tone)
{
    enum { Incoming = 1, Outgoing = 2 };
    quiet();
    AVAudioSession *session = AVAudioSession.sharedInstance;
    if (tone != Incoming && tone != Outgoing) {
        if (!g_voice) {
            [session setActive:NO withOptions:AVAudioSessionSetActiveOptionNotifyOthersOnDeactivation error:nil];
        }
        return;
    }
    if (!g_voice) {
        /* The switch on the side of the phone mutes the first, but not the
         * second. */
        [session setCategory:tone == Incoming ? AVAudioSessionCategorySoloAmbient : AVAudioSessionCategoryPlayAndRecord
                        mode:tone == Incoming ? AVAudioSessionModeDefault : AVAudioSessionModeVoiceChat
                     options:0
                       error:nil];
        [session setActive:YES error:nil];
    }
    NSError *error = nil;
    ringing = [[AVAudioPlayer alloc] initWithData:wav(tone == Incoming ? ringtone : ringback) error:&error];
    if (!ringing) {
        logged(@"making a tone", error);
    }
    ringing.numberOfLoops = -1;
    [ringing play];
    if (tone == Incoming) {
        shaking = dispatch_source_create(DISPATCH_SOURCE_TYPE_TIMER, 0, 0, queue);
        dispatch_source_set_timer(shaking, DISPATCH_TIME_NOW, 2 * NSEC_PER_SEC, NSEC_PER_SEC / 10);
        dispatch_source_set_event_handler(shaking, ^{ AudioServicesPlaySystemSound(kSystemSoundID_Vibrate); });
        dispatch_resume(shaking);
    }
}

/* ---- Call audio bridge implementations ---- */

void ios_call_audio_start(int rate, int frame_samples, int speaker, call_audio_frame_cb on_frame,
                          call_audio_routes_cb on_routes)
{
    dispatch_async(queue, ^{
        [g_voice stop];
        g_voice = [[HatterVoice alloc] initWithRate:rate
                                              frame:frame_samples
                                            speaker:speaker != 0
                                            onFrame:on_frame
                                           onRoutes:on_routes];
    });
}

/* This waits for the recorder thread. */
void ios_call_audio_stop(void)
{
    dispatch_sync(queue, ^{
        [g_voice stop];
        g_voice = nil;
    });
}

int ios_call_audio_play(int rate, int channels, const int16_t *samples, int count)
{
    const std::shared_ptr<Playback> playing = std::atomic_load(&playback);
    if (!playing || rate <= 0 || channels <= 0) {
        return 0;
    }
    const size_t frames = size_t(count / channels);
    std::vector<float> stereo(2 * size_t(double(frames) * playing->rate / rate));
    for (size_t i = 0; i < stereo.size(); i += 2) {
        const size_t frame = std::min(frames - 1, i / 2 * size_t(rate) / size_t(playing->rate)) * size_t(channels);
        stereo[i] = samples[frame] / 32768.0f;
        stereo[i + 1] = samples[frame + (channels > 1 ? 1 : 0)] / 32768.0f;
    }
    playing->ring.write(stereo.data(), stereo.size());
    return int(playing->ring.waiting() / 2 * 1000 / size_t(playing->rate));
}

int ios_call_audio_latency(void)
{
    AVAudioSession *session = AVAudioSession.sharedInstance;
    return std::atomic_load(&playback) ? int((session.outputLatency + session.IOBufferDuration) * 1000) : 0;
}

void ios_call_audio_route(int route)
{
    dispatch_async(queue, ^{ [g_voice choose:route]; });
}

void ios_call_audio_tone(int tone)
{
    dispatch_async(queue, ^{ ring(tone); });
}

} // namespace

/* ---- Public API ---- */

/* Set up the iOS call audio bridge. Called from Swift during initialisation. */
void setup_ios_call_audio_bridge(void)
{
    queue = dispatch_queue_create("hatter call audio", DISPATCH_QUEUE_SERIAL);

    static const CallAudioBridge bridge = {
        .start = ios_call_audio_start,
        .stop = ios_call_audio_stop,
        .play = ios_call_audio_play,
        .latency = ios_call_audio_latency,
        .route = ios_call_audio_route,
        .tone = ios_call_audio_tone,
    };
    call_audio_register_impl(&bridge);
}
