#import "MUInterface.h"
#import "MUCertificateCreationView.h"
#import "MUCertificateCreationProgressView.h"
#import "MUCertificateController.h"
#import "MLClient.h"

@implementation MUCertificateCreationView {
    NSString *_fullName, *_emailAddress; UITableViewCell *_nameCell, *_emailCell, *_activeCell; UITextField *_nameField, *_emailField;
}
+ (void)configureTableViewConstraintWithCell:(UITableViewCell *)cell andTextField:(UITextField *)field { MUConfigureFormCell(cell, cell.textLabel.text, field); }
- (id)init {
    if ((self = [super initWithStyle:UITableViewStyleInsetGrouped])) {
        _nameCell = MUMakeFormFieldCell(@"MUFavouriteServerDescription", UITableViewCellStyleValue1, NSLocalizedString(@"Name", nil), NSLocalizedString(@"Mumble User", nil), _fullName, UIReturnKeyNext, &_nameField, self, @selector(textFieldBeganEditing:), nil, @selector(textFieldDidChange:), @selector(textFieldDidEndOnExit:));
        _nameField.autocapitalizationType = UITextAutocapitalizationTypeWords;
        _emailCell = MUMakeFormFieldCell(@"MUFavouriteServerDescription", UITableViewCellStyleValue1, NSLocalizedString(@"Email", nil), NSLocalizedString(@"Optional", nil), _emailAddress, UIReturnKeyDefault, &_emailField, self, @selector(textFieldBeganEditing:), nil, @selector(textFieldDidChange:), @selector(textFieldDidEndOnExit:));
        _emailField.autocapitalizationType = UITextAutocapitalizationTypeNone; _emailField.textContentType = UITextContentTypeEmailAddress; _emailField.keyboardType = UIKeyboardTypeEmailAddress;
    }
    return self;
}
- (void)viewWillAppear:(BOOL)animated {
    [super viewWillAppear:animated];
    MUConfigureDetailTable(self, NSLocalizedString(@"New Certificate", @"Title of MUCertificateCreationView (shown when creating a self-signed certificate)"));
    self.navigationItem.leftBarButtonItem = [[UIBarButtonItem alloc] initWithTitle:NSLocalizedString(@"Cancel", nil) style:UIBarButtonItemStylePlain target:self action:@selector(cancelClicked:)];
    self.navigationItem.rightBarButtonItem = [[UIBarButtonItem alloc] initWithTitle:NSLocalizedString(@"Create", @"'Create' text for certificate creation") style:UIBarButtonItemStyleDone target:self action:@selector(createClicked:)];
}
- (NSInteger)numberOfSectionsInTableView:(UITableView *)tv { return 1; }
- (NSInteger)tableView:(UITableView *)tv numberOfRowsInSection:(NSInteger)s { return 2; }
- (UITableViewCell *)tableView:(UITableView *)tv cellForRowAtIndexPath:(NSIndexPath *)ip { NSParameterAssert(ip.row < 2); return ip.row == 0 ? _nameCell : _emailCell; }
- (void)textFieldBeganEditing:(UITextField *)s { _activeCell = s == _nameField ? _nameCell : s == _emailField ? _emailCell : _activeCell; }
- (void)textFieldDidChange:(UITextField *)s { if (s == _nameField) _fullName = [s.text copy]; else if (s == _emailField) _emailAddress = [s.text copy]; }
- (void)textFieldDidEndOnExit:(UITextField *)s {
    if (s == _nameField) { [_emailField becomeFirstResponder]; _activeCell = _emailCell; } else if (s == _emailField) { [_emailField resignFirstResponder]; _activeCell = nil; }
    NSIndexPath *idx = _activeCell ? [self.tableView indexPathForCell:_activeCell] : nil; if (idx) [self.tableView scrollToRowAtIndexPath:idx atScrollPosition:UITableViewScrollPositionBottom animated:YES];
}
- (void)cancelClicked:(id)sender { [self.navigationController dismissViewControllerAnimated:YES completion:nil]; }
- (void)createClicked:(id)sender {
    NSString *name = _fullName.length ? _fullName : @"Mumble User", *email = _emailAddress.length ? _emailAddress : nil;
    [self.navigationController pushViewController:[[MUCertificateCreationProgressView alloc] initWithName:name email:email] animated:YES];
    dispatch_async(dispatch_get_global_queue(QOS_CLASS_USER_INITIATED, 0), ^{
        BOOL saved = NO; NSString *title = nil, *msg = nil, *pw = NSUUID.UUID.UUIDString;
        NSData *p12 = [[MLCertificate selfSignedCertificateWithName:name email:email] exportPKCS12WithPassword:pw];
        if (!p12) { title = NSLocalizedString(@"Unable to generate certificate", @"Certificate generation error title"); msg = NSLocalizedString(@"Mumble was unable to generate a certificate for your identity.", @"Certificate generation error body text"); }
        else {
            OSStatus err = noErr; NSData *ref = nil;
            if ([MUCertificateController importIdentityFromPKCS12Data:p12 password:pw persistentRef:&ref status:&err]) saved = YES;
            else if (err == errSecDecode || err == errSecAuthFailed) { title = NSLocalizedString(@"Import Error", nil); msg = NSLocalizedString(@"Mumble was unable to import the generated certificate.", @"Generic certificate import error message body."); }
            else if (err == errSecDuplicateItem || (err == noErr && !ref)) { title = NSLocalizedString(@"Unable to add identity", @"Error title shown when adding a certificate fails because of a subject name clash."); msg = NSLocalizedString(@"A certificate with the same name already exist.", @"Error body when adding a certificate fails because of a subject name clash."); }
            else { title = NSLocalizedString(@"Unable to add identity", nil); msg = CFBridgingRelease(SecCopyErrorMessageString(err, NULL)) ?: NSLocalizedString(@"Mumble was unable to save the certificate.", nil); }
        }
        dispatch_async(dispatch_get_main_queue(), ^{
            if (saved) [MUCertificateController notifyCertificatesChanged];
            dispatch_block_t done = ^{
                if (saved) [self.navigationController dismissViewControllerAnimated:YES completion:nil];
                else if (self.navigationController.presentingViewController) { [self.navigationController popToViewController:self animated:NO]; MUShowSimpleAlert(self, title ?: NSLocalizedString(@"Import Error", nil), msg ?: NSLocalizedString(@"Mumble was unable to save the certificate.", nil)); }
            };
            id<UIViewControllerTransitionCoordinator> tr = self.navigationController.transitionCoordinator;
            if (tr) [tr animateAlongsideTransition:nil completion:^(id<UIViewControllerTransitionCoordinatorContext> c) { dispatch_async(dispatch_get_main_queue(), done); }]; else done();
        });
    });
}
@end
