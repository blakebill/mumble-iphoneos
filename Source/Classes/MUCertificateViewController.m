#import "MUInterface.h"
@import UniformTypeIdentifiers;
#import "MUCertificateViewController.h"
#import "MUCertificateController.h"
#import "MUCertificateChainBuilder.h"
#import "MLClient.h"

enum { CertSecSubject, CertSecIssuer, CertSecSHA1, CertSecSHA256, CertSecTotal };
static NSDateFormatter *MUCertISODateFmt(void) { static NSDateFormatter *f; static dispatch_once_t o; dispatch_once(&o, ^{ f = [NSDateFormatter new]; f.dateFormat = @"yyyy-MM-dd"; }); return f; }
static void MUAddField(NSMutableArray *a, NSString *k, NSString *v) { if (v) [a addObject:@[k, v]]; }

@interface MUCertificateViewController () <UIDocumentPickerDelegate> {
    NSURL *_exportDirectoryURL; NSInteger _curIdx; NSData *_persistentRef;
    NSArray *_certificates, *_subjectItems, *_issuerItems; NSString *_certTitle;
    UIBarButtonItem *_previousCertificateButton, *_nextCertificateButton; BOOL _allowExportAndDelete;
}
@end

@implementation MUCertificateViewController
- (id)initWithPersistentRef:(NSData *)persistentRef {
    if ((self = [super initWithStyle:UITableViewStyleInsetGrouped])) {
        NSArray *chains = [MUCertificateChainBuilder buildChainFromPersistentRef:persistentRef];
        NSMutableArray *certs = [NSMutableArray arrayWithCapacity:chains.count];
        MLCertificate *leaf = [MUCertificateController certificateWithPersistentRef:persistentRef]; if (leaf) [certs addObject:leaf];
        for (NSUInteger i = 1; i < chains.count; i++) {
            MLCertificate *ex = [MLCertificate certificateWithCertificate:CFBridgingRelease(SecCertificateCopyData((__bridge SecCertificateRef)chains[i])) privateKey:nil];
            if (ex) [certs addObject:ex];
        }
        _certificates = certs; _allowExportAndDelete = YES; _persistentRef = persistentRef;
    }
    return self;
}
- (id)initWithCertificate:(MLCertificate *)cert { return [self initWithCertificates:cert ? @[cert] : @[]]; }
- (id)initWithCertificates:(NSArray *)cert { if ((self = [super initWithStyle:UITableViewStyleInsetGrouped])) _certificates = cert ? [cert copy] : @[]; return self; }
- (void)dealloc { [self clearTemporaryExport]; }
- (void)viewDidLoad { [super viewDidLoad]; MUConfigureDetailTable(self, _certTitle); self.tableView.estimatedRowHeight = 44; }
- (void)viewWillAppear:(BOOL)animated {
    [super viewWillAppear:animated];
    if (!_previousCertificateButton) {
        _previousCertificateButton = [[UIBarButtonItem alloc] initWithImage:[UIImage systemImageNamed:@"chevron.up"] style:UIBarButtonItemStylePlain target:self action:@selector(previousCertificate:)];
        _nextCertificateButton = [[UIBarButtonItem alloc] initWithImage:[UIImage systemImageNamed:@"chevron.down"] style:UIBarButtonItemStylePlain target:self action:@selector(nextCertificate:)];
        _previousCertificateButton.accessibilityLabel = NSLocalizedString(@"Previous Certificate", nil); _nextCertificateButton.accessibilityLabel = NSLocalizedString(@"Next Certificate", nil);
    }
    self.tableView.backgroundView = nil; self.tableView.separatorStyle = UITableViewCellSeparatorStyleSingleLine;
    NSMutableArray *btns = [NSMutableArray array];
    if (_certificates.count > 1) [btns addObjectsFromArray:@[_nextCertificateButton, _previousCertificateButton]];
    if (_certificates.count > 0 && _allowExportAndDelete) [btns addObject:[[UIBarButtonItem alloc] initWithBarButtonSystemItem:UIBarButtonSystemItemAction target:self action:@selector(actionClicked:)]];
    self.navigationItem.rightBarButtonItems = btns; [self updateCertificateDisplay];
}
- (void)showDataForCertificate:(MLCertificate *)cert {
    NSMutableArray *sub = [NSMutableArray array], *iss = [NSMutableArray array];
    NSString *cn = NSLocalizedString(@"Common Name", @"Common Name (CN) of an X.509 certificate"), *org = NSLocalizedString(@"Organization", @"Organization (O) of an X.509 certificate"), *scn = [cert subjectItem:MLCertificateItemCommonName];
    _certTitle = [scn ?: NSLocalizedString(@"Unknown Certificate", @"Title shown when viewing a certificate without a Subject Common Name (CN)") copy];
    NSDateFormatter *fmt = MUCertISODateFmt();
    MUAddField(sub, cn, scn); MUAddField(sub, org, [cert subjectItem:MLCertificateItemOrganization]);
    MUAddField(sub, NSLocalizedString(@"Not Before", @"Not Before date (validity period) of an X.509 certificate"), cert.notBefore ? [fmt stringFromDate:cert.notBefore] : nil);
    MUAddField(sub, NSLocalizedString(@"Not After", @"Not After date (validity period) of an X.509 certificate"), cert.notAfter ? [fmt stringFromDate:cert.notAfter] : nil);
    MUAddField(sub, NSLocalizedString(@"Email", @"Email address of an X.509 certificate"), cert.emailAddress);
    MUAddField(iss, cn, [cert issuerItem:MLCertificateItemCommonName]); MUAddField(iss, org, [cert issuerItem:MLCertificateItemOrganization]);
    _subjectItems = sub; _issuerItems = iss; [self.tableView reloadData];
}
- (void)updateCertificateDisplay {
    if (!_certificates.count) {
        _subjectItems = _issuerItems = @[]; self.navigationItem.title = NSLocalizedString(@"Unknown Certificate", nil);
        _previousCertificateButton.enabled = _nextCertificateButton.enabled = NO; [self.tableView reloadData]; return;
    }
    if (_curIdx < 0 || (NSUInteger)_curIdx >= _certificates.count) _curIdx = 0;
    [self showDataForCertificate:_certificates[(NSUInteger)_curIdx]];
    self.navigationItem.title = [NSString stringWithFormat:NSLocalizedString(@"%i of %i", @"Title for viewing a certificate chain (1 of 2, etc.)"), (int)(_curIdx + 1), (int)_certificates.count];
    _previousCertificateButton.enabled = _curIdx > 0; _nextCertificateButton.enabled = (NSUInteger)(_curIdx + 1) < _certificates.count;
}
- (NSInteger)numberOfSectionsInTableView:(UITableView *)tv { return CertSecTotal; }
- (NSInteger)tableView:(UITableView *)tv numberOfRowsInSection:(NSInteger)s { return s == CertSecSubject ? _subjectItems.count : s == CertSecIssuer ? _issuerItems.count : (s == CertSecSHA1 || s == CertSecSHA256) ? 1 : 0; }
- (NSString *)tableView:(UITableView *)tv titleForHeaderInSection:(NSInteger)s {
    NSArray *h = @[NSLocalizedString(@"Subject", @"Subject of an X.509 certificate"), NSLocalizedString(@"Issuer", @"Issuer of an X.509 certificate"), NSLocalizedString(@"SHA1 Fingerprint", @"SHA1 fingerprint of an X.509 certificate"), NSLocalizedString(@"SHA256 Fingerprint", @"SHA256 fingerprint of an X.509 certificate")];
    return (s >= 0 && s < (NSInteger)h.count) ? h[s] : nil;
}
- (UITableViewCell *)tableView:(UITableView *)tv cellForRowAtIndexPath:(NSIndexPath *)ip {
    UITableViewCell *cell = MUDequeueStandardCell(tv, @"CertificateViewCell", UITableViewCellStyleValue1);
    cell.selectionStyle = UITableViewCellSelectionStyleNone; cell.detailTextLabel.adjustsFontSizeToFitWidth = NO;
    cell.textLabel.text = nil; cell.textLabel.textColor = UIColor.labelColor; cell.backgroundColor = UIColor.secondarySystemGroupedBackgroundColor;
    MLCertificate *c = (_curIdx >= 0 && (NSUInteger)_curIdx < _certificates.count) ? _certificates[(NSUInteger)_curIdx] : nil;
    if (ip.section == CertSecSHA1 || ip.section == CertSecSHA256) {
        BOOL s256 = ip.section == CertSecSHA256; NSString *hex = [c hexDigestOfKind:s256 ? @"sha256" : @"sha1"];
        if (ip.row == 0 && hex.length == (s256 ? 64 : 40)) {
            cell.textLabel.text = hex; cell.textLabel.lineBreakMode = NSLineBreakByWordWrapping; cell.selectionStyle = UITableViewCellSelectionStyleDefault;
            cell.textLabel.font = [[UIFontMetrics metricsForTextStyle:UIFontTextStyleBody] scaledFontForFont:[UIFont monospacedSystemFontOfSize:15 weight:UIFontWeightRegular]];
        }
    } else {
        NSArray *item = (ip.section == CertSecSubject ? _subjectItems : _issuerItems)[ip.row];
        cell.textLabel.text = item[0]; cell.textLabel.font = [UIFont preferredFontForTextStyle:UIFontTextStyleHeadline]; cell.textLabel.lineBreakMode = NSLineBreakByTruncatingTail;
        cell.detailTextLabel.text = item[1]; cell.detailTextLabel.textColor = UIColor.secondaryLabelColor; cell.selectionStyle = UITableViewCellSelectionStyleDefault;
    }
    return cell;
}
- (void)copyCertificateFieldAtIndexPath:(NSIndexPath *)ip {
    if (_curIdx < 0 || (NSUInteger)_curIdx >= _certificates.count) return;
    MLCertificate *c = _certificates[(NSUInteger)_curIdx];
    NSString *s = ip.section == CertSecSubject ? _subjectItems[ip.row][1] : ip.section == CertSecIssuer ? _issuerItems[ip.row][1] : [c hexDigestOfKind:ip.section == CertSecSHA1 ? @"sha1" : @"sha256"];
    if (s) [UIPasteboard.generalPasteboard setValue:s forPasteboardType:UTTypeUTF8PlainText.identifier];
}
- (UIContextMenuConfiguration *)tableView:(UITableView *)tv contextMenuConfigurationForRowAtIndexPath:(NSIndexPath *)ip point:(CGPoint)pt {
    if (ip.section < CertSecSubject || ip.section > CertSecSHA256) return nil;
    return [UIContextMenuConfiguration configurationWithIdentifier:nil previewProvider:nil actionProvider:^UIMenu *(NSArray<UIMenuElement *> *s) {
        return [UIMenu menuWithChildren:@[MUMakeAction(NSLocalizedString(@"Copy", nil), nil, 0, UIMenuElementStateOff, ^{ [self copyCertificateFieldAtIndexPath:ip]; })]];
    }];
}
- (void)tableView:(UITableView *)tv didSelectRowAtIndexPath:(NSIndexPath *)ip { [tv deselectRowAtIndexPath:ip animated:NO]; }
- (void)previousCertificate:(id)sender { if (_curIdx > 0) { _curIdx--; [self updateCertificateDisplay]; } }
- (void)nextCertificate:(id)sender { if (_curIdx + 1 < (NSInteger)_certificates.count) { _curIdx++; [self updateCertificateDisplay]; } }

- (void)actionClicked:(id)sender {
    UIAlertController *sheet = [UIAlertController alertControllerWithTitle:nil message:nil preferredStyle:UIAlertControllerStyleActionSheet];
    MUConfigurePopoverForSender(sheet, self.view, sender);
    [sheet addAction:[UIAlertAction actionWithTitle:NSLocalizedString(@"Cancel", nil) style:UIAlertActionStyleCancel handler:nil]];
    [sheet addAction:[UIAlertAction actionWithTitle:NSLocalizedString(@"Delete", nil) style:UIAlertActionStyleDestructive handler:^(UIAlertAction *a) {
        MUShowConfirmAlert(self, NSLocalizedString(@"Delete Certificate Chain", @"Certificate deletion warning title"), NSLocalizedString(@"Are you sure you want to delete this certificate chain?\n\nIf you don't have a backup, this will permanently remove any rights associated with the certificate chain on any Mumble servers.", @"Certificate deletion warning message"), NSLocalizedString(@"Cancel", nil), NSLocalizedString(@"Delete", nil), UIAlertActionStyleDestructive, ^{
            if ([MUCertificateController deleteCertificateWithPersistentRef:self->_persistentRef] == errSecSuccess) [MUCertificateController notifyCertificatesChanged];
            [self.navigationController popViewControllerAnimated:YES];
        });
    }]];
    [sheet addAction:[UIAlertAction actionWithTitle:NSLocalizedString(@"Export to iTunes", @"iTunes export button text for certificate chain action sheet") style:UIAlertActionStyleDefault handler:^(UIAlertAction *a) {
        UIAlertController *alert = [UIAlertController alertControllerWithTitle:NSLocalizedString(@"Export Certificate Chain", @"Title for certificate export alert view (with username and password field)") message:nil preferredStyle:UIAlertControllerStyleAlert];
        [alert addAction:[UIAlertAction actionWithTitle:NSLocalizedString(@"Cancel", nil) style:UIAlertActionStyleCancel handler:nil]];
        __weak UIAlertController *wa = alert;
        [alert addAction:[UIAlertAction actionWithTitle:NSLocalizedString(@"Export", nil) style:UIAlertActionStyleDefault handler:^(UIAlertAction *x) {
            NSString *fail = NSLocalizedString(@"Export Failed", @"Title for UIAlertController when a certificate export fails");
            NSData *data = [MLCertificate exportCertificateChainAsPKCS12:self->_certificates withPassword:wa.textFields[1].text];
            if (!data) { MUShowSimpleAlert(self, fail, NSLocalizedString(@"Mumble was unable to export the certificate.", @"Error message shown for a failed export, cause unknown.")); return; }
            NSString *fn = wa.textFields.firstObject.text.lastPathComponent; if (!fn.length) fn = @"Certificate.pkcs12";
            if (!fn.pathExtension.length) fn = [fn stringByAppendingPathExtension:@"pkcs12"];
            [self clearTemporaryExport];
            NSURL *dir = [[NSURL fileURLWithPath:NSTemporaryDirectory() isDirectory:YES] URLByAppendingPathComponent:NSUUID.UUID.UUIDString isDirectory:YES];
            [NSFileManager.defaultManager createDirectoryAtURL:dir withIntermediateDirectories:YES attributes:@{NSFilePosixPermissions: @0700, NSFileProtectionKey: NSFileProtectionCompleteUnlessOpen} error:nil];
            NSString *path = [dir URLByAppendingPathComponent:fn].path; NSError *err = nil;
            if (![data writeToFile:path options:NSDataWritingAtomic | NSDataWritingFileProtectionCompleteUnlessOpen error:&err]) { MUShowSimpleAlert(self, fail, err.localizedDescription); return; }
            self->_exportDirectoryURL = dir;
            UIDocumentPickerViewController *p = [[UIDocumentPickerViewController alloc] initForExportingURLs:@[[NSURL fileURLWithPath:path]] asCopy:YES]; p.delegate = self;
            void (^show)(void) = ^{ [self presentViewController:p animated:YES completion:nil]; };
            if (self.presentedViewController) [self dismissViewControllerAnimated:YES completion:show]; else show();
        }]];
        [alert addTextFieldWithConfigurationHandler:^(UITextField *tf) { tf.placeholder = NSLocalizedString(@"Filename", @"Filename text field in certificate export alert view"); }];
        [alert addTextFieldWithConfigurationHandler:^(UITextField *tf) { tf.secureTextEntry = YES; tf.placeholder = NSLocalizedString(@"Password (for importing)", @"Password text field in certificate export alert view"); }];
        MUPresentTextFieldAlert(self, alert);
    }]];
    [self presentViewController:sheet animated:YES completion:nil];
}
- (void)clearTemporaryExport { if (_exportDirectoryURL) [NSFileManager.defaultManager removeItemAtURL:_exportDirectoryURL error:nil]; _exportDirectoryURL = nil; }
- (void)documentPickerWasCancelled:(UIDocumentPickerViewController *)c { [self clearTemporaryExport]; }
- (void)documentPicker:(UIDocumentPickerViewController *)c didPickDocumentsAtURLs:(NSArray<NSURL *> *)urls { [self clearTemporaryExport]; }
@end
