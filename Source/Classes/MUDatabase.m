// Use of this source code is governed by the BSD-style license in LICENSE.
#import "MUDatabase.h"
#import "MUFavouriteServer.h"
#import "MUCredentialStore.h"
#import "MUInterface.h"
#import <os/lock.h>
#import <sqlite3.h>

static sqlite3 *db; static NSMutableDictionary<NSString *, NSValue *> *stmtCache;
static NSString *credentialNamespace; static BOOL credentialsPendingMigration, volumeFlushScheduled;
static void *MUDatabaseQueueKey = &MUDatabaseQueueKey; static os_unfair_lock volumeLock = OS_UNFAIR_LOCK_INIT;
static NSMutableDictionary<NSString *, NSMutableDictionary<NSString *, NSNumber *> *> *volumeCache;
static NSMutableDictionary<NSString *, NSMutableDictionary<NSString *, id> *> *pendingVolumeWrites;

static NSString *MUHostKey(NSString *h) { return MUTrimmedHost(h, YES).lowercaseString; }
static NSString *MUValidHost(NSString *h, NSInteger p) { NSString *k = MUHostKey(h); return (k.length && p > 0 && p <= UINT16_MAX) ? k : nil; }
static NSString *MUEndpointKey(NSString *h, NSInteger p) { return [NSString stringWithFormat:@"%@:%ld", h, (long)p]; }
static dispatch_queue_t MUDatabaseQueue(void) {
    static dispatch_queue_t q; static dispatch_once_t o;
    dispatch_once(&o, ^{
        dispatch_queue_attr_t a = dispatch_queue_attr_make_with_qos_class(dispatch_queue_attr_make_with_autorelease_frequency(DISPATCH_QUEUE_SERIAL, DISPATCH_AUTORELEASE_FREQUENCY_WORK_ITEM), QOS_CLASS_USER_INITIATED, 0);
        q = dispatch_queue_create("com.rubycore.mumble.database", a); dispatch_queue_set_specific(q, MUDatabaseQueueKey, MUDatabaseQueueKey, NULL);
    });
    return q;
}
static void MUDatabasePerform(dispatch_block_t b) { if (dispatch_get_specific(MUDatabaseQueueKey) == MUDatabaseQueueKey) b(); else dispatch_sync(MUDatabaseQueue(), b); }
static sqlite3_stmt *MUSQLPrepare(NSString *sql, BOOL *cached) {
    if (!db) return NULL;
    sqlite3_stmt *st = (sqlite3_stmt *)stmtCache[sql].pointerValue;
    if (st && !sqlite3_stmt_busy(st)) { sqlite3_reset(st); *cached = YES; return st; }
    sqlite3_stmt *fresh = NULL; if (sqlite3_prepare_v2(db, sql.UTF8String, -1, &fresh, NULL) != SQLITE_OK) return NULL;
    if (!st) { stmtCache[sql] = [NSValue valueWithPointer:fresh]; *cached = YES; } else *cached = NO;
    return fresh;
}
static void MUSQLBind(sqlite3_stmt *st, NSArray *args) {
    for (NSUInteger i = 0; i < args.count; i++) {
        id v = args[i]; int idx = (int)i + 1;
        if (v == NSNull.null) sqlite3_bind_null(st, idx);
        else if ([v isKindOfClass:NSData.class]) { NSData *d = v; sqlite3_bind_blob(st, idx, d.bytes ?: "", (int)d.length, SQLITE_TRANSIENT); }
        else if ([v isKindOfClass:NSNumber.class]) { NSNumber *n = v; if (CFNumberIsFloatType((__bridge CFNumberRef)n)) sqlite3_bind_double(st, idx, n.doubleValue); else sqlite3_bind_int64(st, idx, n.longLongValue); }
        else sqlite3_bind_text(st, idx, [(NSString *)v UTF8String] ?: "", -1, SQLITE_TRANSIENT);
    }
}
static void MUSQLFinish(sqlite3_stmt *st, BOOL cached) { if (cached) { sqlite3_reset(st); sqlite3_clear_bindings(st); } else sqlite3_finalize(st); }
static void MUSQLClearCache(void) { for (NSValue *v in stmtCache.allValues) sqlite3_finalize((sqlite3_stmt *)v.pointerValue); [stmtCache removeAllObjects]; }
static BOOL MUSQLExec(NSString *sql, NSArray *args) {
    BOOL cached = NO; sqlite3_stmt *st = MUSQLPrepare(sql, &cached); if (!st) return NO;
    MUSQLBind(st, args); int rc = sqlite3_step(st); MUSQLFinish(st, cached); return rc == SQLITE_DONE || rc == SQLITE_ROW;
}
static BOOL MUSQLQuery(NSString *sql, NSArray *args, void (^row)(sqlite3_stmt *st, BOOL *stop)) {
    BOOL cached = NO; sqlite3_stmt *st = MUSQLPrepare(sql, &cached); if (!st) return NO;
    MUSQLBind(st, args); BOOL stop = NO;
    while (!stop && sqlite3_step(st) == SQLITE_ROW) row(st, &stop);
    MUSQLFinish(st, cached); return YES;
}
static NSString *MUColStr(sqlite3_stmt *st, int c) {
    if (sqlite3_column_type(st, c) == SQLITE_NULL) return nil;
    const unsigned char *t = sqlite3_column_text(st, c); return t ? [NSString stringWithUTF8String:(const char *)t] : nil;
}
static NSData *MUColData(sqlite3_stmt *st, int c) {
    if (sqlite3_column_type(st, c) == SQLITE_NULL) return nil;
    int n = sqlite3_column_bytes(st, c); const void *b = sqlite3_column_blob(st, c);
    return n > 0 && b ? [NSData dataWithBytes:b length:(NSUInteger)n] : [NSData data];
}
static BOOL MUSQLBegin(void) { return MUSQLExec(@"BEGIN EXCLUSIVE TRANSACTION", nil); }
static BOOL MUSQLCommit(void) { return MUSQLExec(@"COMMIT TRANSACTION", nil); }
static BOOL MUSQLRollback(void) { return MUSQLExec(@"ROLLBACK TRANSACTION", nil); }
static BOOL MUDeleteHostVariants(NSString *table, NSString *host, NSInteger port) {
    NSMutableArray<NSNumber *> *ids = [NSMutableArray array];
    if (!MUSQLQuery([NSString stringWithFormat:@"SELECT `id`,`hostname` FROM `%@` WHERE `port`=?", table], @[@(port)], ^(sqlite3_stmt *st, BOOL *stop) {
        (void)stop; if ([MUHostKey(MUColStr(st, 1)) isEqualToString:host]) [ids addObject:@(sqlite3_column_int64(st, 0))];
    })) return NO;
    NSString *del = [NSString stringWithFormat:@"DELETE FROM `%@` WHERE `id`=?", table];
    for (NSNumber *rid in ids) if (!MUSQLExec(del, @[rid])) return NO;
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
+ (void)performAsync:(dispatch_block_t)b { if (b) dispatch_async(MUDatabaseQueue(), b); }
+ (void)initializeDatabase { [self performAsync:^{ [self openDatabaseIfNeeded]; }]; }
+ (void)migrateLegacyCredentials { MUDatabasePerform(^{ [self openDatabaseIfNeeded]; [self migrateCredentialsOnQueue]; }); }
+ (void)openDatabaseIfNeeded {
    if (db) return; [self moveOldDatabases];
    if (sqlite3_open_v2([self filePath].fileSystemRepresentation, &db, SQLITE_OPEN_READWRITE | SQLITE_OPEN_CREATE | SQLITE_OPEN_FULLMUTEX, NULL) != SQLITE_OK) { if (db) sqlite3_close(db); db = NULL; return; }
    sqlite3_busy_timeout(db, 3000); stmtCache = [NSMutableDictionary dictionary];
    MUSQLExec(@"PRAGMA secure_delete=ON", nil); MUSQLBegin();
    for (NSString *sql in @[
        @"CREATE TABLE IF NOT EXISTS `favourites` (`id` INTEGER PRIMARY KEY AUTOINCREMENT, `name` TEXT, `hostname` TEXT, `port` INTEGER DEFAULT 64738, `username` TEXT, `password` TEXT)",
        @"CREATE TABLE IF NOT EXISTS `cert` (`id` INTEGER PRIMARY KEY AUTOINCREMENT, `hostname` TEXT, `port` INTEGER, `digest` TEXT)", @"CREATE UNIQUE INDEX IF NOT EXISTS `cert_host_port` ON `cert`(`hostname`,`port`)", @"CREATE INDEX IF NOT EXISTS `cert_port_idx` ON `cert`(`port`)",
        @"CREATE TABLE IF NOT EXISTS `recent_servers` (`id` INTEGER PRIMARY KEY AUTOINCREMENT, `hostname` TEXT NOT NULL COLLATE NOCASE, `port` INTEGER NOT NULL, `name` TEXT, `username` TEXT, UNIQUE(`hostname`,`port`))", @"CREATE INDEX IF NOT EXISTS `recent_servers_port_idx` ON `recent_servers`(`port`)",
        @"CREATE TABLE IF NOT EXISTS `usernames` (`id` INTEGER PRIMARY KEY AUTOINCREMENT, `hostname` TEXT, `port` INTEGER, `username` TEXT)", @"CREATE UNIQUE INDEX IF NOT EXISTS `usernames_host_port` ON `usernames`(`hostname`,`port`)", @"CREATE INDEX IF NOT EXISTS `usernames_port_idx` ON `usernames`(`port`)",
        @"CREATE TABLE IF NOT EXISTS `tokens` (`id` INTEGER PRIMARY KEY AUTOINCREMENT, `hostname` TEXT, `port` INTEGER, `tokens` BLOB)", @"CREATE UNIQUE INDEX IF NOT EXISTS `tokens_host_port` ON `tokens`(`hostname`,`port`)", @"CREATE INDEX IF NOT EXISTS `tokens_port_idx` ON `tokens`(`port`)",
        @"CREATE TABLE IF NOT EXISTS `user_volumes` (`hostname` TEXT NOT NULL, `port` INTEGER NOT NULL, `identity` TEXT NOT NULL, `volume` REAL NOT NULL, PRIMARY KEY(`hostname`,`port`,`identity`))", @"CREATE INDEX IF NOT EXISTS `user_volumes_port_idx` ON `user_volumes`(`port`)",
        @"CREATE TABLE IF NOT EXISTS credential_metadata (key TEXT PRIMARY KEY, value TEXT NOT NULL)"]) MUSQLExec(sql, nil);
    MUSQLExec(@"INSERT OR IGNORE INTO credential_metadata (key,value) VALUES ('namespace',?)", @[NSUUID.UUID.UUIDString]); MUSQLCommit();
    MUSQLQuery(@"SELECT value FROM credential_metadata WHERE key='namespace'", nil, ^(sqlite3_stmt *st, BOOL *stop) { credentialNamespace = MUColStr(st, 0); *stop = YES; });
    [self migrateCredentialsOnQueue]; [self normalizeRecentServersOnQueue];
    int err = sqlite3_errcode(db); if (err != SQLITE_OK && err != SQLITE_DONE && err != SQLITE_ROW) NSLog(@"MUDatabase: Error: %s (Code: %i)", sqlite3_errmsg(db), err);
}
+ (NSString *)passwordAccount:(NSInteger)ident { return [NSString stringWithFormat:@"%@:favourite:%ld", credentialNamespace, (long)ident]; }
+ (NSString *)tokenAccount:(NSString *)host port:(NSInteger)port { return [NSString stringWithFormat:@"%@:tokens:%@", credentialNamespace, [[NSJSONSerialization dataWithJSONObject:@[MUHostKey(host) ?: @"", @(port)] options:0 error:nil] base64EncodedStringWithOptions:0]]; }
+ (BOOL)migrateData:(NSData *)data account:(NSString *)account {
    if (!credentialNamespace.length) return NO; OSStatus st; [MUCredentialStore dataForAccount:account status:&st];
    if (st == errSecItemNotFound) st = [MUCredentialStore setData:data forAccount:account]; return st == errSecSuccess;
}
+ (void)migrateCredentialsOnQueue {
    credentialsPendingMigration = NO; NSMutableArray *pws = [NSMutableArray array], *toks = [NSMutableArray array], *cf = [NSMutableArray array], *ct = [NSMutableArray array];
    MUSQLQuery(@"SELECT id,password FROM favourites WHERE password IS NOT NULL", nil, ^(sqlite3_stmt *st, BOOL *stop) { (void)stop; [pws addObject:@[@(sqlite3_column_int64(st, 0)), MUColStr(st, 1) ?: @""]]; });
    MUSQLQuery(@"SELECT id,hostname,port,tokens FROM tokens WHERE tokens IS NOT NULL ORDER BY id DESC", nil, ^(sqlite3_stmt *st, BOOL *stop) { (void)stop; [toks addObject:@[@(sqlite3_column_int64(st, 0)), MUColStr(st, 1) ?: @"", @(sqlite3_column_int(st, 2)), MUColData(st, 3) ?: NSData.data]]; });
    for (NSArray *x in pws) { NSString *pw = x[1]; if (!pw.length || [self migrateData:[pw dataUsingEncoding:NSUTF8StringEncoding] account:[self passwordAccount:[x[0] integerValue]]]) [cf addObject:x[0]]; else credentialsPendingMigration = YES; }
    for (NSArray *x in toks) { if ([self migrateData:x[3] account:[self tokenAccount:x[1] port:[x[2] integerValue]]]) [ct addObject:x[0]]; else credentialsPendingMigration = YES; }
    if (cf.count || ct.count) { MUSQLBegin(); for (NSNumber *i in cf) if (!MUSQLExec(@"UPDATE favourites SET password=NULL WHERE id=?", @[i])) credentialsPendingMigration = YES; for (NSNumber *i in ct) if (!MUSQLExec(@"DELETE FROM tokens WHERE id=?", @[i])) credentialsPendingMigration = YES; if (!MUSQLCommit()) { MUSQLRollback(); credentialsPendingMigration = YES; } }
    __block NSInteger ver = 0; MUSQLQuery(@"PRAGMA user_version", nil, ^(sqlite3_stmt *st, BOOL *stop) { ver = sqlite3_column_int(st, 0); *stop = YES; });
    if (!credentialsPendingMigration && ver < 1 && db && sqlite3_get_autocommit(db) != 0) { MUSQLClearCache(); if (sqlite3_exec(db, "VACUUM", NULL, NULL, NULL) == SQLITE_OK) sqlite3_exec(db, "PRAGMA user_version=1", NULL, NULL, NULL); }
}
+ (void)storeFavourite:(MUFavouriteServer *)s {
    MUDatabasePerform(^{
        [self openDatabaseIfNeeded]; if (!credentialNamespace.length) { [MUCredentialStore reportFailure:errSecNotAvailable]; return; }
        BOOL created = !s.hasPrimaryKey;
        if (created) { if (!MUSQLExec(@"INSERT INTO favourites (name,hostname,port,username,password) VALUES (?,?,?,?,NULL)", @[s.displayName ?: NSNull.null, s.hostName ?: NSNull.null, @(s.port), s.userName ?: NSNull.null])) return; s.primaryKey = (NSInteger)sqlite3_last_insert_rowid(db); }
        OSStatus st = [MUCredentialStore setData:[s.password dataUsingEncoding:NSUTF8StringEncoding] forAccount:[self passwordAccount:s.primaryKey]];
        if (st != errSecSuccess) { if (created) { MUSQLExec(@"DELETE FROM favourites WHERE id=?", @[@(s.primaryKey)]); s.primaryKey = -1; } [MUCredentialStore reportFailure:st]; return; }
        if (!created) MUSQLExec(@"UPDATE favourites SET name=?,hostname=?,port=?,username=?,password=NULL WHERE id=?", @[s.displayName ?: NSNull.null, s.hostName ?: NSNull.null, @(s.port), s.userName ?: NSNull.null, @(s.primaryKey)]);
    });
}
+ (void)storePassword:(NSString *)pw forFavouriteWithPrimaryKey:(NSInteger)pk {
    if (pk < 0 || !pw.length) return;
    MUDatabasePerform(^{
        [self openDatabaseIfNeeded]; __block BOOL ok = NO; MUSQLQuery(@"SELECT id FROM favourites WHERE id=?", @[@(pk)], ^(sqlite3_stmt *st, BOOL *stop) { (void)st; ok = YES; *stop = YES; }); if (!ok) return;
        OSStatus st = [MUCredentialStore setData:[pw dataUsingEncoding:NSUTF8StringEncoding] forAccount:[self passwordAccount:pk]];
        if (st == errSecSuccess) MUSQLExec(@"UPDATE favourites SET password=NULL WHERE id=?", @[@(pk)]); else [MUCredentialStore reportFailure:st];
    });
}
+ (void)deleteFavourite:(MUFavouriteServer *)s {
    MUDatabasePerform(^{ [self openDatabaseIfNeeded]; NSAssert(s.hasPrimaryKey, @"Cannot delete a FavouriteServer not originated from the database."); OSStatus st = [MUCredentialStore setData:nil forAccount:[self passwordAccount:s.primaryKey]]; if (st != errSecSuccess) { [MUCredentialStore reportFailure:st]; return; } MUSQLExec(@"DELETE FROM `favourites` WHERE `id`=?", @[@(s.primaryKey)]); });
}
+ (NSMutableArray *)fetchAllFavourites {
    __block NSMutableArray *favs = nil;
    MUDatabasePerform(^{
        [self openDatabaseIfNeeded]; favs = [NSMutableArray array]; if (credentialsPendingMigration) [self migrateCredentialsOnQueue];
        NSDictionary<NSString *, NSData *> *secs = credentialNamespace.length ? [MUCredentialStore allDataForAccountPrefix:[credentialNamespace stringByAppendingString:@":favourite:"]] : nil;
        MUSQLQuery(@"SELECT `id`,`name`,`hostname`,`port`,`username`,`password` FROM `favourites`", nil, ^(sqlite3_stmt *st, BOOL *stop) {
            (void)stop; MUFavouriteServer *fs = [MUFavouriteServer new]; fs.primaryKey = sqlite3_column_int(st, 0); fs.displayName = MUColStr(st, 1); fs.hostName = MUColStr(st, 2); fs.port = (NSUInteger)sqlite3_column_int(st, 3); fs.userName = MUColStr(st, 4);
            NSData *sec = secs[[self passwordAccount:fs.primaryKey]]; fs.password = sec ? [[NSString alloc] initWithData:sec encoding:NSUTF8StringEncoding] : MUColStr(st, 5); [favs addObject:fs];
        });
    });
    return favs;
}
+ (void)normalizeRecentServersOnQueue {
    NSMutableArray<NSArray *> *recs = [NSMutableArray array];
    if (!MUSQLQuery(@"SELECT `id`,`hostname`,`port`,`name` FROM `recent_servers` ORDER BY `id` DESC", nil, ^(sqlite3_stmt *st, BOOL *stop) { (void)stop; [recs addObject:@[@(sqlite3_column_int64(st, 0)), MUColStr(st, 1) ?: @"", @(sqlite3_column_int(st, 2)), MUColStr(st, 3) ?: @""]]; })) return;
    if (!recs.count) return; NSMutableSet<NSString *> *seen = [NSMutableSet set]; MUSQLBegin();
    for (NSArray *r in recs) {
        NSString *rh = r[1], *rn = r[3], *canon = MUValidHost(rh, [r[2] integerValue]), *k = canon ? MUEndpointKey(canon, [r[2] integerValue]) : nil;
        if (!k || [seen containsObject:k]) { MUSQLExec(@"DELETE FROM `recent_servers` WHERE `id`=?", @[r[0]]); continue; }
        [seen addObject:k]; NSString *tn = [rn stringByTrimmingCharactersInSet:NSCharacterSet.whitespaceAndNewlineCharacterSet], *sn = tn.length ? tn : canon;
        if ([MUHostKey(sn) isEqualToString:canon]) sn = canon;
        if (![rh isEqualToString:canon] || ![rn isEqualToString:sn]) MUSQLExec(@"UPDATE `recent_servers` SET `hostname`=?, `name`=? WHERE `id`=?", @[canon, sn, r[0]]);
    }
    MUSQLCommit();
}
+ (void)recordRecentServerWithHostname:(NSString *)hostname port:(NSUInteger)port displayName:(NSString *)displayName username:(NSString *)username {
    NSString *host = MUValidHost(hostname, (NSInteger)port); if (!host) return;
    NSString *tn = [displayName stringByTrimmingCharactersInSet:NSCharacterSet.whitespaceAndNewlineCharacterSet], *sn = tn.length ? tn : host;
    if ([MUHostKey(sn) isEqualToString:host] && [sn hasSuffix:@"."]) sn = host;
    MUDatabasePerform(^{ [self openDatabaseIfNeeded]; MUSQLBegin(); MUDeleteHostVariants(@"recent_servers", host, (NSInteger)port); MUSQLExec(@"INSERT INTO `recent_servers` (`hostname`,`port`,`name`,`username`) VALUES (?,?,?,?)", @[host, @(port), sn, username ?: @""]); MUSQLExec(@"DELETE FROM `recent_servers` WHERE `id` NOT IN (SELECT `id` FROM `recent_servers` ORDER BY `id` DESC LIMIT 3)", nil); MUSQLCommit(); });
}
+ (NSArray<MUFavouriteServer *> *)recentServers {
    __block NSMutableArray *out = [NSMutableArray array];
    MUDatabasePerform(^{ [self openDatabaseIfNeeded]; MUSQLQuery(@"SELECT `hostname`,`port`,`name`,`username` FROM `recent_servers` ORDER BY `id` DESC LIMIT 3", nil, ^(sqlite3_stmt *st, BOOL *stop) { (void)stop; [out addObject:[[MUFavouriteServer alloc] initWithDisplayName:MUColStr(st, 2) hostName:MUColStr(st, 0) port:(NSUInteger)sqlite3_column_int(st, 1) userName:MUColStr(st, 3) password:nil]]; }); });
    return out;
}
+ (void)deleteRecentServer:(MUFavouriteServer *)s { NSString *h = MUHostKey(s.hostName); if (h.length) MUDatabasePerform(^{ [self openDatabaseIfNeeded]; MUSQLBegin(); MUDeleteHostVariants(@"recent_servers", h, (NSInteger)s.port); MUSQLCommit(); }); }
+ (void)storeDigest:(NSString *)hash forServerWithHostname:(NSString *)hostname port:(NSInteger)port {
    NSString *host = MUValidHost(hostname, port); if (!host || !hash.length) return;
    MUDatabasePerform(^{ [self openDatabaseIfNeeded]; if (!MUSQLBegin()) return; BOOL ok = MUDeleteHostVariants(@"cert", host, port) && MUSQLExec(@"INSERT INTO `cert` (`hostname`,`port`,`digest`) VALUES (?,?,?)", @[host, @(port), hash]); if (!ok || !MUSQLCommit()) MUSQLRollback(); });
}
+ (NSString *)digestForServerWithHostname:(NSString *)hostname port:(NSInteger)port {
    NSString *host = MUValidHost(hostname, port); if (!host) return nil; __block NSString *digest = nil;
    MUDatabasePerform(^{ [self openDatabaseIfNeeded]; MUSQLQuery(@"SELECT `hostname`,`digest` FROM `cert` WHERE `port`=?", @[@(port)], ^(sqlite3_stmt *st, BOOL *stop) { if (![MUHostKey(MUColStr(st, 0)) isEqualToString:host]) return; NSString *c = MUColStr(st, 1); if (digest && ![digest isEqualToString:c]) { digest = nil; *stop = YES; return; } digest = c; }); });
    return digest;
}
+ (void)storeUsername:(NSString *)username forServerWithHostname:(NSString *)hostname port:(NSInteger)port {
    NSString *host = MUValidHost(hostname, port); if (!host) return;
    MUDatabasePerform(^{ [self openDatabaseIfNeeded]; MUSQLBegin(); MUDeleteHostVariants(@"usernames", host, port); MUSQLExec(@"INSERT INTO `usernames` (`hostname`,`port`,`username`) VALUES (?,?,?)", @[host, @(port), username ?: @""]); MUSQLCommit(); });
}
+ (NSString *)usernameForServerWithHostname:(NSString *)hostname port:(NSInteger)port {
    NSString *host = MUValidHost(hostname, port); if (!host) return nil; __block NSString *user = nil;
    MUDatabasePerform(^{ [self openDatabaseIfNeeded]; MUSQLQuery(@"SELECT `hostname`,`username` FROM `usernames` WHERE `port`=? ORDER BY `id` DESC", @[@(port)], ^(sqlite3_stmt *st, BOOL *stop) { if ([MUHostKey(MUColStr(st, 0)) isEqualToString:host]) { user = MUColStr(st, 1); *stop = YES; } }); });
    return user;
}
+ (void)storeAccessTokens:(NSArray *)tokens forServerWithHostname:(NSString *)hostname port:(NSInteger)port {
    NSString *host = MUValidHost(hostname, port); if (!host) return;
    for (id t in tokens) if (![t isKindOfClass:NSString.class]) return;
    NSData *data = tokens.count ? [NSJSONSerialization dataWithJSONObject:tokens options:0 error:nil] : nil;
    MUDatabasePerform(^{ [self openDatabaseIfNeeded]; OSStatus st = credentialNamespace.length ? [MUCredentialStore setData:data forAccount:[self tokenAccount:host port:port]] : errSecNotAvailable; if (st == errSecSuccess) MUSQLExec(@"DELETE FROM tokens WHERE lower(hostname)=lower(?) AND port=?", @[host, @(port)]); else [MUCredentialStore reportFailure:st]; });
}
+ (NSArray *)accessTokensForServerWithHostname:(NSString *)hostname port:(NSInteger)port {
    NSString *host = MUValidHost(hostname, port); if (!host) return nil; __block NSArray *tokens = nil;
    MUDatabasePerform(^{
        [self openDatabaseIfNeeded]; if (credentialsPendingMigration) [self migrateCredentialsOnQueue];
        OSStatus st; __block NSData *data = [MUCredentialStore dataForAccount:[self tokenAccount:host port:port] status:&st];
        if (st != errSecSuccess) MUSQLQuery(@"SELECT tokens FROM tokens WHERE lower(hostname)=lower(?) AND port=? ORDER BY id DESC LIMIT 1", @[host, @(port)], ^(sqlite3_stmt *q, BOOL *stop) { data = MUColData(q, 0); *stop = YES; });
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
    MUDatabasePerform(^{ [self openDatabaseIfNeeded]; MUSQLQuery(@"SELECT `identity`,`volume` FROM `user_volumes` WHERE `hostname`=? AND `port`=?", @[host, @(port)], ^(sqlite3_stmt *st, BOOL *stop) { (void)stop; NSString *ident = MUColStr(st, 0); if (ident.length) loaded[ident] = @((float)sqlite3_column_double(st, 1)); }); });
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
        [self openDatabaseIfNeeded]; MUSQLBegin();
        for (NSString *ek in batch) {
            NSUInteger sep = [ek rangeOfString:@":" options:NSBackwardsSearch].location; if (sep == NSNotFound) continue;
            NSString *h = [ek substringToIndex:sep]; NSInteger p = [[ek substringFromIndex:sep + 1] integerValue]; NSDictionary *ch = batch[ek];
            for (NSString *i in ch) { id v = ch[i]; if (v == NSNull.null) MUSQLExec(@"DELETE FROM `user_volumes` WHERE `hostname`=? AND `port`=? AND `identity`=?", @[h, @(p), i]); else MUSQLExec(@"INSERT OR REPLACE INTO `user_volumes` (`hostname`,`port`,`identity`,`volume`) VALUES (?,?,?,?)", @[h, @(p), i, v]); }
        }
        MUSQLCommit();
    });
}
@end
