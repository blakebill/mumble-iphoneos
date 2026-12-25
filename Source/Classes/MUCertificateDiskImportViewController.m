#import <UniformTypeIdentifiers/UniformTypeIdentifiers.h>
#import "MUInterface.h"
#import "MUCertificateDiskImportViewController.h"
#import "MUCertificateController.h"
#import "MUImage.h"

@interface MUCertificateDiskImportViewController () <UIDocumentPickerDelegate> {
    NSMutableArray *_diskCertificates; NSMutableArray<NSURL *> *_certificateURLs;
    NSURL *_stagingDirectoryURL; NSIndexPath *_attemptIndexPath;
}
@end

@implementation MUCertificateDiskImportViewController
- (id)init {
    NSString *docs = NSSearchPathForDirectoriesInDomains(NSDocumentDirectory, NSUserDomainMask, YES).firstObject;
    NSMutableArray *names = [NSMutableArray array]; NSMutableArray<NSURL *> *urls = [NSMutableArray array];
    for (NSString *fn in (docs ? [NSFileManager.defaultManager contentsOfDirectoryAtPath:docs error:nil] : nil))
        if ([fn hasSuffix:@".pkcs12"] || [fn hasSuffix:@".p12"] || [fn hasSuffix:@".pfx"]) { [names addObject:fn]; [urls addObject:[NSURL fileURLWithPath:[docs stringByAppendingPathComponent:fn]]]; }
    if ((self = [super initWithStyle:names.count ? UITableViewStylePlain : UITableViewStyleInsetGrouped])) { _diskCertificates = names; _certificateURLs = urls; }
    return self;
}
- (void)dealloc { [self cleanupStagingDirectory]; }
- (NSURL *)ensureStagingDirectory {
    if (_stagingDirectoryURL) return _stagingDirectoryURL;
    NSURL *dir = [[NSURL fileURLWithPath:NSTemporaryDirectory() isDirectory:YES] URLByAppendingPathComponent:[NSString stringWithFormat:@"cert-import-%@", NSUUID.UUID.UUIDString] isDirectory:YES];
    if ([NSFileManager.defaultManager createDirectoryAtURL:dir withIntermediateDirectories:YES attributes:@{NSFilePosixPermissions: @0700, NSFileProtectionKey: NSFileProtectionCompleteUnlessOpen} error:nil]) _stagingDirectoryURL = dir;
    return _stagingDirectoryURL;
}
- (void)cleanupStagingDirectory {
    NSURL *st = _stagingDirectoryURL; if (!st) return;
    _stagingDirectoryURL = nil; NSString *pfx = st.standardizedURL.path;
    for (NSInteger i = (NSInteger)_certificateURLs.count - 1; i >= 0; --i)
        if ([_certificateURLs[i].standardizedURL.path hasPrefix:pfx]) { [_certificateURLs removeObjectAtIndex:(NSUInteger)i]; if ((NSUInteger)i < _diskCertificates.count) [_diskCertificates removeObjectAtIndex:(NSUInteger)i]; }
    [NSFileManager.defaultManager removeItemAtURL:st error:nil];
}
- (void)viewWillAppear:(BOOL)animated {
    [super viewWillAppear:animated]; MUConfigureTable(self.tableView); self.navigationItem.largeTitleDisplayMode = UINavigationItemLargeTitleDisplayModeNever;
    if (self.tableView.style == UITableViewStyleInsetGrouped) self.tableView.backgroundView = nil; else self.tableView.separatorStyle = UITableViewCellSeparatorStyleSingleLine;
    self.navigationItem.title = NSLocalizedString(@"Import Certificates", nil);
    self.navigationItem.leftBarButtonItem = [[UIBarButtonItem alloc] initWithBarButtonSystemItem:UIBarButtonSystemItemDone target:self action:@selector(doneClicked:)];
    [self updateDocumentActions];
}
- (void)updateDocumentActions {
    UIBarButtonItem *add = [[UIBarButtonItem alloc] initWithBarButtonSystemItem:UIBarButtonSystemItemAdd target:self action:@selector(importFromFiles:)];
    if (_diskCertificates.count) {
        self.navigationItem.rightBarButtonItems = @[add, [[UIBarButtonItem alloc] initWithBarButtonSystemItem:UIBarButtonSystemItemAction target:self action:@selector(actionClicked:)]];
        self.contentUnavailableConfiguration = nil;
    } else {
        self.navigationItem.rightBarButtonItems = @[add];
        UIContentUnavailableConfiguration *empty = [UIContentUnavailableConfiguration emptyConfiguration];
        empty.image = [UIImage systemImageNamed:@"doc.badge.plus"]; empty.text = NSLocalizedString(@"Import Certificates", nil);
        empty.secondaryText = NSLocalizedString(@"Choose a certificate file (.p12 or .pfx).", nil);
        __weak MUCertificateDiskImportViewController *ws = self;
        empty.buttonProperties.primaryAction = MUMakeAction(NSLocalizedString(@"Choose File", nil), nil, 0, UIMenuElementStateOff, ^{ [ws importFromFiles:nil]; });
        self.contentUnavailableConfiguration = empty;
    }
}
- (void)importFromFiles:(id)sender {
    UIDocumentPickerViewController *p = [[UIDocumentPickerViewController alloc] initForOpeningContentTypes:@[UTTypePKCS12] asCopy:YES];
    p.delegate = self; p.shouldShowFileExtensions = YES; [self presentViewController:p animated:YES completion:nil];
}
- (void)viewDidDisappear:(BOOL)animated { [super viewDidDisappear:animated]; if (self.isBeingDismissed || self.navigationController.isBeingDismissed) [self cleanupStagingDirectory]; }
- (void)documentPicker:(UIDocumentPickerViewController *)c didPickDocumentsAtURLs:(NSArray<NSURL *> *)urls {
    NSURL *src = urls.firstObject; if (!src) return;
    NSURL *dir = [self ensureStagingDirectory];
    if (!dir) { MUShowSimpleAlert(self, NSLocalizedString(@"Import Failed", nil), NSLocalizedString(@"Mumble was unable to import the certificate.", nil)); return; }
    BOOL scoped = [src startAccessingSecurityScopedResource];
    NSString *name = src.lastPathComponent.length ? src.lastPathComponent : @"Certificate.p12";
    NSURL *dst = [dir URLByAppendingPathComponent:[NSString stringWithFormat:@"%@-%@", NSUUID.UUID.UUIDString, name]];
    NSError *err = nil; BOOL ok = [NSFileManager.defaultManager copyItemAtURL:src toURL:dst error:&err];
    if (scoped) [src stopAccessingSecurityScopedResource];
    if (!ok) { MUShowSimpleAlert(self, NSLocalizedString(@"Import Failed", nil), err.localizedDescription); return; }
    [_diskCertificates addObject:name]; [_certificateURLs addObject:dst]; [self updateDocumentActions]; [self.tableView reloadData];
}
- (NSInteger)numberOfSectionsInTableView:(UITableView *)tv { return 1; }
- (NSInteger)tableView:(UITableView *)tv numberOfRowsInSection:(NSInteger)s { return _diskCertificates.count; }
- (CGFloat)tableView:(UITableView *)tv heightForRowAtIndexPath:(NSIndexPath *)ip { return UITableViewAutomaticDimension; }
- (UITableViewCell *)tableView:(UITableView *)tv cellForRowAtIndexPath:(NSIndexPath *)ip {
    UITableViewCell *cell = MUDequeueStandardCell(tv, @"DiskCertificateCell", UITableViewCellStyleDefault);
    cell.imageView.image = [MUImage symbolNamed:@"checkmark.seal" pointSize:24]; cell.textLabel.text = _diskCertificates[ip.row]; return cell;
}
- (void)tableView:(UITableView *)tv didSelectRowAtIndexPath:(NSIndexPath *)ip { _attemptIndexPath = ip; [self tryImportCertificateWithPassword:nil]; }

- (void)tryImportCertificateWithPassword:(NSString *)password {
    NSInteger row = _attemptIndexPath.row; if (!_attemptIndexPath || row < 0 || (NSUInteger)row >= _certificateURLs.count) return;
    NSURL *url = _certificateURLs[(NSUInteger)row];
    NSArray *chain = [MLCertificate certificatesWithPKCS12:[NSData dataWithContentsOfURL:url] password:password];
    if (!chain.count) { [self showPasswordDialog]; [self.tableView deselectRowAtIndexPath:_attemptIndexPath animated:YES]; return; }
    NSString *errTitle = NSLocalizedString(@"Import Error", nil), *xferPw = NSUUID.UUID.UUIDString;
    NSData *p12 = [chain[0] exportPKCS12WithPassword:xferPw];
    if (!p12) { MUShowSimpleAlert(self, errTitle, NSLocalizedString(@"Mumble was unable to export the specified certificate.", @"Error shown when when the conversion from PKCS12 to DER-encoded X.509 fails.")); [self.tableView deselectRowAtIndexPath:_attemptIndexPath animated:YES]; return; }
    for (NSUInteger i = 1; i < chain.count; i++) {
        SecCertificateRef sc = SecCertificateCreateWithData(NULL, (__bridge CFDataRef)[chain[i] certificate]);
        OSStatus ie = sc ? SecItemAdd((__bridge CFDictionaryRef)@{(__bridge id)kSecValueRef: (__bridge id)sc, (__bridge id)kSecAttrAccessible: (__bridge id)kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly}, NULL) : errSecDecode;
        if (!sc || (ie != noErr && ie != errSecDuplicateItem)) MUShowSimpleAlert(self, errTitle, NSLocalizedString(@"Mumble was unable to import one of the intermediate certificates in the certificate chain.", nil));
        if (sc) CFRelease(sc);
    }
    OSStatus err = noErr; NSData *ref = nil;
    if ([MUCertificateController importIdentityFromPKCS12Data:p12 password:xferPw persistentRef:&ref status:&err]) {
        [MUCertificateController notifyCertificatesChanged];
        NSError *rmErr = nil; if (![NSFileManager.defaultManager removeItemAtURL:url error:&rmErr]) MUShowSimpleAlert(self, errTitle, rmErr.localizedFailureReason);
        [self.tableView deselectRowAtIndexPath:_attemptIndexPath animated:YES];
        [_diskCertificates removeObjectAtIndex:(NSUInteger)row]; [_certificateURLs removeObjectAtIndex:(NSUInteger)row];
        [self.tableView deleteRowsAtIndexPaths:@[_attemptIndexPath] withRowAnimation:UITableViewRowAnimationFade]; [self updateDocumentActions]; return;
    }
    if (err == errSecAuthFailed) [self showPasswordDialog];
    else if (err == errSecDecode) MUShowSimpleAlert(self, errTitle, @"Unable to decode PKCS12 file");
    else if (err == errSecDuplicateItem || (err == noErr && !ref)) MUShowSimpleAlert(self, errTitle, NSLocalizedString(@"A certificate with the same name already exist.", @"Error body when adding a certificate fails because of a subject name clash."));
    else MUShowSimpleAlert(self, errTitle, err != noErr ? [NSString stringWithFormat:NSLocalizedString(@"Mumble was unable to import the certificate.\nError Code: %li", @"Generic import error (with error code) for iTunes Import."), (long)err] : NSLocalizedString(@"Mumble was unable to import the certificate.", @"Generic import error for iTunes Import."));
    [self.tableView deselectRowAtIndexPath:_attemptIndexPath animated:YES];
}
- (void)showPasswordDialog {
    UIAlertController *a = [UIAlertController alertControllerWithTitle:NSLocalizedString(@"Enter Password", @"Title for certificate import password unlock UIAlertController.") message:NSLocalizedString(@"The certificate is protected by a password. Please enter it below:", @"Body text for certificate import password unlock UIAlertController.") preferredStyle:UIAlertControllerStyleAlert];
    __weak UIAlertController *wa = a;
    [a addTextFieldWithConfigurationHandler:^(UITextField *tf) { tf.secureTextEntry = YES; }];
    [a addAction:[UIAlertAction actionWithTitle:NSLocalizedString(@"Cancel", nil) style:UIAlertActionStyleCancel handler:nil]];
    [a addAction:[UIAlertAction actionWithTitle:NSLocalizedString(@"OK", nil) style:UIAlertActionStyleDefault handler:^(UIAlertAction *x) { [self tryImportCertificateWithPassword:wa.textFields.firstObject.text]; }]];
    MUPresentTextFieldAlert(self, a);
}
- (void)removeAllDiskCertificates {
    for (NSInteger i = (NSInteger)_certificateURLs.count - 1; i >= 0; --i) {
        NSError *err = nil; NSURL *url = _certificateURLs[(NSUInteger)i]; NSString *fn = (NSUInteger)i < _diskCertificates.count ? _diskCertificates[(NSUInteger)i] : url.lastPathComponent;
        if (![NSFileManager.defaultManager removeItemAtURL:url error:&err] && err && err.code != NSFileNoSuchFileError)
            MUShowSimpleAlert(self, NSLocalizedString(@"Unable to remove file", @"Certificate import file removal error title."), [NSString stringWithFormat:NSLocalizedString(@"File '%@' could not be deleted: %@", @"Certificate import file removal error body."), fn, err.localizedDescription]);
        else { [_certificateURLs removeObjectAtIndex:(NSUInteger)i]; if ((NSUInteger)i < _diskCertificates.count) [_diskCertificates removeObjectAtIndex:(NSUInteger)i]; }
    }
    [self updateDocumentActions]; [self.tableView reloadData];
}
- (void)doneClicked:(id)sender { [self cleanupStagingDirectory]; [self dismissViewControllerAnimated:YES completion:nil]; }
- (void)showRemoveAlert {
    MUShowConfirmAlert(self, NSLocalizedString(@"Remove Importable Certificates", @"Title for remove all importable certificates UIAlertController."), NSLocalizedString(@"Are you sure you want to delete all importable certificates?\n\nCertificates already imported into Mumble will not be touched.", @"Body for remove all importable certificates UIAlertController"), NSLocalizedString(@"No", nil), NSLocalizedString(@"Yes", nil), UIAlertActionStyleDefault, ^{ [self removeAllDiskCertificates]; });
}
- (void)actionClicked:(id)sender {
    UIAlertController *sheet = [UIAlertController alertControllerWithTitle:NSLocalizedString(@"Import Actions", @"Title for action sheet for iTunes Import.") message:nil preferredStyle:UIAlertControllerStyleActionSheet];
    MUConfigurePopoverForSender(sheet, self.view, sender);
    [sheet addAction:[UIAlertAction actionWithTitle:NSLocalizedString(@"Cancel", nil) style:UIAlertActionStyleCancel handler:nil]];
    [sheet addAction:[UIAlertAction actionWithTitle:NSLocalizedString(@"Remove All", @"Remove all importable certificates action.") style:UIAlertActionStyleDestructive handler:^(UIAlertAction *a) { [self showRemoveAlert]; }]];
    [self presentViewController:sheet animated:YES completion:nil];
}
@end
