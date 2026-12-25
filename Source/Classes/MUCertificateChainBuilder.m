#import "MUCertificateChainBuilder.h"
#include "MLClient.h"

static id MUCBSecMatch(NSDictionary *q) { CFTypeRef r = NULL; OSStatus e = SecItemCopyMatching((__bridge CFDictionaryRef)q, &r); id o = CFBridgingRelease(r); return e == noErr ? o : nil; }
static NSDictionary *GetAttrs(SecCertificateRef cert) {
    return MUCBSecMatch(@{(__bridge id)kSecValueRef: (__bridge id)cert, (__bridge id)kSecReturnRef: @YES, (__bridge id)kSecReturnAttributes: @YES, (__bridge id)kSecMatchLimit: (__bridge id)kSecMatchLimitOne});
}
static MLCertificate *MLCert(SecCertificateRef cert) { return [MLCertificate certificateWithCertificate:CFBridgingRelease(SecCertificateCopyData(cert)) privateKey:nil]; }

static NSArray *FindValidParents(SecCertificateRef cert) {
    NSData *issuer = GetAttrs(cert)[(__bridge id)kSecAttrIssuer]; if (!issuer) return nil;
    NSArray *all = MUCBSecMatch(@{(__bridge id)kSecClass: (__bridge id)kSecClassCertificate, (__bridge id)kSecAttrSubject: issuer, (__bridge id)kSecReturnAttributes: @YES, (__bridge id)kSecReturnRef: @YES, (__bridge id)kSecMatchLimit: (__bridge id)kSecMatchLimitAll});
    MLCertificate *child = all.count ? MLCert(cert) : nil; if (!child) return nil;
    NSDate *now = NSDate.date; NSMutableArray *valid = [NSMutableArray array];
    for (NSDictionary *a in all) {
        id pRef = a[(__bridge id)kSecValueRef]; MLCertificate *p = MLCert((__bridge SecCertificateRef)pRef);
        if ([p isValidOnDate:now] && [child isSignedBy:p]) [valid addObject:pRef];
    }
    return valid.count ? valid : nil;
}

static NSArray *BuildChain(SecCertificateRef cert, NSMutableSet<NSData *> *visited, BOOL *isFull) {
    if (!cert || visited.count >= 16) { if (isFull) *isFull = NO; return nil; }
    NSData *der = CFBridgingRelease(SecCertificateCopyData(cert));
    if (!der.length || [visited containsObject:der]) { if (isFull) *isFull = NO; return nil; }
    [visited addObject:der];
    NSDictionary *a = GetAttrs(cert);
    if ([a[(__bridge id)kSecAttrSubject] isEqualToData:a[(__bridge id)kSecAttrIssuer]]) {
        MLCertificate *c = [MLCertificate certificateWithCertificate:der privateKey:nil];
        if ([c isValidOnDate:NSDate.date] && [c isSignedBy:c]) { if (isFull) *isFull = YES; return nil; }
    }
    if (isFull) *isFull = NO;
    for (id obj in FindValidParents(cert)) {
        BOOL full = NO; NSArray *p = BuildChain((__bridge SecCertificateRef)obj, visited, &full);
        if (isFull) *isFull = full;
        if (full) return p.count ? [@[obj] arrayByAddingObjectsFromArray:p] : @[obj];
    }
    [visited removeObject:der]; return nil;
}

@implementation MUCertificateChainBuilder
+ (NSArray *)buildChainFromPersistentRef:(NSData *)persistentRef {
    if (!persistentRef.length) return nil;
    id thing = MUCBSecMatch(@{(__bridge id)kSecValuePersistentRef: persistentRef, (__bridge id)kSecReturnRef: @YES, (__bridge id)kSecMatchLimit: (__bridge id)kSecMatchLimitOne});
    if (!thing) return nil;
    NSMutableArray *chain = [NSMutableArray arrayWithObject:thing];
    CFTypeID tid = CFGetTypeID((__bridge CFTypeRef)thing);
    if (tid == SecIdentityGetTypeID()) {
        SecCertificateRef cert = NULL;
        if (SecIdentityCopyCertificate((__bridge SecIdentityRef)thing, &cert) == errSecSuccess && cert) {
            NSArray *p = BuildChain(cert, [NSMutableSet set], NULL); if (p.count) [chain addObjectsFromArray:p]; CFRelease(cert);
        }
    } else if (tid == SecCertificateGetTypeID()) {
        NSArray *p = BuildChain((__bridge SecCertificateRef)thing, [NSMutableSet set], NULL); if (p.count) [chain addObjectsFromArray:p];
    }
    return chain;
}
@end
