/*
 * iOS implementation of the picture bridge.
 *
 * This uses ImageIO. Xcode compiles it, not GHC. Hatter can call it from any
 * thread.
 */

#import "PictureBridgeIOS.h"

#import <ImageIO/ImageIO.h>

#include <math.h>
#include <stdlib.h>

#include "PictureBridge.h"

static CGImageSourceRef openPicture(id source) CF_RETURNS_RETAINED
{
    if ([source isKindOfClass:NSData.class]) {
        return CGImageSourceCreateWithData((__bridge CFDataRef)source, NULL);
    }
    return CGImageSourceCreateWithURL((__bridge CFURLRef)[NSURL fileURLWithPath:source], NULL);
}

static BOOL sizeOf(CGImageSourceRef source, int32_t *width, int32_t *height)
{
    NSDictionary *properties = CFBridgingRelease(CGImageSourceCopyPropertiesAtIndex(source, 0, NULL));
    const int32_t w = [properties[(id)kCGImagePropertyPixelWidth] intValue];
    const int32_t h = [properties[(id)kCGImagePropertyPixelHeight] intValue];
    /* EXIF orientations from 5 swap width and height. */
    const BOOL turned = [properties[(id)kCGImagePropertyOrientation] intValue] >= 5;
    *width = turned ? h : w;
    *height = turned ? w : h;
    return w > 0 && h > 0;
}

/* Decode immediately instead of when the image is first drawn. */
static CGImageRef decode(CGImageSourceRef source, CGFloat longest) CF_RETURNS_RETAINED
{
    NSDictionary *options = @{
        (id)kCGImageSourceCreateThumbnailFromImageAlways : @YES,
        (id)kCGImageSourceCreateThumbnailWithTransform : @YES,
        (id)kCGImageSourceShouldCacheImmediately : @YES,
        (id)kCGImageSourceThumbnailMaxPixelSize : @(longest),
    };
    return CGImageSourceCreateThumbnailAtIndex(source, 0, (__bridge CFDictionaryRef)options);
}

UIImage *hatter_picture(id source, CGFloat longest)
{
    CGImageSourceRef opened = openPicture(source);
    if (!opened) {
        return nil;
    }
    CGImageRef picture = decode(opened, longest);
    CFRelease(opened);
    UIImage *image = picture ? [UIImage imageWithCGImage:picture] : nil;
    CGImageRelease(picture);
    return image;
}

BOOL hatter_picture_size(id source, int32_t *width, int32_t *height)
{
    CGImageSourceRef opened = openPicture(source);
    if (!opened) {
        return NO;
    }
    const BOOL found = sizeOf(opened, width, height);
    CFRelease(opened);
    return found;
}

/* Get the RGBA pixels of an image. Core Graphics only supports premultiplied
 * alpha, so we need to convert the result. */
static uint8_t *pixelsOf(CGImageRef picture, size_t width, size_t height)
{
    uint8_t *pixels = calloc(width * height, 4);
    if (!pixels) {
        return NULL;
    }
    CGColorSpaceRef space = CGColorSpaceCreateWithName(kCGColorSpaceSRGB);
    CGContextRef context = CGBitmapContextCreate(pixels, width, height, 8, width * 4, space,
                                                 (CGBitmapInfo)kCGImageAlphaPremultipliedLast | kCGBitmapByteOrder32Big);
    CGColorSpaceRelease(space);
    if (!context) {
        free(pixels);
        return NULL;
    }
    CGContextDrawImage(context, CGRectMake(0, 0, width, height), picture);
    CGContextRelease(context);
    for (uint8_t *pixel = pixels; pixel < pixels + width * height * 4; pixel += 4) {
        const unsigned alpha = pixel[3];
        if (alpha > 0 && alpha < 255) {
            for (int i = 0; i < 3; i++) {
                pixel[i] = (uint8_t)MIN((pixel[i] * 255 + alpha / 2) / alpha, 255u);
            }
        }
    }
    return pixels;
}

static uint8_t *ios_picture_pixels(const char *path, int32_t max_pixels, int32_t *width, int32_t *height)
{
    @autoreleasepool {
        CGImageSourceRef source = openPicture(@(path));
        if (!source) {
            return NULL;
        }
        uint8_t *pixels = NULL;
        int32_t w, h;
        if (sizeOf(source, &w, &h)) {
            while ((int64_t)w * h > max_pixels && w > 1 && h > 1) {
                w /= 2;
                h /= 2;
            }
            CGImageRef picture = decode(source, MAX(w, h));
            if (picture) {
                pixels = pixelsOf(picture, (size_t)w, (size_t)h);
                *width = w;
                *height = h;
            }
            CGImageRelease(picture);
        }
        CFRelease(source);
        return pixels;
    }
}

static BOOL transparent(CGImageRef picture)
{
    switch (CGImageGetAlphaInfo(picture)) {
    case kCGImageAlphaNone:
    case kCGImageAlphaNoneSkipFirst:
    case kCGImageAlphaNoneSkipLast:
        return NO;
    default:
        return YES;
    }
}

static int32_t ios_picture_shrink(const char *path, const char *out, int32_t longest)
{
    enum { Failed, Jpeg, Png };
    @autoreleasepool {
        CGImageSourceRef source = openPicture(@(path));
        CGImageRef picture = source ? decode(source, longest) : NULL;
        if (source) {
            CFRelease(source);
        }
        if (!picture) {
            return Failed;
        }
        const BOOL clear = transparent(picture);
        NSURL *target = [NSURL fileURLWithPath:@(out)];
        CGImageDestinationRef destination = CGImageDestinationCreateWithURL(
            (__bridge CFURLRef)target, clear ? CFSTR("public.png") : CFSTR("public.jpeg"), 1, NULL);
        BOOL written = NO;
        if (destination) {
            NSDictionary *quality = @{(id)kCGImageDestinationLossyCompressionQuality : @0.85};
            CGImageDestinationAddImage(destination, picture, (__bridge CFDictionaryRef)quality);
            written = CGImageDestinationFinalize(destination);
            CFRelease(destination);
        }
        CGImageRelease(picture);
        if (!written) {
            [NSFileManager.defaultManager removeItemAtURL:target error:nil];
            return Failed;
        }
        return clear ? Png : Jpeg;
    }
}

void setup_ios_picture_bridge(void)
{
    picture_register_impl(ios_picture_pixels, ios_picture_shrink);
}
