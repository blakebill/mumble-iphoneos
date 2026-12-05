// Copyright 2009-2012 The 'Mumble for iOS' Developers. All rights reserved.
// Use of this source code is governed by a BSD-style
// license that can be found in the LICENSE file.

#import "MUDataURL.h"

@implementation MUDataURL

+ (NSData *) dataFromDataURL:(NSString *)dataURL {
    if (dataURL.length < 13) return nil;
    if ([dataURL rangeOfString:@"data:" options:NSCaseInsensitiveSearch | NSAnchoredSearch].location == NSNotFound) {
        return nil;
    }
    NSRange commaRange = [dataURL rangeOfString:@","];
    if (commaRange.location == NSNotFound || commaRange.location <= 5) {
        return nil;
    }
    NSString *header = [dataURL substringWithRange:NSMakeRange(5, commaRange.location - 5)];
    NSRange base64Marker = [header rangeOfString:@";base64" options:NSCaseInsensitiveSearch | NSBackwardsSearch];
    if (base64Marker.location == NSNotFound || NSMaxRange(base64Marker) != header.length) {
        return nil;
    }
    NSString *rawPayload = [dataURL substringFromIndex:commaRange.location + 1];
    NSString *unpercented = [rawPayload stringByRemovingPercentEncoding] ?: rawPayload;
    return [[NSData alloc] initWithBase64EncodedString:unpercented options:NSDataBase64DecodingIgnoreUnknownCharacters];
}

@end
