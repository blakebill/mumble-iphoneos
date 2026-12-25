// Use of this source code is governed by the BSD-style license in LICENSE.
#import "MUTextMessageProcessor.h"
static void MUAppendEscaped(NSMutableString *out, const unichar *b, NSUInteger lo, NSUInteger hi, BOOL url) {
    NSUInteger run = lo;
    for (NSUInteger i = lo; i < hi; i++) {
        unichar c = b[i];
        NSString *r = c == '&' ? @"&amp;" : c == '<' ? @"&lt;" : c == '>' ? @"&gt;" : (url && c == '"') ? @"&quot;" : (!url && c == '\n') ? @"<br/>" : nil;
        if (!r) continue;
        if (i > run) CFStringAppendCharacters((__bridge CFMutableStringRef)out, b + run, (CFIndex)(i - run));
        [out appendString:r]; run = i + 1;
    }
    if (hi > run) CFStringAppendCharacters((__bridge CFMutableStringRef)out, b + run, (CFIndex)(hi - run));
}
@implementation MUTextMessageProcessor
+ (NSString *)processedHTMLFromPlainTextMessage:(NSString *)plain {
    if (!plain) return nil;
    NSUInteger len = plain.length; if (!len) return @"<p></p>";
    unichar stack[256], *b = len <= 256 ? stack : (unichar *)malloc(len * sizeof(unichar));
    if (!b) return [NSString stringWithFormat:@"<p>%@</p>", plain];
    [plain getCharacters:b range:NSMakeRange(0, len)];
    BOOL hasLink = NO, hasHTML = NO;
    for (NSUInteger i = 0; i < len; i++) { unichar c = b[i]; if (c == '.' || c == ':' || c == '@') hasLink = YES; else if (c == '&' || c == '<' || c == '>' || c == '\n') hasHTML = YES; }
    static NSDataDetector *det; static dispatch_once_t once;
    if (hasLink) dispatch_once(&once, ^{ det = [NSDataDetector dataDetectorWithTypes:NSTextCheckingTypeLink error:nil]; });
    NSArray<NSTextCheckingResult *> *ms = (hasLink && det) ? [det matchesInString:plain options:0 range:NSMakeRange(0, len)] : nil;
    NSMutableString *out = [NSMutableString stringWithCapacity:len + 16 + ms.count * 32]; [out appendString:@"<p>"];
    if (!ms.count && !hasHTML) [out appendString:plain];
    else { NSUInteger last = 0; for (NSTextCheckingResult *m in ms) { NSRange r = m.range; if (r.location < last) continue; MUAppendEscaped(out, b, last, r.location, NO); [out appendString:@"<a href=\""]; MUAppendEscaped(out, b, r.location, NSMaxRange(r), YES); [out appendString:@"\">"]; MUAppendEscaped(out, b, r.location, NSMaxRange(r), YES); [out appendString:@"</a>"]; last = NSMaxRange(r); } MUAppendEscaped(out, b, last, len, NO); }
    [out appendString:@"</p>"]; if (b != stack) free(b); return out;
}
@end
