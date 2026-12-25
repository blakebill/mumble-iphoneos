// Use of this source code is governed by the BSD-style license in LICENSE.
@class MLCertificate;
@interface MUCertificateViewController : UITableViewController
- (id) initWithPersistentRef:(NSData *)persistentRef;
- (id) initWithCertificate:(MLCertificate *)cert;
- (id) initWithCertificates:(NSArray *)certs;
- (void) showDataForCertificate:(MLCertificate *)cert;
- (void) updateCertificateDisplay;
@end
