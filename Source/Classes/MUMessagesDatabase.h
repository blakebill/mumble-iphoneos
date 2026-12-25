// Use of this source code is governed by the BSD-style license in LICENSE.
#import <UIKit/UIKit.h>
@class MLTextMessage, MUTextMessage;
@interface MUMessagesDatabase : NSObject
@property(nonatomic,copy) void (^messageDidLoad)(NSInteger row, MUTextMessage *message);
- (void)addMessage:(MLTextMessage *)msg withHeading:(NSString *)heading andSentBySelf:(BOOL)selfSent completion:(void (^)(void))completion;
- (void)addMessage:(MLTextMessage *)msg withHeading:(NSString *)heading senderName:(NSString *)senderName senderSession:(NSUInteger)senderSession clusterKey:(NSString *)clusterKey isDirectMessage:(BOOL)isDirectMessage isCustomDestination:(BOOL)isCustomDestination sentBySelf:(BOOL)selfSent completion:(void (^)(MUTextMessage *storedMessage))completion;
- (MUTextMessage *)messageAtIndex:(NSInteger)row;
- (void)prefetchMessagesAtIndexes:(NSIndexSet *)indexes;
- (void)cancelPrefetchAtIndexes:(NSIndexSet *)indexes;
- (void)loadImagesAtIndex:(NSInteger)row completion:(void (^)(NSArray<UIImage *> *images))completion;
- (void)loadImageDataAtIndex:(NSInteger)row completion:(void (^)(NSArray<NSData *> *imageData))completion;
- (void)clearMessageAtIndex:(NSInteger)row;
- (NSInteger)count;
@end
