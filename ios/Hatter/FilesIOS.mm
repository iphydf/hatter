#import "FilesIOS.h"
#import "HatterNode.h"
#import "PictureBridgeIOS.h"
#import "PresentIOS.h"

#import <PhotosUI/PhotosUI.h>
#import <QuickLook/QuickLook.h>
#import <UniformTypeIdentifiers/UniformTypeIdentifiers.h>

#include <algorithm>
#include <vector>

extern "C" {
#include "Hatter.h"
}

namespace {

/* A new directory for one file, so we can keep the file's name. The app takes
 * the file from there and deletes the directory. */
NSURL *newDirectory()
{
    NSURL *directory = [[NSURL fileURLWithPath:NSTemporaryDirectory() isDirectory:YES]
        URLByAppendingPathComponent:NSUUID.UUID.UUIDString isDirectory:YES];
    [NSFileManager.defaultManager createDirectoryAtURL:directory
                           withIntermediateDirectories:YES
                                            attributes:nil
                                                 error:nil];
    return directory;
}

enum class How { copy, move, link };

/* Bring a file under this name to a new directory, where the app can read it. */
NSURL *bring(NSURL *file, NSString *name, How how)
{
    NSURL *target = [newDirectory() URLByAppendingPathComponent:name.lastPathComponent];
    NSFileManager *files = NSFileManager.defaultManager;
    const BOOL there = how == How::copy ? [files copyItemAtURL:file toURL:target error:nil]
        : how == How::move              ? [files moveItemAtURL:file toURL:target error:nil]
                                        : [files linkItemAtURL:file toURL:target error:nil];
    return there ? target : nil;
}

NSURLResourceKey const nameKey = @"me.jappie.hatter.name";

/* Move or copy a file that the user picked. Hatter promises ASCII paths, so we
 * keep the original name in the URL. */
NSURL *take(NSURL *file, How how)
{
    NSString *name = file.lastPathComponent;
    NSString *ascii = [name stringByReplacingOccurrencesOfString:@"[^A-Za-z0-9._-]"
                                                      withString:@"_"
                                                         options:NSRegularExpressionSearch
                                                           range:NSMakeRange(0, name.length)];
    NSURL *taken = bring(file, ascii, how);
    [taken setTemporaryResourceValue:name forKey:nameKey];
    return taken;
}

void report(NSArray<NSURL *> *files, NSString *purpose)
{
    for (NSURL *file in files) {
        NSNumber *size = nil;
        [file getResourceValue:&size forKey:NSURLFileSizeKey error:nil];
        NSString *name = nil;
        [file getResourceValue:&name forKey:nameKey error:nil];
        haskellOnFilePicked(hatter_context(), purpose.UTF8String, file.fileSystemRepresentation,
                            (name ?: file.lastPathComponent).UTF8String, size.longLongValue);
    }
}

/* The picture cut to a square PNG of the first side with at most limit bytes,
 * or nil if none is small enough. */
NSData *squarePng(UIImage *picture, const std::vector<int32_t> &sides, int32_t limit)
{
    const CGSize size = picture.size;
    const CGFloat shorter = std::min(size.width, size.height);
    if (shorter <= 0) {
        return nil;
    }
    UIGraphicsImageRendererFormat *format = [UIGraphicsImageRendererFormat preferredFormat];
    format.scale = 1;
    for (const int32_t side : sides) {
        const CGFloat zoom = side / shorter;
        const CGRect whole = CGRectMake((side - size.width * zoom) / 2, (side - size.height * zoom) / 2,
                                        size.width * zoom, size.height * zoom);
        UIGraphicsImageRenderer *renderer = [[UIGraphicsImageRenderer alloc] initWithSize:CGSizeMake(side, side)
                                                                                   format:format];
        NSData *png = [renderer PNGDataWithActions:^(UIGraphicsImageRendererContext *) { [picture drawInRect:whole]; }];
        if (png.length <= NSUInteger(limit)) {
            return png;
        }
    }
    return nil;
}

} // namespace

/* State of an open picker. We need to retain it, because UIKit doesn't retain
 * delegates. */
@interface HatterPicker : NSObject <PHPickerViewControllerDelegate, UIDocumentPickerDelegate,
                                    UIImagePickerControllerDelegate, UINavigationControllerDelegate,
                                    QLPreviewControllerDataSource, QLPreviewControllerDelegate>
/* Called with the chosen files. */
@property (nonatomic, copy) void (^picked)(NSArray<NSURL *> *files);
/* The file to show or save. */
@property (nonatomic, strong) NSURL *file;
@end

static HatterPicker *g_picker;

@implementation HatterPicker

- (void)present:(UIViewController *)controller
{
    g_picker = self;
    hatter_present(controller);
}

- (void)done
{
    if (g_picker == self) {
        g_picker = nil;
    }
}

/* ---- Photos ---- */

- (void)showPhotos:(NSInteger)most
{
    PHPickerConfiguration *configuration = [[PHPickerConfiguration alloc] init];
    configuration.filter = PHPickerFilter.imagesFilter;
    configuration.selectionLimit = most;
    /* Other clients can't show HEIC. */
    configuration.preferredAssetRepresentationMode = PHPickerConfigurationAssetRepresentationModeCompatible;
    PHPickerViewController *controller = [[PHPickerViewController alloc] initWithConfiguration:configuration];
    controller.delegate = self;
    [self present:controller];
}

- (void)picker:(PHPickerViewController *)controller didFinishPicking:(NSArray<PHPickerResult *> *)results
{
    [controller dismissViewControllerAnimated:YES completion:nil];
    /* Keep the order that the user picked them in. */
    NSMutableDictionary<NSNumber *, NSURL *> *files = [NSMutableDictionary dictionary];
    dispatch_group_t loading = dispatch_group_create();
    [results enumerateObjectsUsingBlock:^(PHPickerResult *result, NSUInteger index, BOOL *) {
        dispatch_group_enter(loading);
        [result.itemProvider
            loadFileRepresentationForTypeIdentifier:UTTypeImage.identifier
                                  completionHandler:^(NSURL *file, NSError *) {
                                      /* The file is gone after this. */
                                      NSURL *copy = file ? take(file, How::copy) : nil;
                                      @synchronized(files) {
                                          files[@(index)] = copy;
                                      }
                                      dispatch_group_leave(loading);
                                  }];
    }];
    dispatch_group_notify(loading, dispatch_get_main_queue(), ^{
        NSMutableArray<NSURL *> *ordered = [NSMutableArray array];
        for (NSUInteger i = 0; i < results.count; i++) {
            if (files[@(i)]) {
                [ordered addObject:files[@(i)]];
            }
        }
        if (ordered.count < results.count) {
            hatter_toast(@"Couldn't open the picture");
        }
        self.picked(ordered);
        [self done];
    });
}

/* ---- Files ---- */

- (void)showFiles:(NSString *)mimeType several:(BOOL)several
{
    /* iOS makes up a type if it doesn't know one, for example for all files.
     * The user can't pick any file then. */
    UTType *type = [UTType typeWithMIMEType:mimeType];
    if (!type.declared) {
        type = UTTypeData;
    }
    UIDocumentPickerViewController *controller =
        [[UIDocumentPickerViewController alloc] initForOpeningContentTypes:@[ type ] asCopy:YES];
    controller.allowsMultipleSelection = several;
    controller.delegate = self;
    [self present:controller];
}

- (void)save
{
    UIDocumentPickerViewController *controller =
        [[UIDocumentPickerViewController alloc] initForExportingURLs:@[ self.file ] asCopy:YES];
    controller.delegate = self;
    [self present:controller];
}

- (void)documentPicker:(UIDocumentPickerViewController *)controller didPickDocumentsAtURLs:(NSArray<NSURL *> *)files
{
    if (self.file) {
        hatter_toast(@"Saved");
        [self forget];
        return;
    }
    NSMutableArray<NSURL *> *ours = [NSMutableArray array];
    for (NSURL *file in files) {
        NSURL *moved = take(file, How::move);
        if (moved) {
            [ours addObject:moved];
        }
    }
    self.picked(ours);
    [self done];
}

- (void)documentPickerWasCancelled:(UIDocumentPickerViewController *)controller
{
    [self forget];
}

/* Delete the temporary file. */
- (void)forget
{
    if (self.file) {
        [NSFileManager.defaultManager removeItemAtURL:self.file.URLByDeletingLastPathComponent error:nil];
    }
    [self done];
}

/* ---- Camera ---- */

- (void)showCamera
{
    if (![UIImagePickerController isSourceTypeAvailable:UIImagePickerControllerSourceTypeCamera]) {
        hatter_toast(@"No camera");
        return;
    }
    UIImagePickerController *controller = [[UIImagePickerController alloc] init];
    controller.sourceType = UIImagePickerControllerSourceTypeCamera;
    controller.delegate = self;
    [self present:controller];
}

- (void)imagePickerController:(UIImagePickerController *)controller
    didFinishPickingMediaWithInfo:(NSDictionary<UIImagePickerControllerInfoKey, id> *)info
{
    [controller dismissViewControllerAnimated:YES completion:nil];
    UIImage *taken = info[UIImagePickerControllerOriginalImage];
    /* Encode in the background, because this takes a while. */
    dispatch_async(dispatch_get_global_queue(QOS_CLASS_USER_INITIATED, 0), ^{
        NSDateFormatter *now = [[NSDateFormatter alloc] init];
        now.locale = [NSLocale localeWithLocaleIdentifier:@"en_US_POSIX"];
        now.dateFormat = @"'IMG_'yyyyMMdd'_'HHmmss'.jpg'";
        NSURL *file = [newDirectory() URLByAppendingPathComponent:[now stringFromDate:NSDate.date]];
        const BOOL written = [UIImageJPEGRepresentation(taken, 0.9) writeToURL:file atomically:YES];
        dispatch_async(dispatch_get_main_queue(), ^{
            self.picked(written ? @[ file ] : @[]);
            [self done];
        });
    });
}

- (void)imagePickerControllerDidCancel:(UIImagePickerController *)controller
{
    [controller dismissViewControllerAnimated:YES completion:nil];
    [self done];
}

/* ---- Showing a file ---- */

- (void)showFile
{
    QLPreviewController *controller = [[QLPreviewController alloc] init];
    controller.dataSource = self;
    controller.delegate = self;
    [self present:controller];
}

- (NSInteger)numberOfPreviewItemsInPreviewController:(QLPreviewController *)controller
{
    return 1;
}

- (id<QLPreviewItem>)previewController:(QLPreviewController *)controller previewItemAtIndex:(NSInteger)index
{
    return self.file;
}

- (void)previewControllerDidDismiss:(QLPreviewController *)controller
{
    [self forget];
}

@end

namespace {

/* A picker that tells the app about the files. The app gets the purpose back with
 * each of them. */
HatterPicker *newPicker(const char *purpose)
{
    HatterPicker *picker = [[HatterPicker alloc] init];
    NSString *given = @(purpose);
    picker.picked = ^(NSArray<NSURL *> *files) { report(files, given); };
    return picker;
}

void pick(const char *purpose, const char *mimeType, BOOL several)
{
    HatterPicker *picker = newPicker(purpose);
    NSString *type = @(mimeType);
    if ([type hasPrefix:@"image/"]) {
        [picker showPhotos:several ? 0 : 1];
    } else {
        [picker showFiles:type several:several];
    }
}

void pickFile(const char *purpose, const char *mimeType)
{
    pick(purpose, mimeType, NO);
}

void pickFiles(const char *purpose, const char *mimeType)
{
    pick(purpose, mimeType, YES);
}

void capturePicture(const char *purpose)
{
    [newPicker(purpose) showCamera];
}

void pickPicture(const int32_t *sides, int32_t count, int32_t limit)
{
    const std::vector<int32_t> wanted(sides, sides + count);
    const int32_t largest = wanted.empty() ? 0 : *std::max_element(wanted.begin(), wanted.end());
    HatterPicker *picker = [[HatterPicker alloc] init];
    picker.picked = ^(NSArray<NSURL *> *files) {
        NSURL *file = files.firstObject;
        if (!file) {
            return;
        }
        /* Room for a picture that's four times as long as it's wide. */
        NSData *png = squarePng(hatter_picture(file.path, 4 * largest), wanted, limit);
        [NSFileManager.defaultManager removeItemAtURL:file.URLByDeletingLastPathComponent error:nil];
        if (png) {
            haskellOnPicturePicked(hatter_context(), (const uint8_t *)png.bytes, int32_t(png.length));
        } else {
            hatter_toast(@"Couldn't use the picture");
        }
    };
    [picker showPhotos:1];
}

void openFile(const char *path, const char *name)
{
    HatterPicker *picker = [[HatterPicker alloc] init];
    /* iOS shows the name of the file, so we give it a link with the right one. */
    picker.file = bring([NSURL fileURLWithPath:@(path)], @(name), How::link);
    if (picker.file) {
        [picker showFile];
    } else {
        hatter_toast(@"Couldn't open the file");
    }
}

void saveFile(const char *path, const char *name, const char *)
{
    HatterPicker *picker = [[HatterPicker alloc] init];
    picker.file = bring([NSURL fileURLWithPath:@(path)], @(name), How::move);
    if (picker.file) {
        [picker save];
    } else {
        hatter_toast(@"Couldn't save");
    }
}

int32_t imageSize(const char *path, int32_t *width, int32_t *height)
{
    return hatter_picture_size(@(path), width, height);
}

} // namespace

void hatter_add_files(UIBridgeCallbacks *callbacks)
{
    callbacks->pickFile = pickFile;
    callbacks->pickFiles = pickFiles;
    callbacks->capturePicture = capturePicture;
    callbacks->pickPicture = pickPicture;
    callbacks->openFile = openFile;
    callbacks->saveFile = saveFile;
    callbacks->imageSize = imageSize;
}
