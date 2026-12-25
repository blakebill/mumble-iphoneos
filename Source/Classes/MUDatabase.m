// Use of this source code is governed by the BSD-style license in LICENSE.
#import "MUDatabase.h"
#import "FMDatabase.h"
#import "MUFavouriteServer.h"
#import "MUCredentialStore.h"
#import "MUInterface.h"
#import <os/lock.h>

static FMDatabase *db; static NSString *credentialNamespace; static BOOL credentialsPendingMigration, volumeFlushScheduled;
static void *MUDatabaseQueueKey = &MUDatabaseQueueKey; static os_unfair_lock volumeLock = OS_UNFAIR_LOCK_INIT;
static NSMutableDictionary<NSString *, NSMutableDictionary<NSString *, NSNumber *> *> *volumeCache;
static NSMutableDictionary<NSString *, NSMutableDictionary<NSString *, id> *> *pendingVolumeWrites;

static NSString *MUHostKey(NSString *h) { return MUTrimmedHost(h, YES).lowercaseString; }
static NSString *MUValidHost(NSString *h, NSInteger p) { NSString *k = MUHostKey(h); return (k.length && p > 0 && p <= UINT16_MAX) ? k : nil; }
static NSString *MUEndpointKey(NSString *h, NSInteger p) { return [NSString stringWithFormat:@"%@:%ld", h, (long)p]; }
static dispatch_queue_t MUDatabaseQueue(void) { static dispatch_queue_t q; static dispatch_once_t o; dispatch_once(&o, ^{ q = dispatch_queue_create("com.rubycore.mumble.database", DISPATCH_QUEUE_SERIAL); dispatch_queue_set_specific(q, MUDatabaseQueueKey, MUDatabaseQueueKey, NULL); }); return q; }
static void MUDatabasePerform(dispatch_block_t b) { if (dispatch_get_specific(MUDatabaseQueueKey) == MUDatabaseQueueKey) b(); else dispatch_sync(MUDatabaseQueue(), b); }
static BOOL MUDeleteHostVariants(NSString *table, NSString *host, NSInteger port) {
    FMResultSet *rows = [db executeQuery:[NSString stringWithFormat:@"SELECT `id`,`hostname` FROM `%@` WHERE `port`=?", table], @(port)]; if (!rows) return NO;
    NSMutableArray<NSNumber *> *ids = [NSMutableArray array];
    while ([rows next]) if ([MUHostKey([rows stringForColumnIndex:1]) isEqualToString:host]) [ids addObject:@([rows longLongIntForColumnIndex:0])];
    [rows close]; NSString *del = [NSString stringWithFormat:@"DELETE FROM `%@` WHERE `id`=?", table];
    for (NSNumber *rid in ids) if (![db executeUpdate:del, rid]) return NO;
    return YES;
}
@implementation MUDatabase
+ (NSString *)filePath { NSString *lib = NSSearchPathForDirectoriesInDomains(NSLibraryDirectory, NSUserDomainMask, YES).firstObject; [NSFileManager.defaultManager createDirectoryAtPath:lib withIntermediateDirectories:YES attributes:nil error:nil]; return [lib stringByAppendingPathComponent:@"mumble.sqlite"]; }
+ (void)moveOldDatabases {
    NSString *docs = NSSearchPathForDirectoriesInDomains(NSDocumentDirectory, NSUserDomainMask, YES).firstObject; NSFileManager *fm = NSFileManager.defaultManager;
    NSString *leg = [docs stringByAppendingPathComponent:@"mumble.sqlite"], *hid = [docs stringByAppendingPathComponent:@".mumble.sqlite"], *dst = [self filePath];
    if (![fm fileExistsAtPath:hid] && [fm fileExistsAtPath:leg]) [fm moveItemAtPath:leg toPath:hid error:nil];
    if (![fm fileExistsAtPath:dst] && [fm fileExistsAtPath:hid]) [fm moveItemAtPath:hid toPath:dst error:nil];
}
+ (void)initializeDatabase { dispatch_async(MUDatabaseQueue(), ^{ [self openDatabaseIfNeeded]; }); }
+ (void)migrateLegacyCredentials { MUDatabasePerform(^{ [self openDatabaseIfNeeded]; [self migrateCredentialsOnQueue]; }); }
+ (void)openDatabaseIfNeeded {
    if (db) return; [self moveOldDatabases];
    db = [[FMDatabase alloc] initWithPath:[self filePath]]; if (!db || ![db open]) { db = nil; return; }
    db.shouldCacheStatements = YES; [db executeUpdate:@"PRAGMA secure_delete=ON"]; [db beginTransaction];
    for (NSString *sql in @[
        @"CREATE TABLE IF NOT EXISTS `favourites` (`id` INTEGER PRIMARY KEY AUTOINCREMENT, `name` TEXT, `hostname` TEXT, `port` INTEGER DEFAULT 64738, `username` TEXT, `password` TEXT)",
        @"CREATE TABLE IF NOT EXISTS `cert` (`id` INTEGER PRIMARY KEY AUTOINCREMENT, `hostname` TEXT, `port` INTEGER, `digest` TEXT)", @"CREATE UNIQUE INDEX IF NOT EXISTS `cert_host_port` ON `cert`(`hostname`,`port`)", @"CREATE INDEX IF NOT EXISTS `cert_port_idx` ON `cert`(`port`)",
        @"CREATE TABLE IF NOT EXISTS `recent_servers` (`id` INTEGER PRIMARY KEY AUTOINCREMENT, `hostname` TEXT NOT NULL COLLATE NOCASE, `port` INTEGER NOT NULL, `name` TEXT, `username` TEXT, UNIQUE(`hostname`,`port`))", @"CREATE INDEX IF NOT EXISTS `recent_servers_port_idx` ON `recent_servers`(`port`)",
        @"CREATE TABLE IF NOT EXISTS `usernames` (`id` INTEGER PRIMARY KEY AUTOINCREMENT, `hostname` TEXT, `port` INTEGER, `username` TEXT)", @"CREATE UNIQUE INDEX IF NOT EXISTS `usernames_host_port` ON `usernames`(`hostname`,`port`)", @"CREATE INDEX IF NOT EXISTS `usernames_port_idx` ON `usernames`(`port`)",
        @"CREATE TABLE IF NOT EXISTS `tokens` (`id` INTEGER PRIMARY KEY AUTOINCREMENT, `hostname` TEXT, `port` INTEGER, `tokens` BLOB)", @"CREATE UNIQUE INDEX IF NOT EXISTS `tokens_host_port` ON `tokens`(`hostname`,`port`)", @"CREATE INDEX IF NOT EXISTS `tokens_port_idx` ON `tokens`(`port`)",
        @"CREATE TABLE IF NOT EXISTS `user_volumes` (`hostname` TEXT NOT NULL, `port` INTEGER NOT NULL, `identity` TEXT NOT NULL, `volume` REAL NOT NULL, PRIMARY KEY(`hostname`,`port`,`identity`))", @"CREATE INDEX IF NOT EXISTS `user_volumes_port_idx` ON `user_volumes`(`port`)",
        @"CREATE TABLE IF NOT EXISTS credential_metadata (key TEXT PRIMARY KEY, value TEXT NOT NULL)"]) [db executeUpdate:sql];
    [db executeUpdate:@"INSERT OR IGNORE INTO credential_metadata (key,value) VALUES ('namespace',?)", NSUUID.UUID.UUIDString]; [db commit];
    FMResultSet *ns = [db executeQuery:@"SELECT value FROM credential_metadata WHERE key='namespace'"]; if ([ns next]) credentialNamespace = [ns stringForColumnIndex:0]; [ns close];
    [self migrateCredentialsOnQueue]; [self normalizeRecentServersOnQueue];
    if (db.hadError) NSLog(@"MUDatabase: Error: %@ (Code: %i)", db.lastErrorMessage, db.lastErrorCode);
}
+ (NSString *)passwordAccount:(NSInteger)ident { return [NSString stringWithFormat:@"%@:favourite:%ld", credentialNamespace, (long)ident]; }
+ (NSString *)tokenAccount:(NSString *)host port:(NSInteger)port { return [NSString stringWithFormat:@"%@:tokens:%@", credentialNamespace, [[NSJSONSerialization dataWithJSONObject:@[MUHostKey(host) ?: @"", @(port)] options:0 error:nil] base64EncodedStringWithOptions:0]]; }
+ (BOOL)migrateData:(NSData *)data account:(NSString *)account {
    if (!credentialNamespace.length) return NO; OSStatus st; [MUCredentialStore dataForAccount:account status:&st];
    if (st == errSecItemNotFound) st = [MUCredentialStore setData:data forAccount:account]; return st == errSecSuccess;
}
+ (void)migrateCredentialsOnQueue {
    credentialsPendingMigration = NO; NSMutableArray *pws = [NSMutableArray array], *toks = [NSMutableArray array], *cf = [NSMutableArray array], *ct = [NSMutableArray array];
    FMResultSet *r = [db executeQuery:@"SELECT id,password FROM favourites WHERE password IS NOT NULL"]; while ([r next]) [pws addObject:@[@([r longLongIntForColumnIndex:0]), [r stringForColumnIndex:1] ?: @""]]; [r close];
    r = [db executeQuery:@"SELECT id,hostname,port,tokens FROM tokens WHERE tokens IS NOT NULL ORDER BY id DESC"]; while ([r next]) [toks addObject:@[@([r longLongIntForColumnIndex:0]), [r stringForColumnIndex:1] ?: @"", @([r intForColumnIndex:2]), [r dataForColumnIndex:3] ?: NSData.data]]; [r close];
    for (NSArray *x in pws) { NSString *pw = x[1]; if (!pw.length || [self migrateData:[pw dataUsingEncoding:NSUTF8StringEncoding] account:[self passwordAccount:[x[0] integerValue]]]) [cf addObject:x[0]]; else credentialsPendingMigration = YES; }
    for (NSArray *x in toks) { if ([self migrateData:x[3] account:[self tokenAccount:x[1] port:[x[2] integerValue]]]) [ct addObject:x[0]]; else credentialsPendingMigration = YES; }
    if (cf.count || ct.count) { [db beginTransaction]; for (NSNumber *i in cf) if (![db executeUpdate:@"UPDATE favourites SET password=NULL WHERE id=?", i]) credentialsPendingMigration = YES; for (NSNumber *i in ct) if (![db executeUpdate:@"DELETE FROM tokens WHERE id=?", i]) credentialsPendingMigration = YES; if (![db commit]) { [db rollback]; credentialsPendingMigration = YES; } }
    r = [db executeQuery:@"PRAGMA user_version"]; NSInteger ver = [r next] ? [r intForColumnIndex:0] : 0; [r close];
    if (!credentialsPendingMigration && ver < 1 && !db.isInTransaction && [db executeUpdate:@"VACUUM"]) [db executeUpdate:@"PRAGMA user_version=1"];
}
+ (void)storeFavourite:(MUFavouriteServer *)s {
    MUDatabasePerform(^{
        [self openDatabaseIfNeeded]; if (!credentialNamespace.length) { [MUCredentialStore reportFailure:errSecNotAvailable]; return; }
        BOOL created = !s.hasPrimaryKey;
        if (created) { if (![db executeUpdate:@"INSERT INTO favourites (name,hostname,port,username,password) VALUES (?,?,?,?,NULL)", s.displayName, s.hostName, @(s.port), s.userName]) return; s.primaryKey = (NSInteger)db.lastInsertRowId; }
        OSStatus st = [MUCredentialStore setData:[s.password dataUsingEncoding:NSUTF8StringEncoding] forAccount:[self passwordAccount:s.primaryKey]];
        if (st != errSecSuccess) { if (created) { [db executeUpdate:@"DELETE FROM favourites WHERE id=?", @(s.primaryKey)]; s.primaryKey = -1; } [MUCredentialStore reportFailure:st]; return; }
        if (!created) [db executeUpdate:@"UPDATE favourites SET name=?,hostname=?,port=?,username=?,password=NULL WHERE id=?", s.displayName, s.hostName, @(s.port), s.userName, @(s.primaryKey)];
    });
}
+ (void)storePassword:(NSString *)pw forFavouriteWithPrimaryKey:(NSInteger)pk {
    if (pk < 0 || !pw.length) return;
    MUDatabasePerform(^{
        [self openDatabaseIfNeeded]; FMResultSet *r = [db executeQuery:@"SELECT id FROM favourites WHERE id=?", @(pk)]; BOOL ok = [r next]; [r close]; if (!ok) return;
        OSStatus st = [MUCredentialStore setData:[pw dataUsingEncoding:NSUTF8StringEncoding] forAccount:[self passwordAccount:pk]];
        if (st == errSecSuccess) [db executeUpdate:@"UPDATE favourites SET password=NULL WHERE id=?", @(pk)]; else [MUCredentialStore reportFailure:st];
    });
}
+ (void)deleteFavourite:(MUFavouriteServer *)s {
    MUDatabasePerform(^{ [self openDatabaseIfNeeded]; NSAssert(s.hasPrimaryKey, @"Cannot delete a FavouriteServer not originated from the database."); OSStatus st = [MUCredentialStore setData:nil forAccount:[self passwordAccount:s.primaryKey]]; if (st != errSecSuccess) { [MUCredentialStore reportFailure:st]; return; } [db executeUpdate:@"DELETE FROM `favourites` WHERE `id`=?", @(s.primaryKey)]; });
}
+ (NSMutableArray *)fetchAllFavourites {
    __block NSMutableArray *favs = nil;
    MUDatabasePerform(^{
        [self openDatabaseIfNeeded]; favs = [NSMutableArray array]; if (credentialsPendingMigration) [self migrateCredentialsOnQueue];
        NSDictionary<NSString *, NSData *> *secs = credentialNamespace.length ? [MUCredentialStore allDataForAccountPrefix:[credentialNamespace stringByAppendingString:@":favourite:"]] : nil;
        FMResultSet *res = [db executeQuery:@"SELECT `id`,`name`,`hostname`,`port`,`username`,`password` FROM `favourites`"];
        while ([res next]) { MUFavouriteServer *fs = [MUFavouriteServer new]; fs.primaryKey = [res intForColumnIndex:0]; fs.displayName = [res stringForColumnIndex:1]; fs.hostName = [res stringForColumnIndex:2]; fs.port = [res intForColumnIndex:3]; fs.userName = [res stringForColumnIndex:4]; NSData *sec = secs[[self passwordAccount:fs.primaryKey]]; fs.password = sec ? [[NSString alloc] initWithData:sec encoding:NSUTF8StringEncoding] : [res stringForColumnIndex:5]; [favs addObject:fs]; }
        [res close];
    });
    return favs;
}
+ (void)normalizeRecentServersOnQueue {
    FMResultSet *rows = [db executeQuery:@"SELECT `id`,`hostname`,`port`,`name` FROM `recent_servers` ORDER BY `id` DESC"]; if (!rows) return;
    NSMutableArray<NSArray *> *recs = [NSMutableArray array]; while ([rows next]) [recs addObject:@[@([rows longLongIntForColumnIndex:0]), [rows stringForColumnIndex:1] ?: @"", @([rows intForColumnIndex:2]), [rows stringForColumnIndex:3] ?: @""]]; [rows close];
    if (!recs.count) return; NSMutableSet<NSString *> *seen = [NSMutableSet set]; [db beginTransaction];
    for (NSArray *r in recs) {
        NSString *rh = r[1], *rn = r[3], *canon = MUValidHost(rh, [r[2] integerValue]), *k = canon ? MUEndpointKey(canon, [r[2] integerValue]) : nil;
        if (!k || [seen containsObject:k]) { [db executeUpdate:@"DELETE FROM `recent_servers` WHERE `id`=?", r[0]]; continue; }
        [seen addObject:k]; NSString *tn = [rn stringByTrimmingCharactersInSet:NSCharacterSet.whitespaceAndNewlineCharacterSet], *sn = tn.length ? tn : canon;
        if ([MUHostKey(sn) isEqualToString:canon]) sn = canon;
        if (![rh isEqualToString:canon] || ![rn isEqualToString:sn]) [db executeUpdate:@"UPDATE `recent_servers` SET `hostname`=?, `name`=? WHERE `id`=?", canon, sn, r[0]];
    }
    [db commit];
}
+ (void)recordRecentServerWithHostname:(NSString *)hostname port:(NSUInteger)port displayName:(NSString *)displayName username:(NSString *)username {
    NSString *host = MUValidHost(hostname, (NSInteger)port); if (!host) return;
    NSString *tn = [displayName stringByTrimmingCharactersInSet:NSCharacterSet.whitespaceAndNewlineCharacterSet], *sn = tn.length ? tn : host;
    if ([MUHostKey(sn) isEqualToString:host] && [sn hasSuffix:@"."]) sn = host;
    MUDatabasePerform(^{ [self openDatabaseIfNeeded]; [db beginTransaction]; MUDeleteHostVariants(@"recent_servers", host, (NSInteger)port); [db executeUpdate:@"INSERT INTO `recent_servers` (`hostname`,`port`,`name`,`username`) VALUES (?,?,?,?)", host, @(port), sn, username ?: @""]; [db executeUpdate:@"DELETE FROM `recent_servers` WHERE `id` NOT IN (SELECT `id` FROM `recent_servers` ORDER BY `id` DESC LIMIT 3)"]; [db commit]; });
}
+ (NSArray<MUFavouriteServer *> *)recentServers {
    __block NSMutableArray *out = [NSMutableArray array];
    MUDatabasePerform(^{ [self openDatabaseIfNeeded]; FMResultSet *r = [db executeQuery:@"SELECT `hostname`,`port`,`name`,`username` FROM `recent_servers` ORDER BY `id` DESC LIMIT 3"]; while ([r next]) [out addObject:[[MUFavouriteServer alloc] initWithDisplayName:[r stringForColumnIndex:2] hostName:[r stringForColumnIndex:0] port:[r intForColumnIndex:1] userName:[r stringForColumnIndex:3] password:nil]]; [r close]; });
    return out;
}
+ (void)deleteRecentServer:(MUFavouriteServer *)s { NSString *h = MUHostKey(s.hostName); if (h.length) MUDatabasePerform(^{ [self openDatabaseIfNeeded]; [db beginTransaction]; MUDeleteHostVariants(@"recent_servers", h, (NSInteger)s.port); [db commit]; }); }
+ (void)storeDigest:(NSString *)hash forServerWithHostname:(NSString *)hostname port:(NSInteger)port {
    NSString *host = MUValidHost(hostname, port); if (!host || !hash.length) return;
    MUDatabasePerform(^{ [self openDatabaseIfNeeded]; if (![db beginTransaction]) return; BOOL ok = MUDeleteHostVariants(@"cert", host, port) && [db executeUpdate:@"INSERT INTO `cert` (`hostname`,`port`,`digest`) VALUES (?,?,?)", host, @(port), hash]; if (!ok || ![db commit]) [db rollback]; });
}
+ (NSString *)digestForServerWithHostname:(NSString *)hostname port:(NSInteger)port {
    NSString *host = MUValidHost(hostname, port); if (!host) return nil; __block NSString *digest = nil;
    MUDatabasePerform(^{ [self openDatabaseIfNeeded]; FMResultSet *r = [db executeQuery:@"SELECT `hostname`,`digest` FROM `cert` WHERE `port`=?", @(port)]; while ([r next]) { if (![MUHostKey([r stringForColumnIndex:0]) isEqualToString:host]) continue; NSString *c = [r stringForColumnIndex:1]; if (digest && ![digest isEqualToString:c]) { digest = nil; break; } digest = c; } [r close]; });
    return digest;
}
+ (void)storeUsername:(NSString *)username forServerWithHostname:(NSString *)hostname port:(NSInteger)port {
    NSString *host = MUValidHost(hostname, port); if (!host) return;
    MUDatabasePerform(^{ [self openDatabaseIfNeeded]; [db beginTransaction]; MUDeleteHostVariants(@"usernames", host, port); [db executeUpdate:@"INSERT INTO `usernames` (`hostname`,`port`,`username`) VALUES (?,?,?)", host, @(port), username ?: @""]; [db commit]; });
}
+ (NSString *)usernameForServerWithHostname:(NSString *)hostname port:(NSInteger)port {
    NSString *host = MUValidHost(hostname, port); if (!host) return nil; __block NSString *user = nil;
    MUDatabasePerform(^{ [self openDatabaseIfNeeded]; FMResultSet *r = [db executeQuery:@"SELECT `hostname`,`username` FROM `usernames` WHERE `port`=? ORDER BY `id` DESC", @(port)]; while ([r next]) if ([MUHostKey([r stringForColumnIndex:0]) isEqualToString:host]) { user = [r stringForColumnIndex:1]; break; } [r close]; });
    return user;
}
+ (void)storeAccessTokens:(NSArray *)tokens forServerWithHostname:(NSString *)hostname port:(NSInteger)port {
    NSString *host = MUValidHost(hostname, port); if (!host) return;
    for (id t in tokens) if (![t isKindOfClass:NSString.class]) return;
    NSData *data = tokens.count ? [NSJSONSerialization dataWithJSONObject:tokens options:0 error:nil] : nil;
    MUDatabasePerform(^{ [self openDatabaseIfNeeded]; OSStatus st = credentialNamespace.length ? [MUCredentialStore setData:data forAccount:[self tokenAccount:host port:port]] : errSecNotAvailable; if (st == errSecSuccess) [db executeUpdate:@"DELETE FROM tokens WHERE lower(hostname)=lower(?) AND port=?", host, @(port)]; else [MUCredentialStore reportFailure:st]; });
}
+ (NSArray *)accessTokensForServerWithHostname:(NSString *)hostname port:(NSInteger)port {
    NSString *host = MUValidHost(hostname, port); if (!host) return nil; __block NSArray *tokens = nil;
    MUDatabasePerform(^{
        [self openDatabaseIfNeeded]; if (credentialsPendingMigration) [self migrateCredentialsOnQueue];
        OSStatus st; NSData *data = [MUCredentialStore dataForAccount:[self tokenAccount:host port:port] status:&st];
        if (st != errSecSuccess) { FMResultSet *r = [db executeQuery:@"SELECT tokens FROM tokens WHERE lower(hostname)=lower(?) AND port=? ORDER BY id DESC LIMIT 1", host, @(port)]; if ([r next]) data = [r dataForColumnIndex:0]; [r close]; }
        id dec = data ? [NSJSONSerialization JSONObjectWithData:data options:0 error:nil] : nil;
        if ([dec isKindOfClass:NSArray.class]) { BOOL ok = YES; for (id v in dec) if (![v isKindOfClass:NSString.class]) ok = NO; if (ok) tokens = dec; }
    });
    return tokens;
}
+ (NSDictionary<NSString *, NSNumber *> *)userVolumesForServerWithHostname:(NSString *)hostname port:(NSInteger)port {
    NSString *host = MUValidHost(hostname, port); if (!host) return @{}; NSString *key = MUEndpointKey(host, port);
    os_unfair_lock_lock(&volumeLock); NSDictionary *snap = [volumeCache[key] copy]; os_unfair_lock_unlock(&volumeLock);
    if (snap) return snap;
    __block NSMutableDictionary<NSString *, NSNumber *> *loaded = [NSMutableDictionary dictionary];
    MUDatabasePerform(^{ [self openDatabaseIfNeeded]; FMResultSet *r = [db executeQuery:@"SELECT `identity`,`volume` FROM `user_volumes` WHERE `hostname`=? AND `port`=?", host, @(port)]; while ([r next]) { NSString *ident = [r stringForColumnIndex:0]; if (ident.length) loaded[ident] = @((float)[r doubleForColumnIndex:1]); } [r close]; });
    os_unfair_lock_lock(&volumeLock);
    if (!volumeCache) volumeCache = [NSMutableDictionary dictionary];
    NSMutableDictionary *entry = volumeCache[key];
    if (!entry) { entry = loaded; NSDictionary *p = pendingVolumeWrites[key]; for (NSString *i in p) { if (p[i] == NSNull.null) [entry removeObjectForKey:i]; else entry[i] = p[i]; } volumeCache[key] = entry; }
    snap = [entry copy]; os_unfair_lock_unlock(&volumeLock); return snap;
}
+ (void)storeVolume:(float)volume forUserIdentity:(NSString *)identity hostname:(NSString *)hostname port:(NSInteger)port {
    NSString *host = MUValidHost(hostname, port); if (!host || !identity.length) return;
    float clamped = fminf(fmaxf(volume, 0.f), 2.f); BOOL isDef = fabsf(clamped - 1.f) < 0.005f; NSString *key = MUEndpointKey(host, port);
    os_unfair_lock_lock(&volumeLock);
    NSMutableDictionary *c = volumeCache[key]; if (c) { if (isDef) [c removeObjectForKey:identity]; else c[identity] = @(clamped); }
    if (!pendingVolumeWrites) pendingVolumeWrites = [NSMutableDictionary dictionary];
    (pendingVolumeWrites[key] ?: (pendingVolumeWrites[key] = [NSMutableDictionary dictionary]))[identity] = isDef ? (id)NSNull.null : @(clamped);
    BOOL schedule = !volumeFlushScheduled; volumeFlushScheduled = YES; os_unfair_lock_unlock(&volumeLock);
    if (!schedule) return;
    dispatch_async(MUDatabaseQueue(), ^{
        os_unfair_lock_lock(&volumeLock); NSDictionary *batch = [pendingVolumeWrites copy]; [pendingVolumeWrites removeAllObjects]; volumeFlushScheduled = NO; os_unfair_lock_unlock(&volumeLock);
        if (!batch.count) return;
        [self openDatabaseIfNeeded]; [db beginTransaction];
        for (NSString *ek in batch) {
            NSUInteger sep = [ek rangeOfString:@":" options:NSBackwardsSearch].location; if (sep == NSNotFound) continue;
            NSString *h = [ek substringToIndex:sep]; NSInteger p = [[ek substringFromIndex:sep + 1] integerValue]; NSDictionary *ch = batch[ek];
            for (NSString *i in ch) { id v = ch[i]; if (v == NSNull.null) [db executeUpdate:@"DELETE FROM `user_volumes` WHERE `hostname`=? AND `port`=? AND `identity`=?", h, @(p), i]; else [db executeUpdate:@"INSERT OR REPLACE INTO `user_volumes` (`hostname`,`port`,`identity`,`volume`) VALUES (?,?,?,?)", h, @(p), i, v]; }
        }
        [db commit];
    });
}
@end
