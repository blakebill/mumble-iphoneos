// Use of this source code is governed by the BSD-style license in LICENSE.
#import <Foundation/Foundation.h>
#import <Security/Security.h>
FOUNDATION_EXPORT NSNotificationName const MUCredentialStorageDidFailNotification;
@interface MUCredentialStore : NSObject
+ (NSData *)dataForAccount:(NSString *)account status:(OSStatus *)status;
+ (NSDictionary<NSString *, NSData *> *)allDataForAccountPrefix:(NSString *)prefix;
+ (OSStatus)setData:(NSData *)data forAccount:(NSString *)account;
+ (void)reportFailure:(OSStatus)status;
@end
