#import "MUCertificateController.h"
#import "MLClient.h"

NSNotificationName const MUCertificatesDidChangeNotification = @"MUCertificatesDidChangeNotification";
static id MUSecMatch(NSDictionary *q) { CFTypeRef r = NULL; OSStatus e = SecItemCopyMatching((__bridge CFDictionaryRef)q, &r); id o = CFBridgingRelease(r); return e == noErr ? o : nil; }

@implementation MUCertificateController
+ (MLCertificate *)certificateWithPersistentRef:(NSData *)persistentRef {
    if (!persistentRef.length) return nil;
    id thing = MUSecMatch(@{(__bridge id)kSecValuePersistentRef: persistentRef, (__bridge id)kSecReturnRef: @YES, (__bridge id)kSecMatchLimit: (__bridge id)kSecMatchLimitOne});
    if (!thing) return nil;
    CFTypeID tid = CFGetTypeID((__bridge CFTypeRef)thing);
    if (tid == SecCertificateGetTypeID()) return [MLCertificate certificateWithCertificate:CFBridgingRelease(SecCertificateCopyData((__bridge SecCertificateRef)thing)) privateKey:nil];
    if (tid != SecIdentityGetTypeID()) return nil;
    MLCertificate *cert = nil; SecCertificateRef sc = NULL; SecKeyRef sk = NULL;
    if (SecIdentityCopyCertificate((__bridge SecIdentityRef)thing, &sc) == noErr) {
        if (SecIdentityCopyPrivateKey((__bridge SecIdentityRef)thing, &sk) == noErr) {
            NSData *pk = MUSecMatch(@{(__bridge id)kSecValueRef: (__bridge id)sk, (__bridge id)kSecReturnData: @YES, (__bridge id)kSecMatchLimit: (__bridge id)kSecMatchLimitOne});
            if (pk) cert = [MLCertificate certificateWithCertificate:CFBridgingRelease(SecCertificateCopyData(sc)) privateKey:pk];
            CFRelease(sk);
        }
        CFRelease(sc);
    }
    return cert;
}

+ (OSStatus)deleteCertificateWithPersistentRef:(NSData *)persistentRef {
    if (!persistentRef.length) return errSecParam;
    OSStatus st = SecItemDelete((__bridge CFDictionaryRef)@{(__bridge id)kSecValuePersistentRef: persistentRef});
    NSUserDefaults *d = NSUserDefaults.standardUserDefaults;
    if (st == errSecSuccess && [[d objectForKey:@"DefaultCertificate"] isEqualToData:persistentRef]) {
        NSArray *rem = [self persistentRefsForIdentities];
        if (rem.count) [d setObject:rem.firstObject forKey:@"DefaultCertificate"]; else [d removeObjectForKey:@"DefaultCertificate"];
    }
    return st;
}
+ (MLCertificate *)defaultCertificate { return [self certificateWithPersistentRef:[NSUserDefaults.standardUserDefaults objectForKey:@"DefaultCertificate"]]; }
+ (void)setDefaultCertificateByPersistentRef:(NSData *)ref { [NSUserDefaults.standardUserDefaults setObject:ref forKey:@"DefaultCertificate"]; }
+ (void)notifyCertificatesChanged {
    if (!NSThread.isMainThread) { dispatch_async(dispatch_get_main_queue(), ^{ [self notifyCertificatesChanged]; }); return; }
    [NSNotificationCenter.defaultCenter postNotificationName:MUCertificatesDidChangeNotification object:nil];
}
+ (NSArray *)persistentRefsForIdentities {
    return MUSecMatch(@{(__bridge id)kSecClass: (__bridge id)kSecClassIdentity, (__bridge id)kSecReturnPersistentRef: @YES, (__bridge id)kSecMatchLimit: (__bridge id)kSecMatchLimitAll});
}

+ (BOOL)importIdentityFromPKCS12Data:(NSData *)pkcs12Data password:(NSString *)password persistentRef:(NSData **)outRef status:(OSStatus *)outStatus {
    if (outRef) *outRef = nil;
    if (!pkcs12Data.length) { if (outStatus) *outStatus = errSecParam; return NO; }
    CFArrayRef raw = NULL;
    OSStatus err = SecPKCS12Import((__bridge CFDataRef)pkcs12Data, (__bridge CFDictionaryRef)@{(__bridge id)kSecImportExportPassphrase: password ?: @""}, &raw);
    NSArray *items = CFBridgingRelease(raw);
    id ident = (err == errSecSuccess && items.count) ? items.firstObject[(__bridge id)kSecImportItemIdentity] : nil;
    if (!ident) { if (outStatus) *outStatus = (err != errSecSuccess) ? err : errSecDecode; return NO; }
    CFTypeRef pRes = NULL;
    err = SecItemAdd((__bridge CFDictionaryRef)@{(__bridge id)kSecValueRef: ident, (__bridge id)kSecAttrAccessible: (__bridge id)kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly, (__bridge id)kSecReturnPersistentRef: @YES}, &pRes);
    NSData *data = CFBridgingRelease(pRes);
    if (outStatus) *outStatus = err;
    if (err != noErr || !data) return NO;
    if (![self defaultCertificate]) [self setDefaultCertificateByPersistentRef:data];
    if (outRef) *outRef = data;
    return YES;
}
@end
