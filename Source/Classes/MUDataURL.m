// Use of this source code is governed by the BSD-style license in LICENSE.
#import "MUDataURL.h"

@implementation MUDataURL
+ (NSData *)dataFromDataURL:(NSString *)dataURL {
    if (dataURL.length < 13 || [dataURL rangeOfString:@"data:" options:NSCaseInsensitiveSearch | NSAnchoredSearch].location == NSNotFound) return nil;
    NSUInteger comma = [dataURL rangeOfString:@","].location;
    if (comma == NSNotFound || comma < 12) return nil;
    if ([dataURL rangeOfString:@";base64" options:NSCaseInsensitiveSearch | NSBackwardsSearch | NSAnchoredSearch range:NSMakeRange(5, comma - 5)].location == NSNotFound) return nil;
    NSString *rawPayload = [dataURL substringFromIndex:comma + 1];
    if ([rawPayload rangeOfString:@"%"].location != NSNotFound) rawPayload = [rawPayload stringByRemovingPercentEncoding] ?: rawPayload;
    return [[NSData alloc] initWithBase64EncodedString:rawPayload options:NSDataBase64DecodingIgnoreUnknownCharacters];
}
@end
