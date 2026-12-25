// Use of this source code is governed by the BSD-style license in LICENSE.
#import "MUCertificateViewController.h"
@class MUServerCertificateTrustViewController;
@protocol MUServerCertificateTrustViewControllerProtocol <NSObject>
- (void) serverCertificateTrustViewControllerDidDismiss:(MUServerCertificateTrustViewController *)trustView;
@end
@interface MUServerCertificateTrustViewController : MUCertificateViewController <UIAdaptivePresentationControllerDelegate>
- (id<MUServerCertificateTrustViewControllerProtocol>) delegate;
- (void) setDelegate:(id<MUServerCertificateTrustViewControllerProtocol>)delegate;
@end
