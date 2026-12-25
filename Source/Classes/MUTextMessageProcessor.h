// Use of this source code is governed by the BSD-style license in LICENSE.
@interface MUTextMessageProcessor : NSObject
+ (NSString *) processedHTMLFromPlainTextMessage:(NSString *)plain;
@end
