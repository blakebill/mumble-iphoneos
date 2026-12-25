#import "MUOnboardingViewController.h"
#import "MUApplicationDelegate.h"
#import "MUCertificateController.h"
#import "MUCertificateCreationView.h"
#import "MUCertificateDiskImportViewController.h"
#import "MUInterface.h"

NSString *const MUInitialSetupStartedKey = @"InitialSetupStarted", *const MUInitialSetupCompletedKey = @"InitialSetupCompleted";
static void MUPinCenteredWidth(UIView *v, id target, CGFloat maxW) {
    v.translatesAutoresizingMaskIntoConstraints = NO;
    NSLayoutConstraint *pw = [v.widthAnchor constraintEqualToAnchor:[target widthAnchor] constant:-48]; pw.priority = UILayoutPriorityDefaultHigh;
    [NSLayoutConstraint activateConstraints:@[[v.leadingAnchor constraintGreaterThanOrEqualToAnchor:[target leadingAnchor] constant:24], [v.trailingAnchor constraintLessThanOrEqualToAnchor:[target trailingAnchor] constant:-24], [v.centerXAnchor constraintEqualToAnchor:[target centerXAnchor]], [v.widthAnchor constraintLessThanOrEqualToConstant:maxW], pw]];
}

@interface MUOnboardingViewController () {
    NSUInteger _step;
    void (^_completion)(void);
    UIStackView *_headerStack, *_footerStack;
    UILabel *_certificateStatus, *_headingLabel;
    UIButton *_continueButton;
    BOOL _finished;
    UIImageView *_symbolView;
    NSLayoutConstraint *_symbolHeight, *_headerTop, *_headerBottom, *_tableBottom;
    UIView *_headerContainer;
}
@property(nonatomic, strong, readwrite) UITableView *tableView;
@end

@implementation MUOnboardingViewController
+ (BOOL)shouldPresentForDefaults:(NSUserDefaults *)d hasExistingInstallation:(BOOL)existing {
    if ([d boolForKey:MUInitialSetupCompletedKey]) return NO;
    if (existing && ![d boolForKey:MUInitialSetupStartedKey]) { [d setBool:YES forKey:MUInitialSetupCompletedKey]; return NO; }
    [d setBool:YES forKey:MUInitialSetupStartedKey]; return YES;
}
- (instancetype)initWithCompletion:(void (^)(void))completion { return [self initWithStep:0 completion:completion]; }
- (instancetype)initWithStep:(NSUInteger)step completion:(void (^)(void))completion {
    if ((self = [super initWithNibName:nil bundle:nil])) {
        _step = step; _completion = [completion copy];
        [NSNotificationCenter.defaultCenter addObserver:self selector:@selector(certificatesChanged:) name:MUCertificatesDidChangeNotification object:nil];
    }
    return self;
}
- (void)dealloc { [NSNotificationCenter.defaultCenter removeObserver:self]; }
- (UILabel *)labelWithText:(NSString *)t style:(UIFontTextStyle)st color:(UIColor *)c {
    UILabel *l = MUMakeLabel(0, NSTextAlignmentCenter, c ?: UIColor.labelColor, NO);
    l.text = t; l.font = [UIFont preferredFontForTextStyle:st]; l.adjustsFontForContentSizeCategory = YES; return l;
}

- (void)viewDidLoad {
    [super viewDidLoad]; self.view.backgroundColor = UIColor.systemGroupedBackgroundColor;
    self.tableView = [[UITableView alloc] initWithFrame:CGRectZero style:UITableViewStyleInsetGrouped];
    self.tableView.dataSource = self; self.tableView.delegate = self; self.tableView.translatesAutoresizingMaskIntoConstraints = NO;
    [self.view addSubview:self.tableView]; MUConfigureTable(self.tableView);
    self.navigationItem.largeTitleDisplayMode = UINavigationItemLargeTitleDisplayModeNever;
    self.navigationItem.backButtonDisplayMode = UINavigationItemBackButtonDisplayModeMinimal;
    self.title = @[NSLocalizedString(@"Welcome", nil), NSLocalizedString(@"Transmission", nil), NSLocalizedString(@"Certificate", nil)][_step];
    _symbolView = [[UIImageView alloc] initWithImage:[UIImage systemImageNamed:@[@"waveform", @"mic.fill", @"person.crop.circle.badge.checkmark"][_step]]];
    _symbolView.contentMode = UIViewContentModeScaleAspectFit; _symbolView.tintColor = UIColor.tintColor; _symbolView.isAccessibilityElement = NO;
    _symbolHeight = [_symbolView.heightAnchor constraintEqualToConstant:64]; _symbolHeight.priority = UILayoutPriorityRequired - 1; _symbolHeight.active = YES;
    _headingLabel = [self labelWithText:@[NSLocalizedString(@"Welcome to Mumble", nil), NSLocalizedString(@"Choose how to speak", nil), NSLocalizedString(@"Your certificate", nil)][_step] style:UIFontTextStyleTitle1 color:nil];
    _headingLabel.font = [UIFont fontWithDescriptor:[_headingLabel.font.fontDescriptor fontDescriptorWithSymbolicTraits:UIFontDescriptorTraitBold] size:0];
    UILabel *body = [self labelWithText:@[NSLocalizedString(@"Set up your voice and identity in a few simple steps.", nil), NSLocalizedString(@"You can change this later in Settings or the server menu.", nil), NSLocalizedString(@"A certificate identifies you to servers. Generate a new one or import your existing identity.", nil)][_step] style:UIFontTextStyleBody color:UIColor.secondaryLabelColor];
    _headerStack = [[UIStackView alloc] initWithArrangedSubviews:@[_symbolView, _headingLabel, body]];
    _headerStack.axis = UILayoutConstraintAxisVertical; _headerStack.spacing = 16; [self installStack:_headerStack asHeader:YES];
    UIPageControl *pages = [UIPageControl new]; pages.numberOfPages = 3; pages.currentPage = _step; pages.userInteractionEnabled = NO;
    pages.currentPageIndicatorTintColor = UIColor.labelColor; pages.pageIndicatorTintColor = UIColor.tertiaryLabelColor; pages.accessibilityLabel = NSLocalizedString(@"Setup progress", nil);
    _continueButton = [UIButton buttonWithType:UIButtonTypeSystem];
    UIButtonConfiguration *cfg = MUMakeCapsuleButtonConfig(YES, UIColor.systemBlueColor, UIColor.whiteColor, nil, 0, UIImageSymbolWeightRegular, NSDirectionalEdgeInsetsMake(16, 24, 16, 24));
    cfg.title = _step == 2 ? NSLocalizedString(@"Finish", nil) : NSLocalizedString(@"Continue", nil);
    _continueButton.configuration = cfg; [_continueButton.heightAnchor constraintGreaterThanOrEqualToConstant:50].active = YES;
    [_continueButton addTarget:self action:@selector(continueClicked:) forControlEvents:UIControlEventTouchUpInside];
    if (_step == 2) {
        _certificateStatus = [self labelWithText:nil style:UIFontTextStyleSubheadline color:nil];
        UIStackView *st = [[UIStackView alloc] initWithArrangedSubviews:@[_certificateStatus]]; st.axis = UILayoutConstraintAxisVertical; [self installStack:st asHeader:NO];
    }
    _footerStack = [[UIStackView alloc] initWithArrangedSubviews:@[_continueButton, pages]];
    _footerStack.axis = UILayoutConstraintAxisVertical; _footerStack.spacing = 12; [self.view addSubview:_footerStack];
    UILayoutGuide *safe = self.view.safeAreaLayoutGuide; MUPinCenteredWidth(_footerStack, safe, 560);
    _tableBottom = [self.tableView.bottomAnchor constraintEqualToAnchor:_footerStack.topAnchor constant:-12];
    [NSLayoutConstraint activateConstraints:@[[self.tableView.leadingAnchor constraintEqualToAnchor:safe.leadingAnchor], [self.tableView.trailingAnchor constraintEqualToAnchor:safe.trailingAnchor], [self.tableView.topAnchor constraintEqualToAnchor:safe.topAnchor], _tableBottom, [_footerStack.bottomAnchor constraintEqualToAnchor:safe.bottomAnchor constant:-8]]];
#if __IPHONE_OS_VERSION_MAX_ALLOWED >= 260000
    if (@available(iOS 26.0, *)) {
        UIScrollEdgeElementContainerInteraction *edge = [UIScrollEdgeElementContainerInteraction new]; edge.scrollView = self.tableView; edge.edge = UIRectEdgeBottom;
        [_footerStack addInteraction:edge]; self.tableView.bottomEdgeEffect.style = UIScrollEdgeEffectStyle.softStyle;
    }
#endif
    [self updateCertificateStatus];
    [self registerForTraitChanges:@[UITraitVerticalSizeClass.class, UITraitPreferredContentSizeCategory.class] withHandler:^(__kindof MUOnboardingViewController *c, UITraitCollection *p) { [c.view setNeedsLayout]; }];
}
- (void)sizeBox:(UIView *)box width:(CGFloat)w assign:(BOOL)assign header:(BOOL)hdr {
    CGRect f = CGRectMake(0, 0, w, ceil([box systemLayoutSizeFittingSize:CGSizeMake(w, UILayoutFittingCompressedSize.height) withHorizontalFittingPriority:UILayoutPriorityRequired verticalFittingPriority:UILayoutPriorityFittingSizeLevel].height));
    if (!assign && CGSizeEqualToSize(box.frame.size, f.size)) return;
    box.frame = f; if (hdr) self.tableView.tableHeaderView = box; else self.tableView.tableFooterView = box;
}
- (void)installStack:(UIStackView *)stack asHeader:(BOOL)header {
    UIView *box = [UIView new]; [box addSubview:stack]; MUPinCenteredWidth(stack, box, 600);
    NSLayoutConstraint *top = [stack.topAnchor constraintEqualToAnchor:box.topAnchor constant:header ? 32 : 20], *bot = [stack.bottomAnchor constraintEqualToAnchor:box.bottomAnchor constant:-24];
    if (header) { _headerTop = top; _headerBottom = bot; _headerContainer = box; }
    [NSLayoutConstraint activateConstraints:@[top, bot]]; [self sizeBox:box width:MAX(1, self.view.bounds.size.width) assign:YES header:header];
}
- (void)viewDidLayoutSubviews {
    [super viewDidLayoutSubviews];
    BOOL compact = self.traitCollection.verticalSizeClass == UIUserInterfaceSizeClassCompact;
    UIView *hdr = compact && _step != 0 ? nil : _headerContainer;
    if (self.tableView.tableHeaderView != hdr) self.tableView.tableHeaderView = hdr;
    _footerStack.spacing = compact ? 4 : 12; _symbolView.hidden = compact && _step != 0; _symbolHeight.constant = compact ? 32 : 64;
    _headerStack.spacing = compact ? 8 : 16; _headerTop.constant = compact ? 12 : 32; _headerBottom.constant = compact ? -12 : -24;
    UIFont *hf = [UIFont preferredFontForTextStyle:compact ? UIFontTextStyleTitle2 : UIFontTextStyleTitle1 compatibleWithTraitCollection:self.traitCollection];
    _headingLabel.font = [UIFont fontWithDescriptor:[hf.fontDescriptor fontDescriptorWithSymbolicTraits:UIFontDescriptorTraitBold] size:0];
    CGFloat w = self.tableView.bounds.size.width;
    if (w > 0) { if (self.tableView.tableHeaderView) [self sizeBox:self.tableView.tableHeaderView width:w assign:NO header:YES]; if (self.tableView.tableFooterView) [self sizeBox:self.tableView.tableFooterView width:w assign:NO header:NO]; }
    if (self.tableView.contentInset.bottom != 0) { UIEdgeInsets ins = self.tableView.contentInset; ins.bottom = 0; self.tableView.contentInset = ins; self.tableView.verticalScrollIndicatorInsets = UIEdgeInsetsZero; }
}
- (void)viewWillAppear:(BOOL)animated { [super viewWillAppear:animated]; [self.tableView reloadData]; [self updateCertificateStatus]; }
- (NSInteger)tableView:(UITableView *)tv numberOfRowsInSection:(NSInteger)s { return _step == 1 ? 3 : _step == 2 ? 2 : 0; }
- (UITableViewCell *)tableView:(UITableView *)tv cellForRowAtIndexPath:(NSIndexPath *)ip {
    UITableViewCell *cell = [[UITableViewCell alloc] initWithStyle:UITableViewCellStyleSubtitle reuseIdentifier:nil];
    UIListContentConfiguration *c = [UIListContentConfiguration subtitleCellConfiguration];
    if (_step == 1) {
        c.text = @[NSLocalizedString(@"Voice Activated", nil), NSLocalizedString(@"Push-to-talk", nil), NSLocalizedString(@"Continuous", nil)][ip.row];
        c.secondaryText = @[NSLocalizedString(@"Transmit when your voice is detected.", nil), NSLocalizedString(@"Hold a button while speaking.", nil), NSLocalizedString(@"Transmit whenever the microphone is on.", nil)][ip.row];
        c.image = [UIImage systemImageNamed:@[@"waveform", @"hand.tap", @"mic.fill"][ip.row]];
        cell.accessoryType = [[NSUserDefaults.standardUserDefaults stringForKey:@"AudioTransmitMethod"] isEqualToString:@[@"vad", @"ptt", @"continuous"][ip.row]] ? UITableViewCellAccessoryCheckmark : UITableViewCellAccessoryNone;
    } else {
        c.text = ip.row == 0 ? NSLocalizedString(@"Generate New Certificate", nil) : NSLocalizedString(@"Import Certificates", nil);
        c.image = [UIImage systemImageNamed:ip.row == 0 ? @"person.crop.circle.badge.plus" : @"square.and.arrow.down"];
        cell.accessoryType = UITableViewCellAccessoryDisclosureIndicator;
    }
    c.textProperties.numberOfLines = c.secondaryTextProperties.numberOfLines = 0; c.imageProperties.tintColor = UIColor.tintColor;
    cell.contentConfiguration = c; return cell;
}
- (void)tableView:(UITableView *)tv didSelectRowAtIndexPath:(NSIndexPath *)ip {
    [tv deselectRowAtIndexPath:ip animated:YES];
    if (_step == 1) { [(MUApplicationDelegate *)UIApplication.sharedApplication.delegate setAudioTransmitMethod:@[@"vad", @"ptt", @"continuous"][ip.row]]; MUUpdateCheckmarks(tv, ip.section, ip.row); }
    else MUPresentFormSheet(self, ip.row == 0 ? (UIViewController *)[MUCertificateCreationView new] : [MUCertificateDiskImportViewController new]);
}
- (void)certificatesChanged:(NSNotification *)n { if (self.isViewLoaded) [self updateCertificateStatus]; }
- (void)updateCertificateStatus {
    if (_step != 2) return;
    MLCertificate *cert = [MUCertificateController defaultCertificate]; BOOL ready = cert.hasPrivateKey; _continueButton.enabled = ready;
    _certificateStatus.text = ready ? [NSString stringWithFormat:NSLocalizedString(@"Ready: %@", nil), cert.subjectName ?: NSLocalizedString(@"Certificate", nil)] : NSLocalizedString(@"Generate or import a certificate to finish setup.", nil);
    _certificateStatus.textColor = ready ? UIColor.labelColor : UIColor.secondaryLabelColor; [self.view setNeedsLayout];
}
- (void)continueClicked:(UIButton *)sender {
    if (_finished || self.navigationController.topViewController != self) return;
    if (_step < 2) { [self.navigationController pushViewController:[[MUOnboardingViewController alloc] initWithStep:_step + 1 completion:_completion] animated:YES]; return; }
    if (![MUCertificateController defaultCertificate].hasPrivateKey) return;
    _finished = YES; [NSUserDefaults.standardUserDefaults setBool:YES forKey:MUInitialSetupCompletedKey]; if (_completion) _completion();
}
@end
