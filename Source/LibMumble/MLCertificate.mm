#import "MLInternal.h"
#include <mumble/Cert.hpp>
#include <openssl/bn.h>
#include <openssl/evp.h>
#include <openssl/pkcs12.h>
#include <openssl/provider.h>
#include <openssl/rand.h>
#include <openssl/x509v3.h>
#include <os/lock.h>
NSString *MLCertificateItemCommonName = @"CN", *MLCertificateItemOrganization = @"O";
namespace {
struct MLUnfairLock { os_unfair_lock &l; explicit MLUnfairLock(os_unfair_lock &x) : l(x) { os_unfair_lock_lock(&l); } ~MLUnfairLock() { os_unfair_lock_unlock(&l); } };
template <typename T, typename F> static NSData *MLToDER(T *obj, F encode) {
    if (!obj) return nil;
    int sz = encode(obj, nullptr); if (sz <= 0) return nil;
    NSMutableData *d = [NSMutableData dataWithLength:(NSUInteger)sz]; auto b = static_cast<unsigned char *>(d.mutableBytes);
    return encode(obj, &b) == sz ? d : nil;
}
}
EVP_PKEY *MLCreatePrivateKeyFromData(NSData *data) {
    if (!data.length) return nullptr; auto b = static_cast<const unsigned char *>(data.bytes); return d2i_AutoPrivateKey(nullptr, &b, (long)data.length);
}
@implementation MLCertificate {
    X509 *_x509; NSData *_certificate, *_privateKey; os_unfair_lock _cacheLock; BOOL _metadataLoaded;
    NSDate *_notBefore, *_notAfter; NSDictionary<NSString *, NSString *> *_subjectAttrs, *_issuerAttrs; NSString *_emailAddress;
    NSMutableDictionary<NSString *, NSData *> *_digestCache; NSMutableDictionary<NSString *, NSString *> *_hexDigestCache;
}
- (instancetype)init { if ((self = [super init])) _cacheLock = OS_UNFAIR_LOCK_INIT; return self; }
- (void)dealloc { if (_x509) X509_free(_x509); }
+ (instancetype)certificateWithX509:(X509 *)x509 der:(NSData *)der privateKey:(NSData *)key {
    if (!x509 || !der.length) return nil;
    MLCertificate *r = [self new]; X509_up_ref(x509); r->_x509 = x509; r->_certificate = [der copy]; r->_privateKey = [key copy]; return r;
}
+ (instancetype)certificateWithCertificate:(NSData *)certificate privateKey:(NSData *)key {
    if (!certificate.length) return nil; auto p = static_cast<const unsigned char *>(certificate.bytes);
    X509 *x509 = d2i_X509(nullptr, &p, (long)certificate.length); if (!x509) return nil;
    MLCertificate *r = [self new]; r->_x509 = x509; r->_certificate = [certificate copy]; r->_privateKey = [key copy]; return r;
}
- (void)ensureMetadataLoaded {
    { MLUnfairLock g(_cacheLock); if (_metadataLoaded) return; }
    NSDate *before = nil, *after = nil; NSDictionary *subj = @{}, *iss = @{}; NSString *email = nil;
    if (_x509) {
        X509_up_ref(_x509); mumble::Cert cert(_x509);
        before = [NSDate dateWithTimeIntervalSince1970:std::chrono::duration<double>(cert.since().time_since_epoch()).count()];
        after = [NSDate dateWithTimeIntervalSince1970:std::chrono::duration<double>(cert.until().time_since_epoch()).count()];
        auto fill = [](const mumble::Cert::Attributes &attrs) {
            NSMutableDictionary *d = [NSMutableDictionary dictionaryWithCapacity:attrs.size()];
            for (const auto &[k, v] : attrs) d[MLString(k)] = MLString(v); return [d copy];
        };
        subj = fill(cert.subjectAttributes()); iss = fill(cert.issuerAttributes());
        if (auto *names = static_cast<GENERAL_NAMES *>(X509_get_ext_d2i(_x509, NID_subject_alt_name, nullptr, nullptr))) {
            for (int i = 0; i < sk_GENERAL_NAME_num(names); ++i) {
                GENERAL_NAME *n = sk_GENERAL_NAME_value(names, i);
                if (n->type == GEN_EMAIL) { email = [[NSString alloc] initWithBytes:ASN1_STRING_get0_data(n->d.ia5) length:ASN1_STRING_length(n->d.ia5) encoding:NSASCIIStringEncoding]; break; }
            }
            GENERAL_NAMES_free(names);
        }
    }
    MLUnfairLock g(_cacheLock);
    if (!_metadataLoaded) { _notBefore = before; _notAfter = after; _subjectAttrs = subj; _issuerAttrs = iss; _emailAddress = email; _metadataLoaded = YES; }
}
+ (instancetype)selfSignedCertificateWithName:(NSString *)name email:(NSString *)email {
    EVP_PKEY_CTX *ctx = EVP_PKEY_CTX_new_id(EVP_PKEY_RSA, nullptr); EVP_PKEY *key = nullptr; X509 *cert = X509_new();
    BOOL ok = ctx && cert && EVP_PKEY_keygen_init(ctx) > 0 && EVP_PKEY_CTX_set_rsa_keygen_bits(ctx, 2048) > 0 && EVP_PKEY_keygen(ctx, &key) > 0;
    if (ok) {
        unsigned char serial[16]; ok = RAND_bytes(serial, sizeof(serial)) > 0; serial[0] &= 0x7f;
        BIGNUM *bn = ok ? BN_bin2bn(serial, sizeof(serial), nullptr) : nullptr;
        ok = bn && BN_to_ASN1_INTEGER(bn, X509_get_serialNumber(cert)); BN_free(bn);
        ok = ok && X509_set_version(cert, 2) && X509_set_pubkey(cert, key) &&
            X509_gmtime_adj(X509_getm_notBefore(cert), -60) && X509_gmtime_adj(X509_getm_notAfter(cert), 60L * 60 * 24 * 365 * 20);
        X509_NAME *subj = X509_get_subject_name(cert); NSData *cn = [(name.length ? name : @"Mumble User") dataUsingEncoding:NSUTF8StringEncoding];
        ok = ok && X509_NAME_add_entry_by_txt(subj, "CN", MBSTRING_UTF8, static_cast<const unsigned char *>(cn.bytes), (int)cn.length, -1, 0);
        if (email.length) {
            GENERAL_NAMES *names = sk_GENERAL_NAME_new_null(); GENERAL_NAME *gen = GENERAL_NAME_new();
            ASN1_IA5STRING *addr = ASN1_IA5STRING_new(); NSData *b = [email dataUsingEncoding:NSASCIIStringEncoding];
            if (names && gen && addr && b && ASN1_STRING_set(addr, b.bytes, (int)b.length)) {
                GENERAL_NAME_set0_value(gen, GEN_EMAIL, addr); addr = nullptr; sk_GENERAL_NAME_push(names, gen); gen = nullptr;
                ok = ok && X509_add1_ext_i2d(cert, NID_subject_alt_name, names, 0, 0);
            } else ok = NO;
            ASN1_IA5STRING_free(addr); GENERAL_NAME_free(gen); GENERAL_NAMES_free(names);
        }
        ok = ok && X509_set_issuer_name(cert, subj) && X509_sign(cert, key, EVP_sha256()) > 0;
    }
    MLCertificate *r = ok ? [self certificateWithX509:cert der:MLToDER(cert, i2d_X509) privateKey:MLToDER(key, i2d_PrivateKey)] : nil;
    X509_free(cert); EVP_PKEY_free(key); EVP_PKEY_CTX_free(ctx); return r;
}
+ (NSArray *)certificatesWithPKCS12:(NSData *)data password:(NSString *)password {
    if (!data.length) return nil;
    static dispatch_once_t once; dispatch_once(&once, ^{ OSSL_PROVIDER_load(nullptr, "default"); OSSL_PROVIDER_load(nullptr, "legacy"); });
    auto bytes = static_cast<const unsigned char *>(data.bytes); PKCS12 *p12 = d2i_PKCS12(nullptr, &bytes, (long)data.length);
    EVP_PKEY *key = nullptr; X509 *leaf = nullptr; STACK_OF(X509) *chain = nullptr;
    if (!p12 || !PKCS12_parse(p12, password.UTF8String ?: "", &key, &leaf, &chain)) {
        PKCS12_free(p12); EVP_PKEY_free(key); X509_free(leaf); sk_X509_pop_free(chain, X509_free); return nil;
    }
    NSMutableArray *r = [NSMutableArray array];
    if (MLCertificate *first = [self certificateWithX509:leaf der:MLToDER(leaf, i2d_X509) privateKey:MLToDER(key, i2d_PrivateKey)]) [r addObject:first];
    for (int i = 0; i < sk_X509_num(chain); ++i) { X509 *c = sk_X509_value(chain, i); if (MLCertificate *it = [self certificateWithX509:c der:MLToDER(c, i2d_X509) privateKey:nil]) [r addObject:it]; }
    PKCS12_free(p12); EVP_PKEY_free(key); X509_free(leaf); sk_X509_pop_free(chain, X509_free); return r.count ? r : nil;
}
+ (instancetype)certificateWithPKCS12:(NSData *)data password:(NSString *)password { return [[self certificatesWithPKCS12:data password:password] firstObject]; }
+ (NSData *)exportCertificateChainAsPKCS12:(NSArray *)chain withPassword:(NSString *)password {
    MLCertificate *first = chain.firstObject; if (!first.hasCertificate || !first->_x509) return nil;
    EVP_PKEY *key = MLCreatePrivateKeyFromData(first.privateKey); STACK_OF(X509) *extra = sk_X509_new_null();
    for (NSUInteger i = 1; i < chain.count; ++i) { MLCertificate *it = chain[i]; if (it->_x509) { X509_up_ref(it->_x509); sk_X509_push(extra, it->_x509); } }
    const char *pass = password.UTF8String ?: "";
    PKCS12 *p12 = PKCS12_create(pass, "Mumble Identity", key, first->_x509, extra, NID_pbe_WithSHA1And3_Key_TripleDES_CBC, NID_pbe_WithSHA1And3_Key_TripleDES_CBC, 0, 0, 0);
    if (p12 && !PKCS12_set_mac(p12, pass, -1, nullptr, 0, PKCS12_DEFAULT_ITER, EVP_sha1())) { PKCS12_free(p12); p12 = nullptr; }
    NSData *data = MLToDER(p12, i2d_PKCS12); PKCS12_free(p12); EVP_PKEY_free(key); sk_X509_pop_free(extra, X509_free); return data;
}
- (NSData *)exportPKCS12WithPassword:(NSString *)password { return [MLCertificate exportCertificateChainAsPKCS12:@[self] withPassword:password]; }
- (BOOL)hasCertificate { return _certificate.length > 0; }
- (BOOL)hasPrivateKey { return _privateKey.length > 0; }
- (NSData *)certificate { return _certificate; }
- (NSData *)privateKey { return _privateKey; }
- (NSData *)digest { return [self digestOfKind:@"sha1"]; }
- (NSData *)digestOfKind:(NSString *)kind {
    if (!kind.length || !_certificate.length) return nil; NSString *key = kind.lowercaseString;
    { MLUnfairLock g(_cacheLock); if (NSData *c = _digestCache[key]) return c; }
    const EVP_MD *alg = [key isEqualToString:@"sha256"] ? EVP_sha256() : [key isEqualToString:@"sha1"] ? EVP_sha1() : EVP_get_digestbyname(key.UTF8String);
    unsigned char d[EVP_MAX_MD_SIZE]; unsigned int sz = 0;
    NSData *out = (alg && EVP_Digest(_certificate.bytes, _certificate.length, d, &sz, alg, nullptr)) ? [NSData dataWithBytes:d length:sz] : nil;
    if (out) { MLUnfairLock g(_cacheLock); if (!_digestCache) _digestCache = [NSMutableDictionary dictionaryWithCapacity:2]; _digestCache[key] = out; }
    return out;
}
- (NSString *)hexDigest { return [self hexDigestOfKind:@"sha1"]; }
- (NSString *)hexDigestOfKind:(NSString *)kind {
    if (!kind.length || !_certificate.length) return nil; NSString *key = kind.lowercaseString;
    { MLUnfairLock g(_cacheLock); if (NSString *c = _hexDigestCache[key]) return c; }
    NSData *d = [self digestOfKind:key]; if (!d) return nil;
    static const char kHex[] = "0123456789abcdef"; const auto *b = static_cast<const uint8_t *>(d.bytes); char buf[EVP_MAX_MD_SIZE * 2];
    for (NSUInteger i = 0; i < d.length; ++i) { buf[i * 2] = kHex[b[i] >> 4]; buf[i * 2 + 1] = kHex[b[i] & 0xf]; }
    NSString *text = [[NSString alloc] initWithBytes:buf length:d.length * 2 encoding:NSASCIIStringEncoding];
    if (text) { MLUnfairLock g(_cacheLock); if (!_hexDigestCache) _hexDigestCache = [NSMutableDictionary dictionaryWithCapacity:2]; _hexDigestCache[key] = text; }
    return text;
}
- (NSDate *)notBefore { [self ensureMetadataLoaded]; return _notBefore; }
- (NSDate *)notAfter { [self ensureMetadataLoaded]; return _notAfter; }
- (BOOL)isValidOnDate:(NSDate *)date { [self ensureMetadataLoaded]; return date && _notBefore && _notAfter && [date compare:_notBefore] != NSOrderedAscending && [date compare:_notAfter] != NSOrderedDescending; }
- (BOOL)isSignedBy:(MLCertificate *)parent {
    if (!_x509 || !parent || !parent->_x509) return NO;
    EVP_PKEY *key = X509_get0_pubkey(parent->_x509);
    return key && X509_NAME_cmp(X509_get_issuer_name(_x509), X509_get_subject_name(parent->_x509)) == 0 && X509_verify(_x509, key) == 1;
}
- (NSString *)subjectItem:(NSString *)item { if (!item.length || !_certificate.length) return nil; [self ensureMetadataLoaded]; return _subjectAttrs[item]; }
- (NSString *)issuerItem:(NSString *)item { if (!item.length || !_certificate.length) return nil; [self ensureMetadataLoaded]; return _issuerAttrs[item]; }
- (NSString *)commonName { return [self subjectItem:@"CN"]; }
- (NSString *)subjectName { return self.commonName ?: self.emailAddress ?: @""; }
- (NSString *)issuerName { return [self issuerItem:@"CN"] ?: @""; }
- (NSString *)emailAddress { [self ensureMetadataLoaded]; return _emailAddress; }
@end
