// Use of this source code is governed by the BSD-style license in LICENSE.
#import "MUCredentialStore.h"
NSNotificationName const MUCredentialStorageDidFailNotification = @"MUCredentialStorageDidFailNotification";
static NSString *MUServiceName(void) { return [NSBundle.mainBundle.bundleIdentifier ?: @"com.rubycore.mumble" stringByAppendingString:@".server-credentials.v1"]; }
@implementation MUCredentialStore
+ (NSDictionary *)queryForAccount:(NSString *)account { return @{(__bridge id)kSecClass:(__bridge id)kSecClassGenericPassword, (__bridge id)kSecAttrService:MUServiceName(), (__bridge id)kSecAttrAccount:account, (__bridge id)kSecAttrSynchronizable:@NO}; }
+ (NSData *)dataForAccount:(NSString *)account status:(OSStatus *)status {
    NSMutableDictionary *q = [[self queryForAccount:account] mutableCopy]; q[(__bridge id)kSecReturnData] = @YES; q[(__bridge id)kSecMatchLimit] = (__bridge id)kSecMatchLimitOne;
    CFTypeRef res = NULL; OSStatus st = SecItemCopyMatching((__bridge CFDictionaryRef)q, &res); if (status) *status = st; return CFBridgingRelease(res); }
+ (NSDictionary<NSString *, NSData *> *)allDataForAccountPrefix:(NSString *)prefix {
    NSDictionary *q = @{(__bridge id)kSecClass:(__bridge id)kSecClassGenericPassword, (__bridge id)kSecAttrService:MUServiceName(), (__bridge id)kSecAttrSynchronizable:@NO, (__bridge id)kSecReturnAttributes:@YES, (__bridge id)kSecReturnData:@YES, (__bridge id)kSecMatchLimit:(__bridge id)kSecMatchLimitAll};
    CFTypeRef res = NULL; OSStatus st = SecItemCopyMatching((__bridge CFDictionaryRef)q, &res); id raw = CFBridgingRelease(res);
    if (st == errSecItemNotFound) return @{}; if (st != errSecSuccess) return nil;
    NSArray *list = [raw isKindOfClass:NSArray.class] ? raw : ([raw isKindOfClass:NSDictionary.class] ? @[raw] : nil);
    NSMutableDictionary<NSString *, NSData *> *out = [NSMutableDictionary dictionaryWithCapacity:list.count];
    for (NSDictionary *d in list) { NSString *a = d[(__bridge id)kSecAttrAccount]; NSData *v = d[(__bridge id)kSecValueData]; if ([a isKindOfClass:NSString.class] && [v isKindOfClass:NSData.class] && (!prefix.length || [a hasPrefix:prefix])) out[a] = v; } return out; }
+ (OSStatus)setData:(NSData *)data forAccount:(NSString *)account {
    OSStatus cur; NSData *existing = [self dataForAccount:account status:&cur];
    if (cur != errSecSuccess && cur != errSecItemNotFound) return cur;
    if ((data.length && [existing isEqual:data]) || (!data.length && cur == errSecItemNotFound)) return errSecSuccess;
    NSDictionary *q = [self queryForAccount:account];
    if (!data.length) { OSStatus r = SecItemDelete((__bridge CFDictionaryRef)q); return r == errSecItemNotFound ? errSecSuccess : r; }
    NSDictionary *attrs = @{(__bridge id)kSecValueData:data, (__bridge id)kSecAttrAccessible:(__bridge id)kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly};
    OSStatus r = SecItemUpdate((__bridge CFDictionaryRef)q, (__bridge CFDictionaryRef)attrs);
    if (r == errSecItemNotFound) { NSMutableDictionary *item = [q mutableCopy]; [item addEntriesFromDictionary:attrs]; r = SecItemAdd((__bridge CFDictionaryRef)item, NULL); }
    if (r == errSecSuccess) { OSStatus ver; NSData *saved = [self dataForAccount:account status:&ver]; if (ver != errSecSuccess || ![saved isEqual:data]) return ver == errSecSuccess ? errSecDecode : ver; }
    return r;
}
+ (void)reportFailure:(OSStatus)status { if (status == errSecSuccess) return; NSLog(@"Credential storage unavailable (status %d)", (int)status); dispatch_async(dispatch_get_main_queue(), ^{ static NSTimeInterval last = -1000; NSTimeInterval now = NSProcessInfo.processInfo.systemUptime; if (now - last < 5) return; last = now; [NSNotificationCenter.defaultCenter postNotificationName:MUCredentialStorageDidFailNotification object:nil]; }); }
@end
