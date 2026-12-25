// Use of this source code is governed by the BSD-style license in LICENSE.
@import Foundation;
#import "MLClient.h"
FOUNDATION_EXPORT NSNotificationName const MUCertificatesDidChangeNotification;
@interface MUCertificateController : NSObject
+ (MLCertificate *) certificateWithPersistentRef:(NSData *)persistentRef;
+ (OSStatus) deleteCertificateWithPersistentRef:(NSData *)persistentRef;
+ (void) setDefaultCertificateByPersistentRef:(NSData *)persistentRef;
+ (MLCertificate *) defaultCertificate;
+ (NSArray *) persistentRefsForIdentities;
+ (void)notifyCertificatesChanged;
+ (BOOL)importIdentityFromPKCS12Data:(NSData *)pkcs12Data password:(NSString *)password persistentRef:(NSData **)outPersistentRef status:(OSStatus *)outStatus;
@end
