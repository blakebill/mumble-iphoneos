// Use of this source code is governed by the BSD-style license in LICENSE.
@interface MUCertificateCell : UITableViewCell
+ (MUCertificateCell *) certificateCell;
- (void) setSubjectName:(NSString *)name;
- (void) setEmail:(NSString *)email;
- (void) setIssuerText:(NSString *)issuerText;
- (void) setExpiryText:(NSString *)expiryText;
- (void) setIsIntermediate:(BOOL)isIntermediate;
- (void) setIsExpired:(BOOL)isExpired;
- (void) setIsCurrentCertificate:(BOOL)isSelected;
- (void) configureWithSubject:(NSString *)name email:(NSString *)email issuer:(NSString *)issuer expiry:(NSString *)expiry isIntermediate:(BOOL)isIntermediate isExpired:(BOOL)isExpired isCurrent:(BOOL)isCurrent;
@end
