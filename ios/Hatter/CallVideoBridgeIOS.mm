/*
 * iOS implementation of the call video bridge.
 *
 * This uses AVFoundation to capture frames and vImage to show them. Xcode
 * compiles it, not GHC. Hatter can call it from any thread.
 */

#import <AVFoundation/AVFoundation.h>
#import <Accelerate/Accelerate.h>
#import <UIKit/UIKit.h>

#include <atomic>
#include <cstring>
#include <vector>

extern "C" {
#include "CallVideoBridge.h"

void setup_ios_call_video_bridge(void);
}

/* Defined in UIBridgeIOS.mm. Only call this on the main thread. */
void hatter_show_frame(NSString *stream, UIImage *frame);

#define LOG_TAG "CallVideoBridge"
#include "LogIOS.h"

/* ---- The camera ---- */

/* We run the capture session and receive its frames on this queue. */
static dispatch_queue_t g_queue;

@interface HatterCallCamera : NSObject <AVCaptureVideoDataOutputSampleBufferDelegate>
- (instancetype)initWithFront:(BOOL)front
                  orientation:(AVCaptureVideoOrientation)orientation
                      onFrame:(call_video_frame_cb)onFrame;
- (void)stop;
@end

static HatterCallCamera *g_camera;

/* Number of starts and stops so far. A stop cancels all earlier starts. */
static std::atomic<int> g_turn;

/* Get the orientation of the app. Only call this on the main thread. */
static AVCaptureVideoOrientation orientation(void)
{
    for (UIScene *scene in UIApplication.sharedApplication.connectedScenes) {
        if ([scene isKindOfClass:[UIWindowScene class]]) {
            /* Both kinds of orientation have the same numbers. */
            const UIInterfaceOrientation shown = ((UIWindowScene *)scene).interfaceOrientation;
            if (shown != UIInterfaceOrientationUnknown) {
                return AVCaptureVideoOrientation(shown);
            }
        }
    }
    return AVCaptureVideoOrientationPortrait;
}

@implementation HatterCallCamera {
    AVCaptureSession *_session;
    call_video_frame_cb _onFrame;
    std::vector<uint8_t> _i420;
    /* The orientation of the app at the last frame. */
    std::atomic<AVCaptureVideoOrientation> _held;
}

- (instancetype)initWithFront:(BOOL)front
                  orientation:(AVCaptureVideoOrientation)orientation
                      onFrame:(call_video_frame_cb)onFrame
{
    if ((self = [super init])) {
        _onFrame = onFrame;
        _held = orientation;
        _session = [[AVCaptureSession alloc] init];
        AVCaptureDevice *device = [AVCaptureDevice
            defaultDeviceWithDeviceType:AVCaptureDeviceTypeBuiltInWideAngleCamera
                              mediaType:AVMediaTypeVideo
                               position:front ? AVCaptureDevicePositionFront : AVCaptureDevicePositionBack];
        NSError *error = nil;
        AVCaptureDeviceInput *input = device ? [AVCaptureDeviceInput deviceInputWithDevice:device error:&error] : nil;
        AVCaptureVideoDataOutput *output = [[AVCaptureVideoDataOutput alloc] init];
        if (!input || ![_session canAddInput:input] || ![_session canAddOutput:output]) {
            LOGE("no camera: %{public}@", error.localizedDescription);
            return self;
        }
        output.videoSettings = @{(id)kCVPixelBufferPixelFormatTypeKey : @(kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange)};
        output.alwaysDiscardsLateVideoFrames = YES;
        [output setSampleBufferDelegate:self queue:g_queue];
        [_session beginConfiguration];
        if ([_session canSetSessionPreset:AVCaptureSessionPreset640x480]) {
            _session.sessionPreset = AVCaptureSessionPreset640x480;
        }
        /* Keep the audio session of the call. */
        _session.automaticallyConfiguresApplicationAudioSession = NO;
        [_session addInput:input];
        [_session addOutput:output];
        AVCaptureConnection *connection = [output connectionWithMediaType:AVMediaTypeVideo];
        if (connection.supportsVideoOrientation) {
            connection.videoOrientation = orientation;
        }
        [_session commitConfiguration];
        [_session startRunning];
    }
    return self;
}

- (void)stop
{
    _onFrame = nullptr;
    [_session stopRunning];
}

/* The camera has U and V in turns. We want one after the other. */
- (void)captureOutput:(AVCaptureOutput *)output
    didOutputSampleBuffer:(CMSampleBufferRef)sample
           fromConnection:(AVCaptureConnection *)connection
{
    /* Rotate the picture if the user turned the phone. We skip this frame,
     * because it still has the old orientation. */
    dispatch_async(dispatch_get_main_queue(), ^{ self->_held = orientation(); });
    if (connection.supportsVideoOrientation && connection.videoOrientation != _held) {
        connection.videoOrientation = _held;
        return;
    }
    CVPixelBufferRef frame = CMSampleBufferGetImageBuffer(sample);
    if (!_onFrame || !frame || CVPixelBufferLockBaseAddress(frame, kCVPixelBufferLock_ReadOnly) != kCVReturnSuccess) {
        return;
    }
    const size_t width = CVPixelBufferGetWidth(frame) & ~size_t(1), height = CVPixelBufferGetHeight(frame) & ~size_t(1);
    _i420.resize(width * height * 3 / 2);
    uint8_t *ys = _i420.data(), *us = ys + width * height, *vs = us + width * height / 4;
    const auto *y = static_cast<const uint8_t *>(CVPixelBufferGetBaseAddressOfPlane(frame, 0));
    const auto *uv = static_cast<const uint8_t *>(CVPixelBufferGetBaseAddressOfPlane(frame, 1));
    const size_t yStride = CVPixelBufferGetBytesPerRowOfPlane(frame, 0);
    const size_t uvStride = CVPixelBufferGetBytesPerRowOfPlane(frame, 1);
    for (size_t row = 0; row < height; ++row) {
        std::memcpy(ys + row * width, y + row * yStride, width);
    }
    for (size_t row = 0; row < height / 2; ++row) {
        for (size_t column = 0; column < width / 2; ++column) {
            *us++ = uv[row * uvStride + 2 * column];
            *vs++ = uv[row * uvStride + 2 * column + 1];
        }
    }
    CVPixelBufferUnlockBaseAddress(frame, kCVPixelBufferLock_ReadOnly);
    _onFrame(_i420.data(), int(_i420.size()), int(width), int(height));
}

@end

static void ios_call_video_camera_start(int front, call_video_frame_cb on_frame)
{
    const int turn = ++g_turn;
    dispatch_async(dispatch_get_main_queue(), ^{
        const AVCaptureVideoOrientation held = orientation();
        dispatch_async(g_queue, ^{
            if (turn == g_turn) {
                [g_camera stop];
                g_camera = [[HatterCallCamera alloc] initWithFront:front != 0 orientation:held onFrame:on_frame];
            }
        });
    });
}

static void ios_call_video_camera_stop(void)
{
    ++g_turn;
    dispatch_sync(g_queue, ^{
        [g_camera stop];
        g_camera = nil;
    });
}

/* ---- Showing frames ---- */

/* Convert an I420 frame to an image. Video codecs use BT.601 colours. */
static UIImage *picture(int width, int height, const uint8_t *i420)
{
    static vImage_YpCbCrToARGB conversion;
    static const vImage_Error prepared = [] {
        const vImage_YpCbCrPixelRange range = {16, 128, 235, 240, 255, 0, 255, 1};
        return vImageConvert_YpCbCrToARGB_GenerateConversion(kvImage_YpCbCrToARGBMatrix_ITU_R_601_4, &range, &conversion,
                                                             kvImage420Yp8_Cb8_Cr8, kvImageARGB8888, kvImageNoFlags);
    }();
    if (prepared != kvImageNoError) {
        return nil;
    }
    const size_t w = size_t(width), h = size_t(height), halfWidth = (w + 1) / 2, halfHeight = (h + 1) / 2;
    auto *data = const_cast<uint8_t *>(i420);
    const vImage_Buffer y = {data, h, w, w};
    const vImage_Buffer u = {data + w * h, halfHeight, halfWidth, halfWidth};
    const vImage_Buffer v = {data + w * h + halfWidth * halfHeight, halfHeight, halfWidth, halfWidth};
    NSMutableData *pixels = [NSMutableData dataWithLength:w * h * 4];
    const vImage_Buffer argb = {pixels.mutableBytes, h, w, w * 4};
    const uint8_t order[4] = {0, 1, 2, 3};
    if (vImageConvert_420Yp8_Cb8_Cr8ToARGB8888(&y, &u, &v, &argb, &conversion, order, 255, kvImageNoFlags)
        != kvImageNoError) {
        return nil;
    }
    CGDataProviderRef provider = CGDataProviderCreateWithCFData((__bridge CFDataRef)pixels);
    CGColorSpaceRef space = CGColorSpaceCreateDeviceRGB();
    CGImageRef image = CGImageCreate(w, h, 8, 32, w * 4, space, (CGBitmapInfo)kCGImageAlphaNoneSkipFirst, provider,
                                     nullptr, false, kCGRenderingIntentDefault);
    CGColorSpaceRelease(space);
    CGDataProviderRelease(provider);
    UIImage *shown = image ? [UIImage imageWithCGImage:image] : nil;
    CGImageRelease(image);
    return shown;
}

/* Latest frame of each stream for the main thread. We drop older frames to
 * avoid falling behind. */
static NSMutableDictionary<NSString *, UIImage *> *g_waiting;

static void ios_call_video_show(const char *key, int width, int height, const uint8_t *i420, int length)
{
    if (width <= 0 || height <= 0 || length < width * height + 2 * ((width + 1) / 2) * ((height + 1) / 2)) {
        return;
    }
    @autoreleasepool {
        UIImage *frame = picture(width, height, i420);
        @synchronized(g_waiting) {
            if (g_waiting.count == 0) {
                dispatch_async(dispatch_get_main_queue(), ^{
                    NSDictionary<NSString *, UIImage *> *frames;
                    @synchronized(g_waiting) {
                        frames = [g_waiting copy];
                        [g_waiting removeAllObjects];
                    }
                    [frames enumerateKeysAndObjectsUsingBlock:^(NSString *stream, UIImage *latest, BOOL *) {
                        hatter_show_frame(stream, latest);
                    }];
                });
            }
            g_waiting[@(key)] = frame;
        }
    }
}

/* ---- Public API ---- */

/* Set up the iOS call video bridge. Called from Swift during initialisation. */
void setup_ios_call_video_bridge(void)
{
    g_queue = dispatch_queue_create("hatter call video", DISPATCH_QUEUE_SERIAL);
    g_waiting = [NSMutableDictionary dictionary];

    static const CallVideoBridge bridge = {
        .camera_start = ios_call_video_camera_start,
        .camera_stop = ios_call_video_camera_stop,
        .show = ios_call_video_show,
    };
    call_video_register_impl(&bridge);
}
