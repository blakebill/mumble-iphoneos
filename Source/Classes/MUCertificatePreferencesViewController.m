#import "MUInterface.h"
#import "MUCertificatePreferencesViewController.h"
#import "MUCertificateCell.h"
#import "MUCertificateCreationView.h"
#import "MUCertificateViewController.h"
#import "MUCertificateController.h"
#import "MUCertificateDiskImportViewController.h"
#import "MLClient.h"

static NSDateFormatter *MUCertMedDateFmt(void) { static NSDateFormatter *f; static dispatch_once_t o; dispatch_once(&o, ^{ f = [NSDateFormatter new]; f.dateStyle = NSDateFormatterMediumStyle; }); return f; }

@implementation MUCertificatePreferencesViewController { NSMutableArray *_certificateItems; NSUInteger _selectedIndex; BOOL _showAll; }
- (id)init {
    if ((self = [super initWithStyle:UITableViewStyleInsetGrouped])) {
        _showAll = [NSUserDefaults.standardUserDefaults boolForKey:@"CertificatesShowIntermediates"];
        [NSNotificationCenter.defaultCenter addObserver:self selector:@selector(certificatesChanged:) name:MUCertificatesDidChangeNotification object:nil];
    }
    return self;
}
- (void)dealloc { [NSNotificationCenter.defaultCenter removeObserver:self]; }
- (void)certificatesChanged:(NSNotification *)n { if (self.isViewLoaded) { [self fetchCertificates]; [self.tableView reloadData]; } }
- (void)viewWillAppear:(BOOL)animated {
    [super viewWillAppear:animated]; MUConfigureTable(self.tableView); self.navigationItem.title = NSLocalizedString(@"Certificates", nil);
    self.tableView.separatorStyle = UITableViewCellSeparatorStyleSingleLine; self.tableView.estimatedRowHeight = 100;
    [self fetchCertificates]; [self.tableView reloadData];
    __weak MUCertificatePreferencesViewController *ws = self;
    UIDeferredMenuElement *items = [UIDeferredMenuElement elementWithUncachedProvider:^(void (^done)(NSArray<UIMenuElement *> *)) { done([ws certificateMenuActions] ?: @[]); }];
    UIBarButtonItem *add = [[UIBarButtonItem alloc] initWithBarButtonSystemItem:UIBarButtonSystemItemAdd menu:[UIMenu menuWithChildren:@[items]]];
    add.accessibilityLabel = NSLocalizedString(@"Certificates", nil); self.navigationItem.rightBarButtonItem = add;
}
- (NSInteger)numberOfSectionsInTableView:(UITableView *)tv { return 1; }
- (NSInteger)tableView:(UITableView *)tv numberOfRowsInSection:(NSInteger)s { return _certificateItems.count; }
- (CGFloat)tableView:(UITableView *)tv heightForRowAtIndexPath:(NSIndexPath *)ip { return UITableViewAutomaticDimension; }
- (UITableViewCellEditingStyle)tableView:(UITableView *)tv editingStyleForRowAtIndexPath:(NSIndexPath *)ip { return UITableViewCellEditingStyleDelete; }
- (UITableViewCell *)tableView:(UITableView *)tv cellForRowAtIndexPath:(NSIndexPath *)ip {
    MUCertificateCell *cell = (MUCertificateCell *)[tv dequeueReusableCellWithIdentifier:@"CertificateCell"] ?: [MUCertificateCell certificateCell];
    NSDictionary *d = _certificateItems[ip.row]; MLCertificate *cert = d[@"cert"]; BOOL valid = [cert isValidOnDate:NSDate.date], isId = [d[@"isIdentity"] boolValue];
    NSString *exp = valid ? [NSString stringWithFormat:NSLocalizedString(@"Expires on %@", @"Certificate expiry explanation"), [MUCertMedDateFmt() stringFromDate:cert.notAfter]] : NSLocalizedString(@"Expired", @"Date is past the certificate's notAfter date");
    BOOL cur = [d[@"persistentRef"] isEqualToData:[NSUserDefaults.standardUserDefaults objectForKey:@"DefaultCertificate"]]; if (cur) _selectedIndex = ip.row;
    [cell configureWithSubject:cert.subjectName email:cert.emailAddress issuer:cert.issuerName expiry:exp isIntermediate:!isId isExpired:!valid isCurrent:cur];
    cell.selectionStyle = isId ? UITableViewCellSelectionStyleDefault : UITableViewCellSelectionStyleNone; cell.accessoryType = UITableViewCellAccessoryDetailButton; return cell;
}
- (void)tableView:(UITableView *)tv didSelectRowAtIndexPath:(NSIndexPath *)ip {
    NSDictionary *d = _certificateItems[ip.row]; if (![d[@"isIdentity"] boolValue]) return;
    [NSUserDefaults.standardUserDefaults setObject:d[@"persistentRef"] forKey:@"DefaultCertificate"];
    if (_selectedIndex < _certificateItems.count) [(MUCertificateCell *)[tv cellForRowAtIndexPath:[NSIndexPath indexPathForRow:_selectedIndex inSection:0]] setIsCurrentCertificate:NO];
    [(MUCertificateCell *)[tv cellForRowAtIndexPath:ip] setIsCurrentCertificate:YES]; _selectedIndex = ip.row; [tv deselectRowAtIndexPath:ip animated:YES];
}
- (void)tableView:(UITableView *)tv commitEditingStyle:(UITableViewCellEditingStyle)style forRowAtIndexPath:(NSIndexPath *)ip {
    if (style != UITableViewCellEditingStyleDelete || ip.row >= (NSInteger)_certificateItems.count || [MUCertificateController deleteCertificateWithPersistentRef:_certificateItems[ip.row][@"persistentRef"]] != noErr) return;
    [_certificateItems removeObjectAtIndex:ip.row]; [tv deleteRowsAtIndexPaths:@[ip] withRowAnimation:UITableViewRowAnimationRight];
    NSData *curRef = [NSUserDefaults.standardUserDefaults objectForKey:@"DefaultCertificate"]; _selectedIndex = NSNotFound;
    for (NSUInteger i = 0; i < _certificateItems.count; i++) {
        BOOL cur = curRef && [_certificateItems[i][@"persistentRef"] isEqualToData:curRef]; if (cur) _selectedIndex = i;
        MUCertificateCell *c = (MUCertificateCell *)[tv cellForRowAtIndexPath:[NSIndexPath indexPathForRow:(NSInteger)i inSection:0]];
        if ([c isKindOfClass:MUCertificateCell.class]) [c setIsCurrentCertificate:cur];
    }
}
- (void)tableView:(UITableView *)tv accessoryButtonTappedForRowWithIndexPath:(NSIndexPath *)ip { [self.navigationController pushViewController:[[MUCertificateViewController alloc] initWithPersistentRef:_certificateItems[ip.row][@"persistentRef"]] animated:YES]; }
- (NSArray<UIMenuElement *> *)certificateMenuActions {
    __weak MUCertificatePreferencesViewController *ws = self;
    return @[
        MUMakeAction(NSLocalizedString(@"Generate New Certificate", nil), @"person.crop.circle.badge.plus", 0, UIMenuElementStateOff, ^{ MUPresentFormSheet(ws, [MUCertificateCreationView new]); }),
        MUMakeAction(NSLocalizedString(@"Import From iTunes", nil), @"square.and.arrow.down", 0, UIMenuElementStateOff, ^{ MUPresentFormSheet(ws, [MUCertificateDiskImportViewController new]); }),
        MUMakeAction(_showAll ? NSLocalizedString(@"Show Identities Only", nil) : NSLocalizedString(@"Show All Certificates", nil), @"line.3.horizontal.decrease", 0, UIMenuElementStateOff, ^{
            MUCertificatePreferencesViewController *c = ws; if (!c) return;
            c->_showAll = !c->_showAll; [NSUserDefaults.standardUserDefaults setBool:c->_showAll forKey:@"CertificatesShowIntermediates"]; [c fetchCertificates]; [c.tableView reloadData];
        })
    ];
}
- (void)fetchCertificates {
    NSArray *refs = [MUCertificateController persistentRefsForIdentities];
    _certificateItems = [NSMutableArray arrayWithCapacity:refs.count]; _selectedIndex = NSNotFound;
    NSMutableSet<NSData *> *hashes = _showAll ? [NSMutableSet setWithCapacity:refs.count] : nil;
    for (NSData *ref in refs) {
        MLCertificate *c = [MUCertificateController certificateWithPersistentRef:ref]; if (!c) continue;
        [_certificateItems addObject:@{@"cert": c, @"persistentRef": ref, @"isIdentity": @YES}];
        if (hashes && c.digest) [hashes addObject:c.digest];
    }
    if (!_showAll) return;
    CFTypeRef raw = NULL; SecItemCopyMatching((__bridge CFDictionaryRef)@{(__bridge id)kSecClass: (__bridge id)kSecClassCertificate, (__bridge id)kSecReturnPersistentRef: @YES, (__bridge id)kSecMatchLimit: (__bridge id)kSecMatchLimitAll}, &raw);
    for (NSData *ref in (NSArray *)CFBridgingRelease(raw)) {
        SecCertificateRef sc = NULL;
        if (SecItemCopyMatching((__bridge CFDictionaryRef)@{(__bridge id)kSecValuePersistentRef: ref, (__bridge id)kSecReturnRef: @YES, (__bridge id)kSecMatchLimit: (__bridge id)kSecMatchLimitOne}, (CFTypeRef *)&sc) != noErr || !sc) continue;
        NSData *der = CFBridgingRelease(SecCertificateCopyData(sc)); CFRelease(sc);
        MLCertificate *c = [MLCertificate certificateWithCertificate:der privateKey:nil];
        if (c && (!c.digest || ![hashes containsObject:c.digest])) [_certificateItems addObject:@{@"cert": c, @"persistentRef": ref, @"isIdentity": @NO}];
    }
}
@end
