// Use of this source code is governed by the BSD-style license in LICENSE.
#import "MUTextMessage.h"

@implementation MUTextMessage
+ (MUTextMessage *)textMessageWithHeading:(NSString *)heading andMessage:(NSString *)msg andEmbeddedLinks:(NSArray *)links andEmbeddedImages:(NSArray *)images andTimestampDate:(NSDate *)timestampDate isSentBySelf:(BOOL)sentBySelf {
    MUTextMessage *m = [MUTextMessage new];
    m->_heading = [heading copy];
    m->_message = [msg copy];
    m->_date = timestampDate;
    m->_sentBySelf = sentBySelf;
    m->_embeddedLinks = [links copy];
    m->_embeddedImages = [images copy];
    if (images.count) {
        NSMutableArray<NSValue *> *sizes = [NSMutableArray arrayWithCapacity:images.count];
        for (UIImage *img in images) [sizes addObject:[NSValue valueWithCGSize:img.size]];
        m->_embeddedImageSizes = sizes;
    } else {
        m->_embeddedImageSizes = @[];
    }
    return m;
}
- (NSInteger)numberOfAttachments { return _embeddedLinks.count + _embeddedImageSizes.count; }
- (BOOL)hasAttachments { return self.numberOfAttachments > 0; }
@end
