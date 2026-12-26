/*
 * Read image files and apply their EXIF orientation.
 */

#pragma once

#import <UIKit/UIKit.h>

#ifdef __cplusplus
extern "C" {
#endif

/* Read an image and scale it down to this maximum side length. The source is the
 * path of a file or NSData. This can be called from any thread. Returns nil on
 * failure. */
UIImage *hatter_picture(id source, CGFloat longest);

/* Get the width and height that a picture shows at. */
BOOL hatter_picture_size(id source, int32_t *width, int32_t *height);

/* Called from Swift during initialisation. */
void setup_ios_picture_bridge(void);

#ifdef __cplusplus
}
#endif
