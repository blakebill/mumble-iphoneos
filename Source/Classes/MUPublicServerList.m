// Use of this source code is governed by the BSD-style license in LICENSE.
#import "MUPublicServerList.h"
#import "MLClient.h"
NSString * const MUPublicServerListDidUpdateNotification = @"MUPublicServerListDidUpdateNotification";
static NSString *sPubCacheFP; static NSArray *sPubCacheContinents, *sPubCacheCountries;
typedef struct { const uint8_t *ip, *port; size_t ipLen, portLen; uint64_t hash; } MUSeenSlot;
typedef struct { MUSeenSlot *slots; size_t cap, count; } MUSeenSet;
static inline uint8_t MULower(uint8_t c) { return (c >= 'A' && c <= 'Z') ? (uint8_t)(c | 32) : c; }
static BOOL MUSeenInsert(MUSeenSet *set, const uint8_t *ip, size_t ipL, const uint8_t *port, size_t portL) {
    uint64_t h = 14695981039346656037ULL;
    for (size_t i = 0; i < ipL; i++) h = (h ^ MULower(ip[i])) * 1099511628211ULL;
    h = (h ^ ':') * 1099511628211ULL;
    for (size_t i = 0; i < portL; i++) h = (h ^ port[i]) * 1099511628211ULL;
    if (!h) h = 1;
    if ((set->count + 1) * 2 >= set->cap) {
        size_t nc = set->cap ? set->cap * 2 : 8192; MUSeenSlot *ns = calloc(nc, sizeof(MUSeenSlot)); if (!ns) return NO;
        for (size_t i = 0; i < set->cap; i++) if (set->slots[i].hash) { size_t j = (size_t)(set->slots[i].hash & (nc - 1)); while (ns[j].hash) j = (j + 1) & (nc - 1); ns[j] = set->slots[i]; }
        free(set->slots); set->slots = ns; set->cap = nc;
    }
    for (size_t mask = set->cap - 1, idx = (size_t)(h & mask); ; idx = (idx + 1) & mask) {
        MUSeenSlot *s = &set->slots[idx];
        if (!s->hash) { *s = (MUSeenSlot){ip, port, ipL, portL, h}; set->count++; return YES; }
        if (s->hash == h && s->ipLen == ipL && s->portLen == portL && !memcmp(s->port, port, portL)) {
            size_t k = 0; while (k < ipL && MULower(s->ip[k]) == MULower(ip[k])) k++;
            if (k == ipL) return NO;
        }
    }
}
static NSString *MUXMLStr(const uint8_t *p, size_t n) {
    if (!n) return @"";
    NSString *s = [[NSString alloc] initWithBytes:p length:n encoding:NSUTF8StringEncoding] ?: @"";
    return !memchr(p, '&', n) ? s : [[[[[s stringByReplacingOccurrencesOfString:@"&lt;" withString:@"<"] stringByReplacingOccurrencesOfString:@"&gt;" withString:@">"] stringByReplacingOccurrencesOfString:@"&quot;" withString:@"\""] stringByReplacingOccurrencesOfString:@"&apos;" withString:@"'"] stringByReplacingOccurrencesOfString:@"&amp;" withString:@"&"];
}
static void MUScanPubXML(NSData *data, MUSeenSet *seen, NSMutableDictionary *tree) {
    const uint8_t *p = (const uint8_t *)data.bytes, *end = p + data.length;
    while (p < end) {
        const uint8_t *lt = memchr(p, '<', (size_t)(end - p)); if (!lt || end - lt < 8) break;
        p = lt + 1; if (memcmp(p, "server", 6) || p[6] > ' ') continue;
        p += 6;
        const uint8_t *nP = NULL, *iP = NULL, *ptP = NULL, *caP = NULL, *ccP = NULL, *ctP = NULL;
        size_t nL = 0, iL = 0, ptL = 0, caL = 0, ccL = 0, ctL = 0;
        while (p < end && *p != '>') {
            while (p < end && (*p <= ' ' || *p == '/')) p++;
            if (p >= end || *p == '>') break;
            const uint8_t *k = p; while (p < end && *p != '=' && *p != '>' && *p > ' ') p++;
            size_t kl = (size_t)(p - k); while (p < end && *p <= ' ') p++;
            if (p >= end || *p != '=') { while (p < end && *p != '>') p++; break; }
            p++; while (p < end && *p <= ' ') p++;
            if (p >= end || (*p != '"' && *p != '\'')) { while (p < end && *p != '>') p++; break; }
            uint8_t q = *p++; const uint8_t *v = p, *vq = memchr(p, q, (size_t)(end - p)); if (!vq) { p = end; break; }
            size_t vl = (size_t)(vq - v); p = vq + 1;
            if (kl == 2 && k[0] == 'i' && k[1] == 'p') { iP = v; iL = vl; } else if (kl == 4 && !memcmp(k, "port", 4)) { ptP = v; ptL = vl; }
            else if (kl == 4 && !memcmp(k, "name", 4)) { nP = v; nL = vl; } else if (kl == 2 && k[0] == 'c' && k[1] == 'a') { caP = v; caL = vl; }
            else if (kl == 12 && !memcmp(k, "country_code", 12)) { ccP = v; ccL = vl; } else if (kl == 14 && !memcmp(k, "continent_code", 14)) { ctP = v; ctL = vl; }
        }
        if (p < end && *p == '>') p++;
        if (!iL || !ptL || !MUSeenInsert(seen, iP, iL, ptP, ptL)) continue;
        NSString *cc = ccL ? MUXMLStr(ccP, ccL) : @"??", *ct = ctL ? MUXMLStr(ctP, ctL) : @"nil";
        NSString *ca = (caL == 1 && caP[0] == '1') ? @"1" : (caL == 1 && caP[0] == '0') ? @"0" : (caL ? MUXMLStr(caP, caL) : @"0");
        NSMutableDictionary *byC = tree[ct] ?: (tree[ct] = [NSMutableDictionary dictionaryWithCapacity:32]);
        NSMutableArray *list = byC[cc] ?: (byC[cc] = [NSMutableArray arrayWithCapacity:32]);
        [list addObject:@{@"name": MUXMLStr(nP, nL), @"ip": MUXMLStr(iP, iL), @"port": MUXMLStr(ptP, ptL), @"ca": ca, @"country_code": cc}];
    }
}
static NSString *MUPubPath(NSSearchPathDirectory dir, NSString *name) {
    NSString *d = NSSearchPathForDirectoriesInDomains(dir, NSUserDomainMask, YES).firstObject;
    [NSFileManager.defaultManager createDirectoryAtPath:d withIntermediateDirectories:YES attributes:nil error:nil]; return [d stringByAppendingPathComponent:name];
}
static NSString *MUPubStamp(NSString *path) {
    NSDictionary *a = path.length ? [NSFileManager.defaultManager attributesOfItemAtPath:path error:nil] : nil;
    return a ? [NSString stringWithFormat:@"%llu:%lld", a.fileSize, (long long)llround(a.fileModificationDate.timeIntervalSince1970 * 1e6)] : @"0:0";
}
@implementation MUPublicServerList { NSMutableArray *_modelContinents, *_modelCountries; BOOL _parsed; }
+ (BOOL)dataLooksLikeServerList:(NSData *)data {
    if (data.length < 200) return NO;
    static NSData *m; static dispatch_once_t o; dispatch_once(&o, ^{ m = [@"<server" dataUsingEncoding:NSUTF8StringEncoding]; });
    return [data rangeOfData:m options:0 range:NSMakeRange(0, data.length)].location != NSNotFound;
}
+ (NSString *)filePath { return MUPubPath(NSLibraryDirectory, @"publist.xml"); }
- (NSData *)bundledListData { return [NSData dataWithContentsOfFile:[NSBundle.mainBundle pathForResource:@"publist" ofType:@"xml"]]; }
- (NSData *)downloadedListData { return [NSData dataWithContentsOfFile:[MUPublicServerList filePath]]; }
- (void)invalidate { _parsed = NO; _modelContinents = nil; _modelCountries = nil; if ([self isMemberOfClass:MUPublicServerList.class]) @synchronized (MUPublicServerList.class) { sPubCacheFP = nil; sPubCacheContinents = nil; sPubCacheCountries = nil; } }
- (void)parse {
    if (_parsed) return;
    NSString *locID = NSBundle.mainBundle.preferredLocalizations.firstObject ?: @"en"; BOOL shared = [self isMemberOfClass:MUPublicServerList.class];
    NSString *disk = shared ? MUPubPath(NSCachesDirectory, @"publist-model-v1.plist") : nil;
    NSString *fp = shared ? [NSString stringWithFormat:@"v2|%@|%@|%@", locID, MUPubStamp([MUPublicServerList filePath]), MUPubStamp([NSBundle.mainBundle pathForResource:@"publist" ofType:@"xml"])] : nil;
    if (shared) {
        @synchronized (MUPublicServerList.class) { if ([sPubCacheFP isEqualToString:fp] && sPubCacheContinents && sPubCacheCountries) { _modelContinents = [sPubCacheContinents mutableCopy]; _modelCountries = [sPubCacheCountries mutableCopy]; _parsed = YES; return; } }
        NSData *b = [NSData dataWithContentsOfFile:disk]; NSDictionary *c = b.length ? [NSPropertyListSerialization propertyListWithData:b options:NSPropertyListImmutable format:NULL error:nil] : nil;
        if ([c isKindOfClass:NSDictionary.class] && [c[@"fp"] isEqualToString:fp] && [c[@"continents"] isKindOfClass:NSArray.class] && [c[@"countries"] isKindOfClass:NSArray.class]) {
            @synchronized (MUPublicServerList.class) { sPubCacheFP = fp; sPubCacheContinents = c[@"continents"]; sPubCacheCountries = c[@"countries"]; }
            _modelContinents = [c[@"continents"] mutableCopy]; _modelCountries = [c[@"countries"] mutableCopy]; _parsed = YES; return;
        }
    }
    NSData *dl = [self downloadedListData], *bd = [self bundledListData]; NSMutableDictionary *tree = [NSMutableDictionary dictionaryWithCapacity:7]; MUSeenSet seen = {0};
    if ([MUPublicServerList dataLooksLikeServerList:dl]) MUScanPubXML(dl, &seen, tree); if ([MUPublicServerList dataLooksLikeServerList:bd]) MUScanPubXML(bd, &seen, tree); free(seen.slots);
    NSArray *contCodes = [tree.allKeys sortedArrayUsingSelector:@selector(compare:)]; _modelContinents = [NSMutableArray arrayWithCapacity:contCodes.count]; _modelCountries = [NSMutableArray arrayWithCapacity:contCodes.count];
    NSLocale *loc = [NSLocale localeWithLocaleIdentifier:locID];
    NSDictionary *titles = @{@"AF": NSLocalizedString(@"Africa", nil), @"AS": NSLocalizedString(@"Asia", nil), @"EU": NSLocalizedString(@"Europe", nil), @"NA": NSLocalizedString(@"North America", nil), @"SA": NSLocalizedString(@"South America", nil), @"OC": NSLocalizedString(@"Oceania", nil), @"nil": NSLocalizedString(@"Unknown", nil)};
    for (NSString *ck in contCodes) { NSDictionary *byC = tree[ck]; NSMutableArray *cs = [NSMutableArray arrayWithCapacity:byC.count]; for (NSString *cc in [byC.allKeys sortedArrayUsingSelector:@selector(compare:)]) { NSArray *sv = byC[cc]; if (sv.count) [cs addObject:@{@"name": [loc displayNameForKey:NSLocaleCountryCode value:cc] ?: cc, @"servers": sv}]; } if (cs.count) { [_modelContinents addObject:titles[ck] ?: ck]; [_modelCountries addObject:cs]; } }
    _parsed = YES;
    if (shared) { NSArray *cS = [_modelContinents copy], *coS = [_modelCountries copy]; @synchronized (MUPublicServerList.class) { sPubCacheFP = fp; sPubCacheContinents = cS; sPubCacheCountries = coS; } [[NSPropertyListSerialization dataWithPropertyList:@{@"fp": fp, @"continents": cS, @"countries": coS} format:NSPropertyListBinaryFormat_v1_0 options:0 error:nil] writeToFile:disk atomically:YES]; }
}
- (NSInteger)numberOfContinents { return (NSInteger)_modelContinents.count; }
- (NSString *)continentNameAtIndex:(NSInteger)i { return _modelContinents[(NSUInteger)i]; }
- (NSInteger)numberOfCountriesAtContinentIndex:(NSInteger)i { return (NSInteger)[_modelCountries[(NSUInteger)i] count]; }
- (NSDictionary *)countryAtIndexPath:(NSIndexPath *)ip { return _modelCountries[[ip indexAtPosition:0]][[ip indexAtPosition:1]]; }
- (BOOL)isParsed { return _parsed; } @end
@implementation MUPublicServerListFetcher
- (void)attemptUpdate {
    static BOOL sBusy;
    NSDictionary *attr = [NSFileManager.defaultManager attributesOfItemAtPath:[MUPublicServerList filePath] error:nil];
    NSTimeInterval ttl = NSProcessInfo.processInfo.isLowPowerModeEnabled ? 259200.0 : 86400.0;
    if (sBusy || (attr && attr.fileSize > 200 && attr.fileModificationDate && -[attr.fileModificationDate timeIntervalSinceNow] < ttl)) return;
    sBusy = YES; NSMutableURLRequest *req = [NSMutableURLRequest requestWithURL:MLServices.regionalServerListURL]; req.HTTPMethod = @"POST";
    [[NSURLSession.sharedSession dataTaskWithRequest:req completionHandler:^(NSData *d, NSURLResponse *r, NSError *e) {
        BOOL ok = !e && [r isKindOfClass:NSHTTPURLResponse.class] && ((NSHTTPURLResponse *)r).statusCode == 200 && [MUPublicServerList dataLooksLikeServerList:d];
        if (ok) [d writeToFile:[MUPublicServerList filePath] atomically:YES];
        dispatch_async(dispatch_get_main_queue(), ^{ sBusy = NO; if (ok) [NSNotificationCenter.defaultCenter postNotificationName:MUPublicServerListDidUpdateNotification object:nil]; });
    }] resume];
} @end
