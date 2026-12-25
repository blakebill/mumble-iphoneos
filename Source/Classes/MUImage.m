// Copyright 2009-2012 The 'Mumble for iOS' Developers. All rights reserved.
// Use of this source code is governed by the BSD-style license in LICENSE.
#import "MUImage.h"
#include <zlib.h>
@implementation MUImage
+ (UIImage *)tableViewCellImageFromImage:(UIImage *)src {
    if (src.size.height <= 0) return nil;
    CGSize sz = CGSizeMake(src.size.width * 44.0 / src.size.height, 44.0); CGRect r = {CGPointZero, sz};
    return [[[UIGraphicsImageRenderer alloc] initWithSize:sz] imageWithActions:^(UIGraphicsImageRendererContext *ctx) { [[UIBezierPath bezierPathWithRoundedRect:r cornerRadius:10] addClip]; [src drawInRect:r]; }];
}
+ (UIImage *)symbolNamed:(NSString *)name pointSize:(CGFloat)pt {
    if (!name.length) return nil;
    static NSCache<NSString *, UIImage *> *c; static dispatch_once_t o; dispatch_once(&o, ^{ c = [NSCache new]; c.countLimit = 64; });
    NSString *k = [NSString stringWithFormat:@"%@@%.1f", name, pt]; UIImage *img = [c objectForKey:k];
    if (!img) { img = [UIImage systemImageNamed:name withConfiguration:[UIImageSymbolConfiguration configurationWithPointSize:pt weight:UIImageSymbolWeightMedium]]; if (img) [c setObject:img forKey:k]; }
    return img;
}
static UIImage *MUCachedListSymbol(NSUInteger idx) {
    static UIImage *s[4]; static dispatch_once_t o;
    dispatch_once(&o, ^{ NSString *n[4] = {@"speaker.wave.2", @"speaker.wave.2.fill", @"person.fill", @"person.wave.2.fill"}; for (NSUInteger i = 0; i < 4; i++) s[i] = [[MUImage symbolNamed:n[i] pointSize:22] imageWithRenderingMode:UIImageRenderingModeAlwaysTemplate]; });
    return s[idx];
}
+ (UIImage *)channelSymbolForCurrentChannel:(BOOL)cur { return MUCachedListSymbol(cur ? 1 : 0); }
+ (UIImage *)userTalkSymbolForState:(NSInteger)s { return MUCachedListSymbol(s != 0 ? 3 : 2); }
+ (UIColor *)userTalkColorForState:(NSInteger)s { return s == 0 ? UIColor.secondaryLabelColor : UIColor.systemGreenColor; }
+ (UIImage *)imageFromMumbleTextureData:(NSData *)data {
    if (!data.length) return nil;
    UIImage *img = [UIImage imageWithData:data]; if (img || data.length <= 4) return img;
    const uint8_t *b = (const uint8_t *)data.bytes; uint32_t exp = ((uint32_t)b[0] << 24) | ((uint32_t)b[1] << 16) | ((uint32_t)b[2] << 8) | b[3];
    if (exp != 600u * 60u * 4u) return nil;
    NSMutableData *raw = [NSMutableData dataWithLength:exp]; uLongf dlen = exp;
    if (uncompress((Bytef *)raw.mutableBytes, &dlen, b + 4, (uLong)(data.length - 4)) != Z_OK || dlen != exp) return nil;
    CGColorSpaceRef sp = CGColorSpaceCreateDeviceRGB(); CGDataProviderRef pr = CGDataProviderCreateWithCFData((__bridge CFDataRef)raw);
    CGImageRef cg = CGImageCreate(600, 60, 8, 32, 2400, sp, (CGBitmapInfo)kCGBitmapByteOrder32Little | (CGBitmapInfo)kCGImageAlphaPremultipliedFirst, pr, NULL, true, kCGRenderingIntentDefault);
    UIImage *leg = cg ? [UIImage imageWithCGImage:cg] : nil; if (cg) CGImageRelease(cg); CGDataProviderRelease(pr); CGColorSpaceRelease(sp); return leg;
} @end
