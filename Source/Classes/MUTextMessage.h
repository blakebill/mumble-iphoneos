// Use of this source code is governed by the BSD-style license in LICENSE.
#import <UIKit/UIKit.h>
@interface MUTextMessage : NSObject
+ (MUTextMessage *)textMessageWithHeading:(NSString *)heading andMessage:(NSString *)msg andEmbeddedLinks:(NSArray *)links andEmbeddedImages:(NSArray *)images andTimestampDate:(NSDate *)timestampDate isSentBySelf:(BOOL)sentBySelf;
@property(nonatomic,readonly,copy) NSString *heading, *message;
@property(nonatomic,readonly,strong) NSDate *date;
@property(nonatomic,readonly,copy) NSArray *embeddedLinks, *embeddedImages;
@property(nonatomic,readonly,getter=isSentBySelf) BOOL sentBySelf;
@property(nonatomic,copy) NSArray<NSValue *> *embeddedImageSizes;
@property(nonatomic,copy) NSString *senderName, *clusterKey, *effectIdentifier, *replyAuthor, *replyPreview;
@property(nonatomic) NSUInteger senderSession;
@property(nonatomic) BOOL isDirectMessage, isCustomDestination;
- (NSInteger)numberOfAttachments;
- (BOOL)hasAttachments;
@end
