// Use of this source code is governed by the BSD-style license in LICENSE.
#import "MUMessagesDatabase.h"
#import "MUTextMessage.h"
#import "MUDataURL.h"
#import "MLClient.h"
#import <sqlite3.h>
@import ImageIO;
@interface MUStoredMessage : NSObject @property(nonatomic) int64_t identifier; @property(nonatomic,strong) MUTextMessage *metadata; @property(nonatomic,copy) NSArray<NSData *> *fallbackOrig, *fallbackThumb; @end
@implementation MUStoredMessage @end
@interface MUPreviewRequest : NSObject @property(atomic) BOOL cancelled; @property(nonatomic) BOOL prefetch; @end
@implementation MUPreviewRequest @end

static NSString *MUUnescapeEntities(NSString *s) {
    NSRange r = [s rangeOfString:@"&"]; if (r.location == NSNotFound) return s;
    static NSString *const kE[] = {@"&lt;", @"&gt;", @"&amp;", @"&quot;", @"&apos;", @"&nbsp;"}, *const kR[] = {@"<", @">", @"&", @"\"", @"'", @" "};
    NSUInteger len = s.length, pos = 0; NSMutableString *out = [NSMutableString stringWithCapacity:len];
    while (r.location != NSNotFound) {
        if (r.location > pos) [out appendString:[s substringWithRange:NSMakeRange(pos, r.location - pos)]];
        NSUInteger loc = r.location, rem = len - loc, adv = 1; NSString *rep = @"&";
        for (int i = 0; i < 6; i++) { NSUInteger el = kE[i].length; if (rem >= el && [s compare:kE[i] options:0 range:NSMakeRange(loc, el)] == NSOrderedSame) { rep = kR[i]; adv = el; break; } }
        [out appendString:rep]; pos = loc + adv; r = pos < len ? [s rangeOfString:@"&" options:0 range:NSMakeRange(pos, len - pos)] : NSMakeRange(NSNotFound, 0);
    }
    if (pos < len) [out appendString:[s substringFromIndex:pos]]; return out;
}
static NSString *MUUnescapeHTMLPlainText(NSString *html) {
    if (!html.length) return @""; NSString *t = html;
    if ([t rangeOfString:@"<"].location != NSNotFound) {
        static NSRegularExpression *styleRx, *brRx, *tagRx; static dispatch_once_t once;
        dispatch_once(&once, ^{
            styleRx = [NSRegularExpression regularExpressionWithPattern:@"<(style|head)\\b[^>]*>.*?</\\1\\s*>" options:NSRegularExpressionCaseInsensitive | NSRegularExpressionDotMatchesLineSeparators error:nil];
            brRx = [NSRegularExpression regularExpressionWithPattern:@"<br\\s*/?>|</p\\s*>" options:NSRegularExpressionCaseInsensitive error:nil];
            tagRx = [NSRegularExpression regularExpressionWithPattern:@"<[^>]*>" options:0 error:nil];
        });
        t = [styleRx stringByReplacingMatchesInString:t options:0 range:NSMakeRange(0, t.length) withTemplate:@""];
        t = [brRx stringByReplacingMatchesInString:t options:0 range:NSMakeRange(0, t.length) withTemplate:@"\n"];
        t = [tagRx stringByReplacingMatchesInString:t options:0 range:NSMakeRange(0, t.length) withTemplate:@""];
    }
    return [MUUnescapeEntities(t) stringByTrimmingCharactersInSet:NSCharacterSet.whitespaceAndNewlineCharacterSet];
}
static void MUExtractRichHTMLMetadata(MLTextMessage *msg, NSString **outBody, NSString **outEffect, NSString **outAuthor, NSString **outPreview) {
    NSString *html = msg.HTMLString ?: @"", *effect = nil, *author = nil, *preview = nil;
    if (html.length && [html rangeOfString:@"data-mumble-" options:NSCaseInsensitiveSearch].location != NSNotFound) {
        static NSRegularExpression *effRx, *repRx; static dispatch_once_t once;
        dispatch_once(&once, ^{
            effRx = [NSRegularExpression regularExpressionWithPattern:@"data-mumble-effect\\s*=\\s*['\"]([a-z_]+)['\"]" options:NSRegularExpressionCaseInsensitive error:nil];
            repRx = [NSRegularExpression regularExpressionWithPattern:@"<blockquote[^>]*data-mumble-reply\\s*=\\s*['\"]([^'\"]*)['\"][^>]*>(.*?)</blockquote\\s*>" options:NSRegularExpressionCaseInsensitive | NSRegularExpressionDotMatchesLineSeparators error:nil];
        });
        NSTextCheckingResult *em = [effRx firstMatchInString:html options:0 range:NSMakeRange(0, html.length)];
        if (em && em.numberOfRanges > 1) effect = [[html substringWithRange:[em rangeAtIndex:1]] lowercaseString];
        NSTextCheckingResult *rm = [repRx firstMatchInString:html options:0 range:NSMakeRange(0, html.length)];
        if (rm && rm.numberOfRanges > 2) {
            author = MUUnescapeHTMLPlainText([html substringWithRange:[rm rangeAtIndex:1]]);
            NSString *q = MUUnescapeHTMLPlainText([html substringWithRange:[rm rangeAtIndex:2]]);
            if ([q hasPrefix:@">"]) q = [[q substringFromIndex:1] stringByTrimmingCharactersInSet:NSCharacterSet.whitespaceCharacterSet];
            if (author.length && [q hasPrefix:[author stringByAppendingString:@":"]]) q = [[q substringFromIndex:author.length + 1] stringByTrimmingCharactersInSet:NSCharacterSet.whitespaceCharacterSet];
            preview = q; if (outBody) *outBody = MUUnescapeHTMLPlainText([html stringByReplacingCharactersInRange:rm.range withString:@""]);
            if (outEffect) *outEffect = effect; if (outAuthor) *outAuthor = author; if (outPreview) *outPreview = preview; return;
        }
    }
    if (outBody) *outBody = [msg.plainTextString stringByTrimmingCharactersInSet:NSCharacterSet.whitespaceAndNewlineCharacterSet] ?: @"";
    if (outEffect) *outEffect = effect; if (outAuthor) *outAuthor = nil; if (outPreview) *outPreview = nil;
}
static NSData *MUPackBlobs(NSArray<NSData *> *blobs) {
    uint32_t n = (uint32_t)blobs.count; NSUInteger total = 4 + n * 4; for (NSData *d in blobs) total += d.length;
    NSMutableData *out = [NSMutableData dataWithCapacity:total]; [out appendBytes:&n length:4];
    for (NSData *d in blobs) { uint32_t l = (uint32_t)d.length; [out appendBytes:&l length:4]; [out appendData:d]; } return out;
}
static NSArray<NSData *> *MUUnpackBlobs(NSData *packed) {
    if (packed.length < 4) return @[]; const uint8_t *p = packed.bytes; NSUInteger total = packed.length, off = 4; uint32_t n = 0; memcpy(&n, p, 4);
    NSMutableArray<NSData *> *out = [NSMutableArray arrayWithCapacity:MIN(n, 64u)];
    for (uint32_t i = 0; i < n && off + 4 <= total; i++) { uint32_t l = 0; memcpy(&l, p + off, 4); off += 4; if (l > total - off) break; [out addObject:[packed subdataWithRange:NSMakeRange(off, l)]]; off += l; } return out;
}
static UIImage *MUMessageThumbnail(NSData *data, NSUInteger edge, CGSize *origSize, NSData **outThumb) {
    CGImageSourceRef src = CGImageSourceCreateWithData((__bridge CFDataRef)data, (__bridge CFDictionaryRef)@{(__bridge id)kCGImageSourceShouldCache:@NO}); if (!src) return nil;
    NSDictionary *props = CFBridgingRelease(CGImageSourceCopyPropertiesAtIndex(src, 0, NULL));
    CGFloat w = [props[(__bridge id)kCGImagePropertyPixelWidth] doubleValue], h = [props[(__bridge id)kCGImagePropertyPixelHeight] doubleValue]; NSUInteger ori = [props[(__bridge id)kCGImagePropertyOrientation] unsignedIntegerValue];
    CGImageRef cg = CGImageSourceCreateThumbnailAtIndex(src, 0, (__bridge CFDictionaryRef)@{(__bridge id)kCGImageSourceCreateThumbnailFromImageAlways:@YES, (__bridge id)kCGImageSourceCreateThumbnailWithTransform:@YES, (__bridge id)kCGImageSourceShouldCacheImmediately:@YES, (__bridge id)kCGImageSourceThumbnailMaxPixelSize:@(edge)});
    CFRelease(src); if (!cg) return nil; UIImage *img = [UIImage imageWithCGImage:cg]; CGSize o = w > 0 && h > 0 ? (ori >= 5 && ori <= 8 ? CGSizeMake(h, w) : CGSizeMake(w, h)) : img.size;
    if (origSize) *origSize = o;
    if (outThumb) { if (w > 0 && h > 0 && MAX(o.width, o.height) <= edge && ori <= 1) *outThumb = data; else { CGImageAlphaInfo ai = CGImageGetAlphaInfo(cg); BOOL opq = ai == kCGImageAlphaNone || ai == kCGImageAlphaNoneSkipFirst || ai == kCGImageAlphaNoneSkipLast; *outThumb = (opq ? UIImageJPEGRepresentation(img, 0.85) : UIImagePNGRepresentation(img)) ?: data; } }
    CGImageRelease(cg); return img;
}
static UIImage *MUDecodeThumb(NSData *data) {
    CGImageSourceRef src = CGImageSourceCreateWithData((__bridge CFDataRef)data, (__bridge CFDictionaryRef)@{(__bridge id)kCGImageSourceShouldCache:@NO}); if (!src) return nil;
    CGImageRef cg = CGImageSourceCreateImageAtIndex(src, 0, (__bridge CFDictionaryRef)@{(__bridge id)kCGImageSourceShouldCacheImmediately:@YES}); CFRelease(src);
    if (!cg) return nil; UIImage *img = [UIImage imageWithCGImage:cg]; CGImageRelease(cg); return img;
}
static NSUInteger MUThumbnailEdge(NSUInteger count) { return MAX(1, (NSUInteger)floor(MIN(1280, sqrt(12.0 * 1024 * 1024 / (4 * MAX(count, 1)))))); }
static NSUInteger MUMessageImageCost(MUTextMessage *m) { NSUInteger c = 0; for (UIImage *i in m.embeddedImages) c += (NSUInteger)(i.size.width * i.scale * i.size.height * i.scale * 4); return c; }
static MUTextMessage *MUMessageWithImages(MUTextMessage *m, NSArray<UIImage *> *imgs) {
    MUTextMessage *c = [MUTextMessage textMessageWithHeading:m.heading andMessage:m.message andEmbeddedLinks:m.embeddedLinks andEmbeddedImages:imgs andTimestampDate:m.date isSentBySelf:m.isSentBySelf];
    c.embeddedImageSizes = m.embeddedImageSizes; c.senderName = m.senderName; c.senderSession = m.senderSession; c.clusterKey = m.clusterKey;
    c.isDirectMessage = m.isDirectMessage; c.isCustomDestination = m.isCustomDestination; c.effectIdentifier = m.effectIdentifier; c.replyAuthor = m.replyAuthor; c.replyPreview = m.replyPreview; return c;
}
@implementation MUMessagesDatabase {
    dispatch_queue_t _queue; sqlite3 *_db; sqlite3_stmt *_insStmt, *_delStmt, *_origStmt, *_thumbStmt; NSString *_dbPath;
    NSMutableArray<MUStoredMessage *> *_records;
    NSCache<NSNumber *, MUTextMessage *> *_previewCache; NSMutableDictionary<NSNumber *, MUPreviewRequest *> *_previewRequests;
}
- (id)init {
    if (!(self = [super init])) return nil;
    _records = [NSMutableArray array]; _previewRequests = [NSMutableDictionary dictionary]; _previewCache = [NSCache new]; _previewCache.countLimit = 128; _previewCache.totalCostLimit = 24 * 1024 * 1024;
    _queue = dispatch_queue_create("com.rubycore.mumble.messages", dispatch_queue_attr_make_with_autorelease_frequency(DISPATCH_QUEUE_SERIAL, DISPATCH_AUTORELEASE_FREQUENCY_WORK_ITEM));
    _dbPath = [NSTemporaryDirectory() stringByAppendingPathComponent:[NSString stringWithFormat:@"msg-%@.db", NSUUID.UUID.UUIDString]];
    dispatch_async(_queue, ^{
        if (sqlite3_open_v2(self->_dbPath.fileSystemRepresentation, &self->_db, SQLITE_OPEN_READWRITE | SQLITE_OPEN_CREATE, NULL) != SQLITE_OK) { NSLog(@"Message storage unavailable: %s", self->_db ? sqlite3_errmsg(self->_db) : "open failed"); if (self->_db) { sqlite3_close(self->_db); self->_db = NULL; } return; }
        sqlite3_exec(self->_db, "CREATE TABLE IF NOT EXISTS msg (id INTEGER PRIMARY KEY AUTOINCREMENT, orig BLOB, thumb BLOB); PRAGMA journal_mode=MEMORY; PRAGMA synchronous=OFF;", NULL, NULL, NULL);
    });
    return self;
}
- (void)dealloc { sqlite3 *d = _db; sqlite3_stmt *s0 = _insStmt, *s1 = _delStmt, *s2 = _origStmt, *s3 = _thumbStmt; NSString *p = _dbPath; dispatch_async(_queue, ^{ sqlite3_finalize(s0); sqlite3_finalize(s1); sqlite3_finalize(s2); sqlite3_finalize(s3); if (d) sqlite3_close(d); if (p) [NSFileManager.defaultManager removeItemAtPath:p error:nil]; }); }
- (NSInteger)count { NSAssert(NSThread.isMainThread, @"Message snapshots belong to the UI thread"); return _records.count; }
- (void)addMessage:(MLTextMessage *)msg withHeading:(NSString *)heading andSentBySelf:(BOOL)selfSent completion:(void (^)(void))completion { [self addMessage:msg withHeading:heading senderName:nil senderSession:0 clusterKey:[NSString stringWithFormat:@"%@:%@", selfSent ? @"self" : @"in", heading ?: @""] isDirectMessage:NO isCustomDestination:NO sentBySelf:selfSent completion:^(MUTextMessage *s) { if (completion) completion(); }]; }
- (void)addMessage:(MLTextMessage *)msg withHeading:(NSString *)heading senderName:(NSString *)senderName senderSession:(NSUInteger)senderSession clusterKey:(NSString *)clusterKey isDirectMessage:(BOOL)isDM isCustomDestination:(BOOL)isCustom sentBySelf:(BOOL)selfSent completion:(void (^)(MUTextMessage *))completion {
    NSDate *now = NSDate.date;
    dispatch_async(_queue, ^{
        NSMutableArray<NSData *> *orig = [NSMutableArray array], *thumb = [NSMutableArray array]; NSMutableArray<UIImage *> *pvs = [NSMutableArray array]; NSMutableArray<NSValue *> *szs = [NSMutableArray array]; NSUInteger edge = MUThumbnailEdge(msg.embeddedImages.count);
        for (NSString *url in msg.embeddedImages) @autoreleasepool { NSData *d = [MUDataURL dataFromDataURL:url], *tb = nil; CGSize sz = CGSizeZero; UIImage *pv = d ? MUMessageThumbnail(d, edge, &sz, &tb) : nil; if (pv) { [orig addObject:d]; [thumb addObject:tb ?: d]; [pvs addObject:pv]; [szs addObject:[NSValue valueWithCGSize:sz]]; } }
        NSString *text = nil, *effect = nil, *author = nil, *preview = nil; MUExtractRichHTMLMetadata(msg, &text, &effect, &author, &preview);
        MUStoredMessage *st = [MUStoredMessage new]; st.identifier = -1;
        if (orig.count) {
            NSData *pOrig = MUPackBlobs(orig), *pThumb = MUPackBlobs(thumb); BOOL ok = NO;
            if (self->_db && (self->_insStmt || sqlite3_prepare_v2(self->_db, "INSERT INTO msg (orig, thumb) VALUES (?, ?)", -1, &self->_insStmt, NULL) == SQLITE_OK)) {
                sqlite3_bind_blob(self->_insStmt, 1, pOrig.bytes ?: "", (int)pOrig.length, SQLITE_STATIC);
                sqlite3_bind_blob(self->_insStmt, 2, pThumb.bytes ?: "", (int)pThumb.length, SQLITE_STATIC);
                ok = sqlite3_step(self->_insStmt) == SQLITE_DONE; sqlite3_reset(self->_insStmt); sqlite3_clear_bindings(self->_insStmt);
            }
            if (ok) st.identifier = sqlite3_last_insert_rowid(self->_db); else { st.fallbackOrig = orig; st.fallbackThumb = thumb; NSLog(@"Message write failed: %s", self->_db ? sqlite3_errmsg(self->_db) : "db closed"); }
        }
        MUTextMessage *meta = [MUTextMessage textMessageWithHeading:heading ?: @"" andMessage:text ?: @"" andEmbeddedLinks:msg.embeddedLinks ?: @[] andEmbeddedImages:@[] andTimestampDate:now isSentBySelf:selfSent];
        meta.embeddedImageSizes = szs; meta.senderName = senderName; meta.senderSession = senderSession; meta.clusterKey = clusterKey ?: [NSString stringWithFormat:@"%@:%@", selfSent ? @"self" : @"in", heading ?: @""]; meta.isDirectMessage = isDM; meta.isCustomDestination = isCustom; meta.effectIdentifier = effect; meta.replyAuthor = author; meta.replyPreview = preview;
        st.metadata = meta; MUTextMessage *disp = pvs.count ? MUMessageWithImages(meta, pvs) : nil;
        dispatch_async(dispatch_get_main_queue(), ^{ NSNumber *k = @(self->_records.count); [self->_records addObject:st]; if (disp) [self->_previewCache setObject:disp forKey:k cost:MUMessageImageCost(disp)]; if (completion) completion(meta); });
    });
}
- (NSArray<NSData *> *)blobsForRecord:(MUStoredMessage *)rec orig:(BOOL)orig fallback:(NSArray<NSData *> *)fb {
    if (fb) return fb; if (rec.identifier < 0 || !_db) return @[];
    sqlite3_stmt **slot = orig ? &_origStmt : &_thumbStmt;
    if (!*slot && sqlite3_prepare_v2(_db, orig ? "SELECT orig FROM msg WHERE id=?" : "SELECT thumb FROM msg WHERE id=?", -1, slot, NULL) != SQLITE_OK) return @[];
    sqlite3_stmt *st = *slot; sqlite3_bind_int64(st, 1, rec.identifier); NSData *d = nil;
    if (sqlite3_step(st) == SQLITE_ROW && sqlite3_column_type(st, 0) != SQLITE_NULL) { int n = sqlite3_column_bytes(st, 0); const void *b = sqlite3_column_blob(st, 0); if (n > 0 && b) d = [NSData dataWithBytes:b length:(NSUInteger)n]; }
    sqlite3_reset(st); sqlite3_clear_bindings(st); return d ? MUUnpackBlobs(d) : @[];
}
- (MUTextMessage *)messageAtIndex:(NSInteger)row { return [self messageAtIndex:row prefetch:NO]; }
- (void)prefetchMessagesAtIndexes:(NSIndexSet *)indexes { __block NSUInteger n = 0; [indexes enumerateIndexesUsingBlock:^(NSUInteger r, BOOL *stop) { [self messageAtIndex:(NSInteger)r prefetch:YES]; *stop = ++n >= 16; }]; }
- (void)cancelPrefetchAtIndexes:(NSIndexSet *)indexes { [indexes enumerateIndexesUsingBlock:^(NSUInteger r, BOOL *stop) { NSNumber *k = @(r); MUPreviewRequest *q = self->_previewRequests[k]; if (q.prefetch) { q.cancelled = YES; [self->_previewRequests removeObjectForKey:k]; } }]; }
- (MUTextMessage *)messageAtIndex:(NSInteger)row prefetch:(BOOL)prefetch {
    NSAssert(NSThread.isMainThread, @"Message snapshots belong to the UI thread");
    if (row < 0 || row >= (NSInteger)_records.count) return nil;
    MUStoredMessage *st = _records[row]; MUTextMessage *meta = st.metadata; if (!meta) return nil;
    NSNumber *key = @(row); MUTextMessage *cached = [_previewCache objectForKey:key]; if (cached) return cached;
    MUPreviewRequest *pending = _previewRequests[key]; if (pending && !prefetch) pending.prefetch = NO;
    if (meta.embeddedImageSizes.count && !pending) {
        MUPreviewRequest *req = [MUPreviewRequest new]; req.prefetch = prefetch; _previewRequests[key] = req;
        dispatch_async(_queue, ^{
            if (req.cancelled) return; NSMutableArray<UIImage *> *pvs = [NSMutableArray array];
            for (NSData *d in [self blobsForRecord:st orig:NO fallback:st.fallbackThumb]) @autoreleasepool { UIImage *img = MUDecodeThumb(d); if (img) [pvs addObject:img]; }
            MUTextMessage *disp = MUMessageWithImages(meta, pvs);
            dispatch_async(dispatch_get_main_queue(), ^{ if (self->_previewRequests[key] != req) return; [self->_previewRequests removeObjectForKey:key]; if (req.cancelled || st.metadata != meta) return; [self->_previewCache setObject:disp forKey:key cost:MUMessageImageCost(disp)]; if (self.messageDidLoad) self.messageDidLoad(row, disp); });
        });
    }
    return meta;
}
- (void)clearMessageAtIndex:(NSInteger)row {
    NSAssert(NSThread.isMainThread, @"Message snapshots belong to the UI thread"); if (row < 0 || row >= (NSInteger)_records.count) return;
    MUStoredMessage *st = _records[row]; st.metadata = nil; [_previewCache removeObjectForKey:@(row)]; _previewRequests[@(row)].cancelled = YES; [_previewRequests removeObjectForKey:@(row)];
    dispatch_async(_queue, ^{ if (st.identifier >= 0 && self->_db && (self->_delStmt || sqlite3_prepare_v2(self->_db, "DELETE FROM msg WHERE id=?", -1, &self->_delStmt, NULL) == SQLITE_OK)) { sqlite3_bind_int64(self->_delStmt, 1, st.identifier); sqlite3_step(self->_delStmt); sqlite3_reset(self->_delStmt); sqlite3_clear_bindings(self->_delStmt); } st.fallbackOrig = st.fallbackThumb = nil; });
}
- (void)loadOrigForRow:(NSInteger)row decode:(BOOL)decode completion:(void (^)(NSArray *))completion {
    NSAssert(NSThread.isMainThread, @"Message snapshots belong to the UI thread"); if (row < 0 || row >= (NSInteger)_records.count || !_records[row].metadata) { if (completion) completion(@[]); return; }
    MUStoredMessage *st = _records[row];
    dispatch_async(_queue, ^{ NSArray<NSData *> *blobs = [self blobsForRecord:st orig:YES fallback:st.fallbackOrig]; NSArray *res = blobs; if (decode) { NSMutableArray *imgs = [NSMutableArray arrayWithCapacity:blobs.count]; for (NSData *d in blobs) @autoreleasepool { UIImage *i = [UIImage imageWithData:d]; if (i) [imgs addObject:i]; } res = imgs; } dispatch_async(dispatch_get_main_queue(), ^{ if (completion) completion(st.metadata ? res : @[]); }); });
}
- (void)loadImageDataAtIndex:(NSInteger)row completion:(void (^)(NSArray<NSData *> *))completion { [self loadOrigForRow:row decode:NO completion:completion]; }
- (void)loadImagesAtIndex:(NSInteger)row completion:(void (^)(NSArray<UIImage *> *))completion { [self loadOrigForRow:row decode:YES completion:completion]; }
@end
