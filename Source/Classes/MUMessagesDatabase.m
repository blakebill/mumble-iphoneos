// Copyright 2009-2026 The 'Mumble for iOS' Developers. All rights reserved.
// Use of this source code is governed by the BSD-style license in LICENSE.

#import "MUMessagesDatabase.h"
#import "MUTextMessage.h"
#import "MUDataURL.h"
#import "MLClient.h"
#import "FMDatabase.h"
@import ImageIO;

@interface MUStoredMessage : NSObject
@property(nonatomic) int64_t identifier;
@property(nonatomic,strong) MUTextMessage *metadata;
@property(nonatomic,copy) NSArray<NSData *> *fallbackImages;
@end
@implementation MUStoredMessage
@end

@interface MUPreviewRequest : NSObject
@property(atomic) BOOL cancelled;
@property(nonatomic) BOOL prefetch;
@end
@implementation MUPreviewRequest
@end

static NSString *MUUnescapeHTMLPlainText(NSString *htmlFragment) {
    if (!htmlFragment.length) return @"";
    NSString *text = [htmlFragment stringByReplacingOccurrencesOfString:@"(?is)<(style|head)\\b[^>]*>.*?</\\1\\s*>" withString:@"" options:NSRegularExpressionSearch range:NSMakeRange(0, htmlFragment.length)];
    text = [text stringByReplacingOccurrencesOfString:@"(?i)<br\\s*/?>|</p\\s*>" withString:@"\n" options:NSRegularExpressionSearch range:NSMakeRange(0, text.length)];
    text = [text stringByReplacingOccurrencesOfString:@"<[^>]*>" withString:@"" options:NSRegularExpressionSearch range:NSMakeRange(0, text.length)];
    NSDictionary *entities = @{@"&lt;":@"<", @"&gt;":@">", @"&quot;":@"\"", @"&apos;":@"'", @"&nbsp;":@" "};
    for (NSString *entity in entities) text = [text stringByReplacingOccurrencesOfString:entity withString:entities[entity]];
    text = [text stringByReplacingOccurrencesOfString:@"&amp;" withString:@"&"];
    return [text stringByTrimmingCharactersInSet:NSCharacterSet.whitespaceAndNewlineCharacterSet];
}

static void MUExtractRichHTMLMetadata(MLTextMessage *message,
                                      NSString **outBodyText,
                                      NSString **outEffect,
                                      NSString **outReplyAuthor,
                                      NSString **outReplyPreview) {
    NSString *html = message.HTMLString ?: @"";
    NSString *effect = nil;
    NSString *replyAuthor = nil;
    NSString *replyPreview = nil;

    if (html.length > 0) {
        static NSRegularExpression *effectRegex;
        static NSRegularExpression *replyRegex;
        static dispatch_once_t onceToken;
        dispatch_once(&onceToken, ^{
            effectRegex = [NSRegularExpression regularExpressionWithPattern:@"data-mumble-effect\\s*=\\s*['\"]([a-z_]+)['\"]" options:NSRegularExpressionCaseInsensitive error:nil];
            replyRegex = [NSRegularExpression regularExpressionWithPattern:@"<blockquote[^>]*data-mumble-reply\\s*=\\s*['\"]([^'\"]*)['\"][^>]*>(.*?)</blockquote\\s*>" options:NSRegularExpressionCaseInsensitive | NSRegularExpressionDotMatchesLineSeparators error:nil];
        });

        NSTextCheckingResult *effMatch = [effectRegex firstMatchInString:html options:0 range:NSMakeRange(0, html.length)];
        if (effMatch && effMatch.numberOfRanges > 1) {
            effect = [[html substringWithRange:[effMatch rangeAtIndex:1]] lowercaseString];
        }

        NSTextCheckingResult *repMatch = [replyRegex firstMatchInString:html options:0 range:NSMakeRange(0, html.length)];
        if (repMatch && repMatch.numberOfRanges > 2) {
            replyAuthor = MUUnescapeHTMLPlainText([html substringWithRange:[repMatch rangeAtIndex:1]]);
            NSString *rawQuote = MUUnescapeHTMLPlainText([html substringWithRange:[repMatch rangeAtIndex:2]]);
            if ([rawQuote hasPrefix:@">"]) {
                rawQuote = [[rawQuote substringFromIndex:1] stringByTrimmingCharactersInSet:NSCharacterSet.whitespaceCharacterSet];
            }
            if (replyAuthor.length > 0) {
                NSString *prefix = [replyAuthor stringByAppendingString:@":"];
                if ([rawQuote hasPrefix:prefix]) {
                    rawQuote = [[rawQuote substringFromIndex:prefix.length] stringByTrimmingCharactersInSet:NSCharacterSet.whitespaceCharacterSet];
                }
            }
            replyPreview = rawQuote;
            NSString *remainingHTML = [html stringByReplacingCharactersInRange:repMatch.range withString:@""];
            if (outBodyText) *outBodyText = MUUnescapeHTMLPlainText(remainingHTML);
            if (outEffect) *outEffect = effect;
            if (outReplyAuthor) *outReplyAuthor = replyAuthor;
            if (outReplyPreview) *outReplyPreview = replyPreview;
            return;
        }
    }

    if (outBodyText) *outBodyText = [message.plainTextString stringByTrimmingCharactersInSet:NSCharacterSet.whitespaceAndNewlineCharacterSet] ?: @"";
    if (outEffect) *outEffect = effect;
    if (outReplyAuthor) *outReplyAuthor = nil;
    if (outReplyPreview) *outReplyPreview = nil;
}

static UIImage *MUMessageThumbnail(NSData *data, NSUInteger edge, CGSize *originalSize) {
    CGImageSourceRef source=CGImageSourceCreateWithData((__bridge CFDataRef)data, (__bridge CFDictionaryRef)@{(__bridge NSString *)kCGImageSourceShouldCache:@NO});
    if (!source) return nil;
    NSDictionary *properties=CFBridgingRelease(CGImageSourceCopyPropertiesAtIndex(source,0,NULL));
    CGFloat width=[properties[(__bridge NSString *)kCGImagePropertyPixelWidth] doubleValue], height=[properties[(__bridge NSString *)kCGImagePropertyPixelHeight] doubleValue];
    NSUInteger orientation=[properties[(__bridge NSString *)kCGImagePropertyOrientation] unsignedIntegerValue];
    NSDictionary *options=@{(__bridge NSString *)kCGImageSourceCreateThumbnailFromImageAlways:@YES, (__bridge NSString *)kCGImageSourceCreateThumbnailWithTransform:@YES, (__bridge NSString *)kCGImageSourceShouldCacheImmediately:@YES, (__bridge NSString *)kCGImageSourceThumbnailMaxPixelSize:@(edge)};
    CGImageRef thumbnail=CGImageSourceCreateThumbnailAtIndex(source,0,(__bridge CFDictionaryRef)options);
    CFRelease(source);
    if (!thumbnail) return nil;
    UIImage *image=[UIImage imageWithCGImage:thumbnail];CGImageRelease(thumbnail);
    if (originalSize) *originalSize=width>0 && height>0 ? (orientation>=5 && orientation<=8 ? CGSizeMake(height,width) : CGSizeMake(width,height)) : image.size;
    return image;
}

static NSUInteger MUThumbnailEdge(NSUInteger count) {
    return MAX(1,(NSUInteger)floor(MIN(1280,sqrt(12.0*1024*1024/(4*MAX(count,1))))));
}

static NSUInteger MUMessageImageCost(MUTextMessage *message) {
    NSUInteger cost=0;
    for (UIImage *image in message.embeddedImages) cost+=(NSUInteger)(image.size.width*image.scale*image.size.height*image.scale*4);
    return cost;
}

static MUTextMessage *MUMessageWithImages(MUTextMessage *metadata, NSArray<UIImage *> *images) {
    MUTextMessage *message=[MUTextMessage textMessageWithHeading:metadata.heading andMessage:metadata.message andEmbeddedLinks:metadata.embeddedLinks andEmbeddedImages:images andTimestampDate:metadata.date isSentBySelf:metadata.isSentBySelf];
    message.embeddedImageSizes = metadata.embeddedImageSizes;
    message.senderName = metadata.senderName;
    message.senderSession = metadata.senderSession;
    message.clusterKey = metadata.clusterKey;
    message.isDirectMessage = metadata.isDirectMessage;
    message.isCustomDestination = metadata.isCustomDestination;
    message.effectIdentifier = metadata.effectIdentifier;
    message.replyAuthor = metadata.replyAuthor;
    message.replyPreview = metadata.replyPreview;
    return message;
}

@implementation MUMessagesDatabase {
    dispatch_queue_t _queue;
    FMDatabase *_db;
    NSMutableArray<MUStoredMessage *> *_records;
    NSCache<NSNumber *,MUTextMessage *> *_previewCache;
    NSMutableDictionary<NSNumber *,MUPreviewRequest *> *_previewRequests;
}
- (id)init {
    if ((self=[super init])) {
        _records=[NSMutableArray array];_previewRequests=[NSMutableDictionary dictionary];
        _previewCache=[NSCache new];_previewCache.countLimit=128;_previewCache.totalCostLimit=24*1024*1024;
        _queue=dispatch_queue_create("com.rubycore.mumble.messages",dispatch_queue_attr_make_with_autorelease_frequency(DISPATCH_QUEUE_SERIAL,DISPATCH_AUTORELEASE_FREQUENCY_WORK_ITEM));
        NSString *path=[NSTemporaryDirectory() stringByAppendingPathComponent:[NSString stringWithFormat:@"msg-%@.db",NSUUID.UUID.UUIDString]];
        _db=[[FMDatabase alloc]initWithPath:path];
        dispatch_async(_queue, ^{
            if (![self->_db open]) NSLog(@"Message storage unavailable: %@",self->_db.lastErrorMessage);
            [self->_db executeUpdate:@"CREATE TABLE IF NOT EXISTS msg (id INTEGER PRIMARY KEY AUTOINCREMENT, plist BLOB)"];
            [self->_db executeUpdate:@"PRAGMA journal_mode=MEMORY"];
            [self->_db executeUpdate:@"PRAGMA synchronous=OFF"];
        });
    }
    return self;
}
- (void)dealloc {
    FMDatabase *database=_db;NSString *path=database.databasePath;
    dispatch_async(_queue, ^{ [database close];if(path)[NSFileManager.defaultManager removeItemAtPath:path error:nil]; });
}
- (NSInteger)count { NSAssert(NSThread.isMainThread,@"Message snapshots belong to the UI thread");return _records.count; }

- (void)addMessage:(MLTextMessage *)message withHeading:(NSString *)heading andSentBySelf:(BOOL)selfSent completion:(void (^)(void))completion {
    NSString *cluster = [NSString stringWithFormat:@"%@:%@", selfSent ? @"self" : @"in", heading ?: @""];
    [self addMessage:message
         withHeading:heading
          senderName:nil
       senderSession:0
          clusterKey:cluster
     isDirectMessage:NO
 isCustomDestination:NO
          sentBySelf:selfSent
          completion:^(MUTextMessage *storedMessage) {
        if (completion) completion();
    }];
}

- (void)addMessage:(MLTextMessage *)message
       withHeading:(NSString *)heading
        senderName:(NSString *)senderName
     senderSession:(NSUInteger)senderSession
        clusterKey:(NSString *)clusterKey
   isDirectMessage:(BOOL)isDirectMessage
isCustomDestination:(BOOL)isCustomDestination
        sentBySelf:(BOOL)selfSent
        completion:(void (^)(MUTextMessage *storedMessage))completion {
    NSDate *receivedAt=NSDate.date;
    dispatch_async(_queue, ^{
        NSMutableArray<NSData *> *dataImages=[NSMutableArray array];
        NSMutableArray<UIImage *> *previews=[NSMutableArray array];
        NSMutableArray<NSValue *> *sizes=[NSMutableArray array];
        NSUInteger edge=MUThumbnailEdge(message.embeddedImages.count);
        for(NSString *url in message.embeddedImages) {
            @autoreleasepool {
                NSData *data=[MUDataURL dataFromDataURL:url];CGSize size=CGSizeZero;
                UIImage *preview=data ? MUMessageThumbnail(data,edge,&size) : nil;
                if(preview){[dataImages addObject:data];[previews addObject:preview];[sizes addObject:[NSValue valueWithCGSize:size]];}
            }
        }
        NSString *text = nil;
        NSString *effect = nil;
        NSString *replyAuthor = nil;
        NSString *replyPreview = nil;
        MUExtractRichHTMLMetadata(message, &text, &effect, &replyAuthor, &replyPreview);

        NSArray *links=message.embeddedLinks ?: @[];
        NSMutableDictionary *record = [@{
            @"heading": heading ?: @"",
            @"msg": text ?: @"",
            @"date": receivedAt,
            @"links": links,
            @"images": dataImages,
            @"selfsent": @(selfSent)
        } mutableCopy];
        if (effect) record[@"effect"] = effect;
        if (replyAuthor) record[@"replyAuthor"] = replyAuthor;
        if (replyPreview) record[@"replyPreview"] = replyPreview;

        NSData *plist=[NSPropertyListSerialization dataWithPropertyList:record format:NSPropertyListBinaryFormat_v1_0 options:0 error:nil];
        BOOL written=plist && [self->_db executeUpdate:@"INSERT INTO msg (plist) VALUES (?)",plist];
        MUStoredMessage *stored=[MUStoredMessage new];
        stored.identifier=written ? self->_db.lastInsertRowId : -1;
        if(!written){stored.fallbackImages=dataImages;NSLog(@"Message write failed: %@",self->_db.lastErrorMessage);}

        MUTextMessage *meta = [MUTextMessage textMessageWithHeading:heading ?: @"" andMessage:text ?: @"" andEmbeddedLinks:links andEmbeddedImages:@[] andTimestampDate:receivedAt isSentBySelf:selfSent];
        meta.embeddedImageSizes = sizes;
        meta.senderName = senderName;
        meta.senderSession = senderSession;
        meta.clusterKey = clusterKey ?: [NSString stringWithFormat:@"%@:%@", selfSent ? @"self" : @"in", heading ?: @""];
        meta.isDirectMessage = isDirectMessage;
        meta.isCustomDestination = isCustomDestination;
        meta.effectIdentifier = effect;
        meta.replyAuthor = replyAuthor;
        meta.replyPreview = replyPreview;
        stored.metadata = meta;

        MUTextMessage *display=MUMessageWithImages(stored.metadata,previews);
        dispatch_async(dispatch_get_main_queue(), ^{
            NSNumber *key=@(self->_records.count);[self->_records addObject:stored];
            if(previews.count)[self->_previewCache setObject:display forKey:key cost:MUMessageImageCost(display)];
            if(completion)completion(meta);
        });
    });
}

- (NSArray<NSData *> *)imageDataForRecord:(MUStoredMessage *)record {
    if(record.fallbackImages)return record.fallbackImages;
    FMResultSet *result=[_db executeQuery:@"SELECT plist FROM msg WHERE id=?",@(record.identifier)];
    NSData *data=[result next] ? [result dataForColumnIndex:0] : nil;[result close];
    NSDictionary *plist=data ? [NSPropertyListSerialization propertyListWithData:data options:0 format:nil error:nil] : nil;
    return plist[@"images"] ?: @[];
}
- (MUTextMessage *)messageAtIndex:(NSInteger)row {return [self messageAtIndex:row prefetch:NO];}
- (void)prefetchMessagesAtIndexes:(NSIndexSet *)indexes {
    __block NSUInteger count=0;
    [indexes enumerateIndexesUsingBlock:^(NSUInteger row,BOOL *stop){[self messageAtIndex:(NSInteger)row prefetch:YES];*stop=++count>=16;}];
}
- (void)cancelPrefetchAtIndexes:(NSIndexSet *)indexes {
    [indexes enumerateIndexesUsingBlock:^(NSUInteger row,BOOL *stop){
        NSNumber *key=@(row);MUPreviewRequest *request=self->_previewRequests[key];
        if(request.prefetch){request.cancelled=YES;[self->_previewRequests removeObjectForKey:key];}
    }];
}
- (MUTextMessage *)messageAtIndex:(NSInteger)row prefetch:(BOOL)prefetch {
    NSAssert(NSThread.isMainThread,@"Message snapshots belong to the UI thread");
    if(row<0 || row>=(NSInteger)_records.count)return nil;
    MUStoredMessage *stored=_records[row];MUTextMessage *metadata=stored.metadata;
    if(!metadata)return nil;
    NSNumber *key=@(row);MUTextMessage *cached=[_previewCache objectForKey:key];
    if(cached)return cached;
    MUPreviewRequest *pending=_previewRequests[key];
    if(pending && !prefetch)pending.prefetch=NO;
    if(metadata.embeddedImageSizes.count && !pending) {
        MUPreviewRequest *request=[MUPreviewRequest new];request.prefetch=prefetch;_previewRequests[key]=request;
        dispatch_async(_queue, ^{
            if(request.cancelled)return;
            NSArray *dataImages=[self imageDataForRecord:stored];NSMutableArray *previews=[NSMutableArray array];NSUInteger edge=MUThumbnailEdge(dataImages.count);
            for(NSData *data in dataImages){@autoreleasepool{UIImage *image=MUMessageThumbnail(data,edge,NULL);if(image)[previews addObject:image];}}
            MUTextMessage *display=MUMessageWithImages(metadata,previews);
            dispatch_async(dispatch_get_main_queue(), ^{
                if(self->_previewRequests[key]!=request)return;
                [self->_previewRequests removeObjectForKey:key];
                if(request.cancelled || stored.metadata!=metadata)return;
                [self->_previewCache setObject:display forKey:key cost:MUMessageImageCost(display)];
                if(self.messageDidLoad)self.messageDidLoad(row,display);
            });
        });
    }
    return metadata;
}
- (void)clearMessageAtIndex:(NSInteger)row {
    NSAssert(NSThread.isMainThread,@"Message snapshots belong to the UI thread");
    if(row<0 || row>=(NSInteger)_records.count)return;
    MUStoredMessage *stored=_records[row];stored.metadata=nil;[_previewCache removeObjectForKey:@(row)];
    _previewRequests[@(row)].cancelled=YES;[_previewRequests removeObjectForKey:@(row)];
    dispatch_async(_queue, ^{[self->_db executeUpdate:@"UPDATE msg SET plist=NULL WHERE id=?",@(stored.identifier)];stored.fallbackImages=nil;});
}
- (void)loadImagesAtIndex:(NSInteger)row completion:(void (^)(NSArray<UIImage *> *))completion {
    NSAssert(NSThread.isMainThread,@"Message snapshots belong to the UI thread");
    if(row<0 || row>=(NSInteger)_records.count || !_records[row].metadata){completion(@[]);return;}
    MUStoredMessage *stored=_records[row];
    dispatch_async(_queue, ^{
        NSMutableArray *images=[NSMutableArray array];
        for(NSData *data in [self imageDataForRecord:stored]){@autoreleasepool{UIImage *image=[UIImage imageWithData:data];if(image)[images addObject:image];}}
        dispatch_async(dispatch_get_main_queue(), ^{completion(stored.metadata ? images : @[]);});
    });
}
@end
