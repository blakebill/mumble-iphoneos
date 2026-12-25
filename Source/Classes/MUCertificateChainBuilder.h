// Use of this source code is governed by the BSD-style license in LICENSE.
@interface MUCertificateChainBuilder : NSObject
+ (NSArray *) buildChainFromPersistentRef:(NSData *)persistentRef;
@end
