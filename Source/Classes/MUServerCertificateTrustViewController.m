#import "MUInterface.h"
#import "MUServerCertificateTrustViewController.h"

@interface MUServerCertificateTrustViewController ()
@property(nonatomic, weak) id<MUServerCertificateTrustViewControllerProtocol> delegate;
@end

@implementation MUServerCertificateTrustViewController { BOOL _notifiedDismiss; }
- (void)viewWillAppear:(BOOL)animated {
    [super viewWillAppear:animated]; MUConfigureDetailTable(self, nil);
    self.navigationController.presentationController.delegate = self;
    self.navigationItem.leftBarButtonItem = [[UIBarButtonItem alloc] initWithTitle:NSLocalizedString(@"Dismiss", nil) style:UIBarButtonItemStylePlain target:self action:@selector(dismissClicked:)];
}
- (void)notifyDismissalOnce { if (!_notifiedDismiss) { _notifiedDismiss = YES; [self.delegate serverCertificateTrustViewControllerDidDismiss:self]; } }
- (void)dismissClicked:(id)sender { [self dismissViewControllerAnimated:YES completion:^{ [self notifyDismissalOnce]; }]; }
- (void)presentationControllerDidDismiss:(UIPresentationController *)pc { [self notifyDismissalOnce]; }
@end
