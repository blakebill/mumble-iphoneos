// Copyright 2013 The 'Mumble for iOS' Developers. All rights reserved.
// Use of this source code is governed by a BSD-style
// license that can be found in the LICENSE file.

#import "MUTextMessageProcessor.h"

static NSString *MUEscapeHTMLTextChunk(NSString *chunk) {
    if (!chunk.length) return @"";
    NSString *escaped = [chunk stringByReplacingOccurrencesOfString:@"&" withString:@"&amp;"];
    escaped = [escaped stringByReplacingOccurrencesOfString:@"<" withString:@"&lt;"];
    escaped = [escaped stringByReplacingOccurrencesOfString:@">" withString:@"&gt;"];
    return [escaped stringByReplacingOccurrencesOfString:@"\n" withString:@"<br/>"];
}

static NSString *MUEscapeHTMLURLString(NSString *urlString) {
    if (!urlString.length) return @"";
    NSString *escaped = [urlString stringByReplacingOccurrencesOfString:@"&" withString:@"&amp;"];
    escaped = [escaped stringByReplacingOccurrencesOfString:@"\"" withString:@"&quot;"];
    escaped = [escaped stringByReplacingOccurrencesOfString:@"<" withString:@"&lt;"];
    return [escaped stringByReplacingOccurrencesOfString:@">" withString:@"&gt;"];
}

@implementation MUTextMessageProcessor

// processedHTMLFromPlainTextMessage converts the plain text-formatted text message
// in plain to a HTML message that can be sent to another Mumble client.
+ (NSString *) processedHTMLFromPlainTextMessage:(NSString *)plain {
    if (!plain) return nil;
    if (plain.length == 0) return @"<p></p>";

    static NSDataDetector *linkDetector;
    static dispatch_once_t onceToken;
    dispatch_once(&onceToken, ^{
        linkDetector = [NSDataDetector dataDetectorWithTypes:NSTextCheckingTypeLink error:nil];
    });

    if (linkDetector != nil) {
        NSMutableString *output = [NSMutableString stringWithCapacity:plain.length * 2 + 8];
        NSArray<NSTextCheckingResult *> *matches = [linkDetector matchesInString:plain options:0 range:NSMakeRange(0, plain.length)];
        NSUInteger lastIndex = 0;

        [output appendString:@"<p>"];
        for (NSTextCheckingResult *match in matches) {
            NSRange urlRange = match.range;
            if (urlRange.location < lastIndex) continue;
            NSString *beforeURL = [plain substringWithRange:NSMakeRange(lastIndex, urlRange.location - lastIndex)];
            [output appendString:MUEscapeHTMLTextChunk(beforeURL)];

            NSString *rawURL = [plain substringWithRange:urlRange];
            NSString *safeURL = MUEscapeHTMLURLString(rawURL);
            [output appendFormat:@"<a href=\"%@\">%@</a>", safeURL, safeURL];
            lastIndex = NSMaxRange(urlRange);
        }
        NSString *lastChunk = [plain substringWithRange:NSMakeRange(lastIndex, plain.length - lastIndex)];
        [output appendString:MUEscapeHTMLTextChunk(lastChunk)];
        [output appendString:@"</p>"];
        return output;
    }

    return [NSString stringWithFormat:@"<p>%@</p>", MUEscapeHTMLTextChunk(plain)];
}

@end
