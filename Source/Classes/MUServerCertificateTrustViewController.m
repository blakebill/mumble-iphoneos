#import "MUInterface.h"
// Copyright 2009-2010 The 'Mumble for iOS' Developers. All rights reserved.
// Use of this source code is governed by a BSD-style
// license that can be found in the LICENSE file.

#import "MUServerCertificateTrustViewController.h"

@interface MUServerCertificateTrustViewController () {
    __weak id<MUServerCertificateTrustViewControllerProtocol> _delegate;
    BOOL _notifiedDismiss;
}
@end

@implementation MUServerCertificateTrustViewController

- (void) setDelegate:(id<MUServerCertificateTrustViewControllerProtocol>)delegate {
    _delegate = delegate;
}

- (id<MUServerCertificateTrustViewControllerProtocol>) delegate {
    return _delegate;
}

- (void) viewWillAppear:(BOOL)animated {
    [super viewWillAppear:animated];
    MUConfigureTable(self.tableView);
    self.navigationItem.largeTitleDisplayMode = UINavigationItemLargeTitleDisplayModeNever;
    self.navigationController.presentationController.delegate = self;

    UIBarButtonItem *dismissButton = [[UIBarButtonItem alloc] initWithTitle:NSLocalizedString(@"Dismiss", nil)
                                                                      style:UIBarButtonItemStylePlain
                                                                     target:self
                                                                     action:@selector(dismissClicked:)];
    self.navigationItem.leftBarButtonItem = dismissButton;
}

#pragma mark -
#pragma mark Actions

- (void)notifyDismissalOnce {
    if (_notifiedDismiss) return;
    _notifiedDismiss = YES;
    [_delegate serverCertificateTrustViewControllerDidDismiss:self];
}

- (void) dismissClicked:(id)sender {
    [self dismissViewControllerAnimated:YES completion:^{
        [self notifyDismissalOnce];
    }];
}

- (void)presentationControllerDidDismiss:(UIPresentationController *)presentationController {
    [self notifyDismissalOnce];
}

@end
