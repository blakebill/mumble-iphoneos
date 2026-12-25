// Use of this source code is governed by the BSD-style license in LICENSE.
#import "MUImageViewController.h"
@import ImageIO;
static NSString *MUNativeImageExt(NSData *d) {
    if (d.length < 12) return nil; const uint8_t *b = d.bytes;
    return (b[0] == 0x89 && b[1] == 'P' && b[2] == 'N' && b[3] == 'G') ? @"png" : (b[0] == 0xFF && b[1] == 0xD8 && b[2] == 0xFF) ? @"jpg" : !memcmp(b, "GIF8", 4) ? @"gif" : (!memcmp(b, "RIFF", 4) && !memcmp(b + 8, "WEBP", 4)) ? @"webp" : nil;
}
static NSURL *MUWritePreviewItem(id item, NSURL *dir, NSUInteger idx) {
    if ([item isKindOfClass:NSData.class]) {
        NSData *d = item; CGImageSourceRef src = CGImageSourceCreateWithData((__bridge CFDataRef)d, (__bridge CFDictionaryRef)@{(__bridge id)kCGImageSourceShouldCache:@NO});
        BOOL ok = src && CGImageSourceGetCount(src) > 0; NSUInteger ori = ok ? [((NSDictionary *)CFBridgingRelease(CGImageSourceCopyPropertiesAtIndex(src, 0, NULL)))[(__bridge id)kCGImagePropertyOrientation] unsignedIntegerValue] : 0;
        if (src) CFRelease(src); if (!ok) return nil;
        NSString *ext = MUNativeImageExt(d);
        if (ext && ori <= 1) { NSURL *u = [dir URLByAppendingPathComponent:[NSString stringWithFormat:@"%@ %lu.%@", NSLocalizedString(@"Image", nil), (unsigned long)idx, ext]]; return [d writeToURL:u options:NSDataWritingAtomic error:nil] ? u : nil; }
        item = [UIImage imageWithData:d]; }
    if (![item isKindOfClass:UIImage.class]) return nil;
    UIImage *img = item, *norm = img;
    if (img.imageOrientation != UIImageOrientationUp) { UIGraphicsImageRendererFormat *f = [UIGraphicsImageRendererFormat preferredFormat]; f.scale = img.scale; norm = [[[UIGraphicsImageRenderer alloc] initWithSize:img.size format:f] imageWithActions:^(UIGraphicsImageRendererContext *c) { [img drawInRect:(CGRect){CGPointZero, img.size}]; }]; }
    NSURL *u = [dir URLByAppendingPathComponent:[NSString stringWithFormat:@"%@ %lu.png", NSLocalizedString(@"Image", nil), (unsigned long)idx]];
    return [UIImagePNGRepresentation(norm) writeToURL:u options:NSDataWritingAtomic error:nil] ? u : nil; }
@interface MUImageViewController () <QLPreviewControllerDataSource> @end
@implementation MUImageViewController { NSURL *_previewDirectory; NSArray<NSURL *> *_previewItems; }
- (id)initWithRawLoader:(void (^)(void (^deliver)(NSArray *items)))loader {
    if (!(self = [super init])) return nil;
    _previewDirectory = [[NSURL fileURLWithPath:NSTemporaryDirectory() isDirectory:YES] URLByAppendingPathComponent:NSUUID.UUID.UUIDString isDirectory:YES];
    _previewItems = @[]; self.dataSource = self; self.contentUnavailableConfiguration = [UIContentUnavailableConfiguration loadingConfiguration]; self.navigationItem.largeTitleDisplayMode = UINavigationItemLargeTitleDisplayModeNever;
    NSURL *dir = _previewDirectory; __weak MUImageViewController *weakSelf = self;
    loader(^(NSArray *rawItems) { dispatch_async(dispatch_get_global_queue(QOS_CLASS_USER_INITIATED, 0), ^{ NSMutableArray *urls = [NSMutableArray array]; if ([NSFileManager.defaultManager createDirectoryAtURL:dir withIntermediateDirectories:YES attributes:nil error:nil]) for (id it in rawItems) @autoreleasepool { NSURL *u = MUWritePreviewItem(it, dir, urls.count + 1); if (u) [urls addObject:u]; } dispatch_async(dispatch_get_main_queue(), ^{ MUImageViewController *c = weakSelf; if (!c) { [NSFileManager.defaultManager removeItemAtURL:dir error:nil]; return; } c->_previewItems = [urls copy]; c.contentUnavailableConfiguration = nil; [c reloadData]; if (urls.count) c.currentPreviewItemIndex = 0; }); }); });
    return self; }
- (id)initWithImages:(NSArray<UIImage *> *)images { return [self initWithRawLoader:^(void (^d)(NSArray *)) { d(images); }]; }
- (id)initWithImageLoader:(MUImageLoader)loader { return [self initWithRawLoader:^(void (^d)(NSArray *)) { loader(d); }]; }
- (id)initWithImageDataLoader:(MUImageDataLoader)loader { return [self initWithRawLoader:^(void (^d)(NSArray *)) { loader(d); }]; }
- (NSInteger)numberOfPreviewItemsInPreviewController:(QLPreviewController *)c { return _previewItems.count; }
- (id<QLPreviewItem>)previewController:(QLPreviewController *)c previewItemAtIndex:(NSInteger)i { return _previewItems[i]; }
- (void)dealloc { if (_previewDirectory) [NSFileManager.defaultManager removeItemAtURL:_previewDirectory error:nil]; }
@end
