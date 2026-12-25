// Use of this source code is governed by the BSD-style license in LICENSE.
#import "MUWelcomeScreenPhone.h"
#import "MUInterface.h"
#import "MUPublicServerListController.h"
#import "MUFavouriteServerListController.h"
#import "MULanServerListController.h"
#import "MUConnectionController.h"
#import "MUDatabase.h"
#import "MUFavouriteServer.h"
#import "MUFavouriteServerEditViewController.h"

static const CGFloat MUHomeSplitWidth = 700;
static const CGSize MUHomeSymbolSize = {24, 24};
static BOOL MUHomeServerRowsEqual(NSArray<MUFavouriteServer *> *l, NSArray<MUFavouriteServer *> *r) {
    if (l.count != r.count) return NO;
    for (NSUInteger i = 0; i < l.count; i++) { MUFavouriteServer *a = l[i], *b = r[i]; if (a.port != b.port || ![(a.hostName ?: @"") isEqualToString:b.hostName ?: @""] || ![(a.displayName ?: @"") isEqualToString:b.displayName ?: @""]) return NO; }
    return YES;
}
static NSArray *MUHomeLANRows(NSArray<MULanServer *> *services) {
    NSMutableArray *rows = [NSMutableArray arrayWithCapacity:services.count];
    for (MULanServer *s in services) [rows addObject:@[s.name ?: @"", s.hostName ?: @"", @(s.port)]]; return rows;
}
@interface MUHomeSectionHeader : UITableViewHeaderFooterView
@property(nonatomic, readonly) UIButton *manageButton;
- (void)setTitle:(NSString *)title count:(NSNumber *)count;
@end
@implementation MUHomeSectionHeader { UILabel *_titleLabel; NSString *_sectionTitle; NSNumber *_sectionCount; UIView *_space; UIStackView *_contentStack; }
- (instancetype)initWithReuseIdentifier:(NSString *)identifier {
    if ((self = [super initWithReuseIdentifier:identifier])) {
        _titleLabel = MUMakeLabel(0, NSTextAlignmentNatural, nil, NO); _titleLabel.lineBreakMode = NSLineBreakByWordWrapping; _titleLabel.accessibilityTraits |= UIAccessibilityTraitHeader;
        UIButtonConfiguration *cfg = [UIButtonConfiguration plainButtonConfiguration]; cfg.title = NSLocalizedString(@"Manage", nil); cfg.contentInsets = NSDirectionalEdgeInsetsMake(8, 0, 8, 0);
        _manageButton = [UIButton buttonWithConfiguration:cfg primaryAction:nil]; _manageButton.accessibilityLabel = NSLocalizedString(@"Manage Favourites", nil);
        _manageButton.contentHorizontalAlignment = UIControlContentHorizontalAlignmentLeading;
        [_manageButton setContentCompressionResistancePriority:UILayoutPriorityRequired forAxis:UILayoutConstraintAxisHorizontal];
        NSLayoutConstraint *btnH = [_manageButton.heightAnchor constraintGreaterThanOrEqualToConstant:44]; btnH.priority = UILayoutPriorityRequired - 1; btnH.active = YES;
        _space = [UIView new]; [_space setContentHuggingPriority:UILayoutPriorityDefaultLow - 1 forAxis:UILayoutConstraintAxisHorizontal];
        _contentStack = [[UIStackView alloc] initWithArrangedSubviews:@[_titleLabel, _space, _manageButton]];
        _contentStack.alignment = UIStackViewAlignmentCenter; _contentStack.spacing = 8; [self.contentView addSubview:_contentStack];
        self.contentView.directionalLayoutMargins = NSDirectionalEdgeInsetsMake(12, 0, 6, 0);
        NSArray<NSLayoutConstraint *> *edges = MUPinEdges(_contentStack, self.contentView.layoutMarginsGuide, UIEdgeInsetsZero); edges[3].priority = UILayoutPriorityRequired - 1;
        NSLayoutConstraint *stkH = [_contentStack.heightAnchor constraintGreaterThanOrEqualToConstant:44]; stkH.priority = UILayoutPriorityRequired - 1; stkH.active = YES;
        [self registerForTraitChanges:@[UITraitPreferredContentSizeCategory.class] withHandler:^(__kindof MUHomeSectionHeader *h, UITraitCollection *p) { [h updateLayoutForTextSize]; }];
    }
    return self;
}
- (void)setTitle:(NSString *)title count:(NSNumber *)count { _sectionTitle = title; _sectionCount = count; [self updateLayoutForTextSize]; }
- (void)updateLayoutForTextSize {
    BOOL large = UIContentSizeCategoryIsAccessibilityCategory(self.traitCollection.preferredContentSizeCategory);
    _contentStack.axis = large ? UILayoutConstraintAxisVertical : UILayoutConstraintAxisHorizontal;
    _contentStack.alignment = large ? UIStackViewAlignmentFill : UIStackViewAlignmentCenter; _space.hidden = large;
    UIFont *font = [UIFont preferredFontForTextStyle:UIFontTextStyleHeadline compatibleWithTraitCollection:self.traitCollection];
    NSMutableAttributedString *text = [[NSMutableAttributedString alloc] initWithString:_sectionTitle ?: @"" attributes:@{NSFontAttributeName: font, NSForegroundColorAttributeName: UIColor.labelColor}];
    if (_sectionCount) {
        NSString *cnt = [@"  " stringByAppendingString:[NSNumberFormatter localizedStringFromNumber:_sectionCount numberStyle:NSNumberFormatterDecimalStyle]];
        [text appendAttributedString:[[NSAttributedString alloc] initWithString:cnt attributes:@{NSFontAttributeName: [UIFont preferredFontForTextStyle:UIFontTextStyleFootnote compatibleWithTraitCollection:self.traitCollection], NSForegroundColorAttributeName: UIColor.secondaryLabelColor}]];
    }
    _titleLabel.attributedText = text;
}
@end
typedef NS_ENUM(NSInteger, MUHomeList) { MUHomeListFavourites, MUHomeListLAN, MUHomeListRecent };
@interface MUWelcomeScreenPhone () <UITableViewDataSource, UITableViewDelegate> {
    NSArray<MUFavouriteServer *> *_favouriteServers, *_recentServers, *_pendingFavourites, *_pendingRecentServers;
    NSArray<MULanServer *> *_lanServices; MULanServerListController *_lanDiscovery; UITableView *_lanTable;
    NSLayoutConstraint *_singleColumnTrailing, *_splitColumnTrailing, *_actionsHeight; UIStackView *_actions;
    BOOL _homeVisible, _loadingFavourites, _lanDiscoveryFailed, _twoColumns, _rowUpdateInProgress, _pendingLANRefresh, _homeUpdateScheduled;
    NSUInteger _favouritesGeneration, _homeUpdateGeneration, _lanSleepGeneration; NSArray *_lanDisplaySnapshot;
}
@end
@implementation MUWelcomeScreenPhone
- (id)init {
    if ((self = [super initWithNibName:nil bundle:nil])) {
        _favouriteServers = @[]; _recentServers = @[]; _lanServices = @[]; _lanDisplaySnapshot = @[];
        self.title = NSLocalizedString(@"Home", nil); MUApplyRootLargeTitle(self);
    }
    return self;
}
- (void)loadView {
    UIView *root = [UIView new]; root.backgroundColor = UIColor.systemGroupedBackgroundColor; self.view = root;
    UIStackView *actions = [[UIStackView alloc] initWithArrangedSubviews:@[
        [self homeButtonWithTitle:NSLocalizedString(@"Quick Connect", nil) subtitle:NSLocalizedString(@"Connect directly", nil) symbol:@"arrow.left.arrow.right" action:@selector(showQuickConnect:)],
        [self homeButtonWithTitle:NSLocalizedString(@"Public Servers", nil) subtitle:NSLocalizedString(@"Browse servers", nil) symbol:@"globe" action:@selector(showPublicServers:)]
    ]];
    _actions = actions; actions.axis = UILayoutConstraintAxisHorizontal; actions.distribution = UIStackViewDistributionFillEqually; actions.spacing = 12; actions.translatesAutoresizingMaskIntoConstraints = NO; [root addSubview:actions];
    UIView *lists = [UIView new]; lists.translatesAutoresizingMaskIntoConstraints = NO;
    UITableView *favs = [[UITableView alloc] initWithFrame:CGRectZero style:UITableViewStyleInsetGrouped], *lan = [[UITableView alloc] initWithFrame:CGRectZero style:UITableViewStyleInsetGrouped];
    _lanTable = lan;
    for (UITableView *t in @[favs, lan]) {
        t.dataSource = self; t.delegate = self; t.rowHeight = UITableViewAutomaticDimension; t.estimatedRowHeight = 72;
        t.sectionHeaderHeight = UITableViewAutomaticDimension; t.estimatedSectionHeaderHeight = 62; t.sectionFooterHeight = 8; t.estimatedSectionFooterHeight = 8;
        [t registerClass:MUHomeSectionHeader.class forHeaderFooterViewReuseIdentifier:@"homeHeader"]; t.backgroundColor = UIColor.clearColor;
        t.sectionHeaderTopPadding = 0; t.contentInsetAdjustmentBehavior = UIScrollViewContentInsetAdjustmentNever; t.insetsLayoutMarginsFromSafeArea = NO; t.translatesAutoresizingMaskIntoConstraints = NO;
        [lists addSubview:t]; [NSLayoutConstraint activateConstraints:@[[t.topAnchor constraintEqualToAnchor:lists.topAnchor], [t.bottomAnchor constraintEqualToAnchor:lists.bottomAnchor]]];
    }
    self.tableView = favs;
    _singleColumnTrailing = [favs.trailingAnchor constraintEqualToAnchor:lists.trailingAnchor]; _splitColumnTrailing = [favs.trailingAnchor constraintEqualToAnchor:lists.centerXAnchor];
    [NSLayoutConstraint activateConstraints:@[[favs.leadingAnchor constraintEqualToAnchor:lists.leadingAnchor], _singleColumnTrailing, [lan.leadingAnchor constraintEqualToAnchor:lists.centerXAnchor], [lan.trailingAnchor constraintEqualToAnchor:lists.trailingAnchor]]];
    lan.hidden = YES; [root addSubview:lists];
    UILayoutGuide *safe = root.safeAreaLayoutGuide, *cg = [UILayoutGuide new]; [root addLayoutGuide:cg];
    NSLayoutConstraint *cw = [cg.widthAnchor constraintEqualToAnchor:safe.widthAnchor]; cw.priority = UILayoutPriorityDefaultHigh;
    _actionsHeight = [actions.heightAnchor constraintEqualToConstant:76];
    [NSLayoutConstraint activateConstraints:@[
        [cg.centerXAnchor constraintEqualToAnchor:safe.centerXAnchor], [cg.leadingAnchor constraintGreaterThanOrEqualToAnchor:safe.leadingAnchor], [cg.trailingAnchor constraintLessThanOrEqualToAnchor:safe.trailingAnchor],
        [cg.topAnchor constraintEqualToAnchor:safe.topAnchor], [cg.bottomAnchor constraintEqualToAnchor:root.bottomAnchor], [cg.widthAnchor constraintLessThanOrEqualToConstant:1040], cw,
        [actions.topAnchor constraintEqualToAnchor:cg.topAnchor constant:8], [actions.leadingAnchor constraintEqualToAnchor:cg.leadingAnchor constant:20], [actions.trailingAnchor constraintEqualToAnchor:cg.trailingAnchor constant:-20], _actionsHeight,
        [lists.topAnchor constraintEqualToAnchor:actions.bottomAnchor constant:8], [lists.leadingAnchor constraintEqualToAnchor:cg.leadingAnchor], [lists.trailingAnchor constraintEqualToAnchor:cg.trailingAnchor], [lists.bottomAnchor constraintEqualToAnchor:cg.bottomAnchor]
    ]];
}
- (UIButton *)homeButtonWithTitle:(NSString *)title subtitle:(NSString *)subtitle symbol:(NSString *)symbol action:(SEL)action {
    UIButtonConfiguration *cfg;
#if __IPHONE_OS_VERSION_MAX_ALLOWED >= 260000
    if (@available(iOS 26.0, *)) cfg = [UIButtonConfiguration glassButtonConfiguration]; else
#endif
        cfg = [UIButtonConfiguration grayButtonConfiguration];
    cfg.title = title; cfg.subtitle = subtitle; cfg.titleAlignment = UIButtonConfigurationTitleAlignmentLeading; cfg.titlePadding = 4; cfg.contentInsets = NSDirectionalEdgeInsetsMake(14, 12, 14, 12);
    cfg.imageColorTransformer = ^UIColor *(UIColor *c) { return UIColor.labelColor; }; cfg.preferredSymbolConfigurationForImage = [UIImageSymbolConfiguration configurationWithPointSize:20 weight:UIImageSymbolWeightRegular];
    cfg.image = [UIImage systemImageNamed:symbol]; cfg.imagePadding = 8; cfg.cornerStyle = UIButtonConfigurationCornerStyleFixed;
    UIBackgroundConfiguration *bg = cfg.background; bg.cornerRadius = 20; cfg.background = bg; cfg.titleLineBreakMode = NSLineBreakByWordWrapping; cfg.imagePlacement = NSDirectionalRectEdgeLeading; cfg.baseForegroundColor = UIColor.labelColor;
    UIButton *btn = [UIButton buttonWithConfiguration:cfg primaryAction:nil];
    btn.configurationUpdateHandler = ^(UIButton *u) {
        UIButtonConfiguration *c = u.configuration; UITraitCollection *tr = u.traitCollection;
        UIFont *tf = [[UIFontMetrics metricsForTextStyle:UIFontTextStyleSubheadline] scaledFontForFont:[UIFont systemFontOfSize:15 weight:UIFontWeightSemibold] compatibleWithTraitCollection:tr];
        UIFont *sf = [UIFont preferredFontForTextStyle:UIFontTextStyleCaption1 compatibleWithTraitCollection:tr];
        c.titleTextAttributesTransformer = ^NSDictionary *(NSDictionary *a) { NSMutableDictionary *d = [a mutableCopy]; d[NSFontAttributeName] = tf; return d; };
        c.subtitleTextAttributesTransformer = ^NSDictionary *(NSDictionary *a) { NSMutableDictionary *d = [a mutableCopy]; d[NSFontAttributeName] = sf; d[NSForegroundColorAttributeName] = UIColor.secondaryLabelColor; return d; };
        c.preferredSymbolConfigurationForImage = [UIImageSymbolConfiguration configurationWithPointSize:[[UIFontMetrics metricsForTextStyle:UIFontTextStyleBody] scaledValueForValue:20 compatibleWithTraitCollection:tr] weight:UIImageSymbolWeightRegular];
        u.configuration = c;
    };
    [btn.heightAnchor constraintGreaterThanOrEqualToConstant:76].active = YES; btn.contentHorizontalAlignment = UIControlContentHorizontalAlignmentLeading;
    [btn addTarget:self action:action forControlEvents:UIControlEventTouchUpInside]; btn.accessibilityLabel = title; btn.accessibilityHint = subtitle; return btn;
}
- (void)viewDidLoad {
    [super viewDidLoad]; [self setContentScrollView:self.tableView forEdge:NSDirectionalRectEdgeTop]; MUApplyRootLargeTitle(self);
    [self registerForTraitChanges:@[UITraitPreferredContentSizeCategory.class] withHandler:^(__kindof MUWelcomeScreenPhone *c, UITraitCollection *p) { for (UIButton *b in c->_actions.arrangedSubviews) [b setNeedsUpdateConfiguration]; [c.view setNeedsLayout]; }];
    [NSNotificationCenter.defaultCenter addObserver:self selector:@selector(appEnteredBackground:) name:UIApplicationDidEnterBackgroundNotification object:nil];
    [NSNotificationCenter.defaultCenter addObserver:self selector:@selector(appBecameActive:) name:UIApplicationDidBecomeActiveNotification object:nil];
#if __IPHONE_OS_VERSION_MAX_ALLOWED >= 270100
    if (@available(iOS 27.1, *)) [self registerForTraitChanges:UITraitCollection.systemTraitsAffectingVerticalBarEdge withHandler:^(__kindof MUWelcomeScreenPhone *c, UITraitCollection *p) { MUApplyRootLargeTitle(c); }];
#endif
}
- (void)dealloc { [NSNotificationCenter.defaultCenter removeObserver:self]; _lanDiscovery.serversChangedHandler = nil; [_lanDiscovery stopDiscovery]; }
- (void)viewWillLayoutSubviews {
    [super viewWillLayoutSubviews];
    BOOL split = self.view.bounds.size.width >= MUHomeSplitWidth; CGFloat sp = split ? 16 : 12; if (_actions.spacing != sp) _actions.spacing = sp;
    NSUInteger cnt = _actions.arrangedSubviews.count; CGFloat avail = MAX(1, MIN(1040, self.view.safeAreaLayoutGuide.layoutFrame.size.width) - 40);
    CGFloat minW = [[UIFontMetrics metricsForTextStyle:UIFontTextStyleSubheadline] scaledValueForValue:168 compatibleWithTraitCollection:self.traitCollection];
    UILayoutConstraintAxis axis = (avail < minW * cnt + sp * (cnt - 1) || UIContentSizeCategoryIsAccessibilityCategory(self.traitCollection.preferredContentSizeCategory)) ? UILayoutConstraintAxisVertical : UILayoutConstraintAxisHorizontal;
    if (_actions.axis != axis) _actions.axis = axis;
    CGFloat bw = axis == UILayoutConstraintAxisVertical ? avail : MAX(1, (avail - sp * (cnt - 1)) / cnt), bh = 76;
    for (UIButton *b in _actions.arrangedSubviews) bh = MAX(bh, ceil([b sizeThatFits:CGSizeMake(bw, CGFLOAT_MAX)].height));
    CGFloat ah = axis == UILayoutConstraintAxisVertical ? bh * cnt + sp * (cnt - 1) : bh; if (_actionsHeight.constant != ah) _actionsHeight.constant = ah;
    self.tableView.directionalLayoutMargins = split ? NSDirectionalEdgeInsetsMake(0, 20, 0, 8) : NSDirectionalEdgeInsetsMake(0, 20, 0, 20);
    _lanTable.directionalLayoutMargins = split ? NSDirectionalEdgeInsetsMake(0, 8, 0, 20) : NSDirectionalEdgeInsetsMake(0, 20, 0, 20);
    if (split == _twoColumns) return;
    _twoColumns = split; _singleColumnTrailing.active = !split; _splitColumnTrailing.active = split; _lanTable.hidden = !split; [self reloadTables];
}
- (void)viewWillAppear:(BOOL)animated {
    [super viewWillAppear:animated]; MUApplyRootLargeTitle(self); _homeVisible = YES;
    self.navigationController.toolbarHidden = YES; self.navigationItem.leftBarButtonItem = nil; self.navigationItem.rightBarButtonItem = nil; [self reloadFavourites]; [self reloadTables];
}
- (void)viewDidAppear:(BOOL)animated { [super viewDidAppear:animated]; [self startLANDiscovery]; }
- (void)viewWillDisappear:(BOOL)animated {
    [super viewWillDisappear:animated]; _homeVisible = NO; ++_favouritesGeneration;
    _pendingFavourites = nil; _pendingRecentServers = nil; _pendingLANRefresh = NO; _homeUpdateScheduled = NO; ++_homeUpdateGeneration; ++_lanSleepGeneration; [_lanDiscovery stopDiscovery];
}
- (void)appEnteredBackground:(NSNotification *)n { ++_lanSleepGeneration; [_lanDiscovery pauseDiscovery]; }
- (void)appBecameActive:(NSNotification *)n { if (_homeVisible) [self startLANDiscovery]; }
- (void)reloadFavourites {
    NSUInteger gen = ++_favouritesGeneration; _loadingFavourites = YES; __weak MUWelcomeScreenPhone *ws = self;
    dispatch_async(dispatch_get_global_queue(QOS_CLASS_USER_INITIATED, 0), ^{
        NSArray *favs = [[MUDatabase fetchAllFavourites] sortedArrayUsingSelector:@selector(compare:)], *rec = [MUDatabase recentServers];
        dispatch_async(dispatch_get_main_queue(), ^{ MUWelcomeScreenPhone *c = ws; if (c && c->_homeVisible && gen == c->_favouritesGeneration) { c->_pendingFavourites = favs; c->_pendingRecentServers = rec; [c schedulePendingUpdates]; } });
    });
}
- (void)reloadTables { [self.tableView reloadData]; [_lanTable reloadData]; }
- (void)startLANDiscovery {
    if (!_homeVisible || UIApplication.sharedApplication.applicationState == UIApplicationStateBackground) return;
    if (!_lanDiscovery) {
        _lanDiscovery = [MULanServerListController new]; __weak MUWelcomeScreenPhone *ws = self;
        _lanDiscovery.serversChangedHandler = ^{ MUWelcomeScreenPhone *c = ws; if (c && c->_homeVisible) { c->_pendingLANRefresh = YES; [c schedulePendingUpdates]; } };
    }
    [_lanDiscovery startDiscovery];
    NSUInteger gen = ++_lanSleepGeneration; __weak MUWelcomeScreenPhone *ws = self;
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(NSProcessInfo.processInfo.isLowPowerModeEnabled ? 45 : 90) * NSEC_PER_SEC), dispatch_get_main_queue(), ^{ MUWelcomeScreenPhone *c = ws; if (c && gen == c->_lanSleepGeneration) [c->_lanDiscovery pauseDiscovery]; });
}
- (void)schedulePendingUpdates {
    if (!_homeVisible || _homeUpdateScheduled) return;
    _homeUpdateScheduled = YES; NSUInteger gen = ++_homeUpdateGeneration; __weak MUWelcomeScreenPhone *ws = self;
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, 40 * NSEC_PER_MSEC), dispatch_get_main_queue(), ^{ MUWelcomeScreenPhone *c = ws; if (c && gen == c->_homeUpdateGeneration) { c->_homeUpdateScheduled = NO; [c drainPendingUpdates]; } });
}
- (void)drainPendingUpdates {
    if (_rowUpdateInProgress || !_homeVisible || self.tableView.isDragging || self.tableView.isDecelerating || _lanTable.isDragging || _lanTable.isDecelerating) return;
    _homeUpdateScheduled = NO; ++_homeUpdateGeneration;
    BOOL hadRecent = _recentServers.count > 0, favCh = NO, recCh = NO, lanCh = NO;
    if (_pendingFavourites) { favCh = _loadingFavourites || !MUHomeServerRowsEqual(_favouriteServers, _pendingFavourites); _favouriteServers = _pendingFavourites; _pendingFavourites = nil; _loadingFavourites = NO; }
    if (_pendingRecentServers) { recCh = !MUHomeServerRowsEqual(_recentServers, _pendingRecentServers); _recentServers = _pendingRecentServers; _pendingRecentServers = nil; }
    if (_pendingLANRefresh) {
        _pendingLANRefresh = NO; _lanServices = _lanDiscovery.discoveredServers ?: @[];
        NSArray *snap = MUHomeLANRows(_lanServices); lanCh = ![_lanDisplaySnapshot isEqual:snap] || _lanDiscoveryFailed != _lanDiscovery.discoveryFailed;
        _lanDisplaySnapshot = snap; _lanDiscoveryFailed = _lanDiscovery.discoveryFailed;
    }
    if (!favCh && !recCh && !lanCh) return;
    _rowUpdateInProgress = YES;
    [UIView performWithoutAnimation:^{
        NSMutableIndexSet *main = [NSMutableIndexSet indexSet], *sec = [NSMutableIndexSet indexSet];
        if (favCh) [main addIndex:0];
        if (lanCh) [(self->_twoColumns ? sec : main) addIndex:self->_twoColumns ? 0 : 1];
        if (recCh && self->_recentServers.count) [(self->_twoColumns ? sec : main) addIndex:self->_twoColumns ? 1 : 2];
        UITableView *hist = self->_twoColumns ? self->_lanTable : self.tableView;
        for (UITableView *t in self->_twoColumns ? @[self.tableView, self->_lanTable] : @[self.tableView]) {
            NSIndexSet *secs = t == self.tableView ? main : sec;
            if ((t == hist && hadRecent != (self->_recentServers.count > 0)) || (secs.count && (!t.window || CGRectIsEmpty(t.bounds)))) [t reloadData];
            else if (secs.count) [t reloadSections:secs withRowAnimation:UITableViewRowAnimationNone];
        }
    }];
    _rowUpdateInProgress = NO;
    if (_pendingFavourites || _pendingRecentServers || _pendingLANRefresh) [self schedulePendingUpdates];
}
- (void)scrollViewWillBeginDragging:(UIScrollView *)sv { if (_homeVisible) [self startLANDiscovery]; }
- (void)scrollViewDidEndDragging:(UIScrollView *)sv willDecelerate:(BOOL)dec { if (!dec) [self drainPendingUpdates]; }
- (void)scrollViewDidEndDecelerating:(UIScrollView *)sv { [self drainPendingUpdates]; }
- (void)scrollViewDidEndScrollingAnimation:(UIScrollView *)sv { [self drainPendingUpdates]; }
- (void)viewDidLayoutSubviews {
    [super viewDidLayoutSubviews]; CGFloat b = self.view.safeAreaInsets.bottom + 12; UITableView *ts[2] = {self.tableView, _lanTable};
    for (int i = 0; i < 2; i++) if (fabs(ts[i].contentInset.bottom - b) > 0.5) { UIEdgeInsets ins = UIEdgeInsetsMake(0, 0, b, 0); ts[i].contentInset = ins; ts[i].verticalScrollIndicatorInsets = ins; }
}
- (MUHomeList)listForTable:(UITableView *)tv section:(NSInteger)s { return tv == _lanTable ? (s == 0 ? MUHomeListLAN : MUHomeListRecent) : (s == 0 ? MUHomeListFavourites : s == 1 ? MUHomeListLAN : MUHomeListRecent); }
- (NSInteger)numberOfSectionsInTableView:(UITableView *)tv { return (_twoColumns && tv == self.tableView) ? 1 : (tv == _lanTable ? 1 : 2) + (_recentServers.count ? 1 : 0); }
- (NSInteger)tableView:(UITableView *)tv numberOfRowsInSection:(NSInteger)s {
    MUHomeList list = [self listForTable:tv section:s];
    return list == MUHomeListFavourites ? (NSInteger)MAX((NSUInteger)1, _favouriteServers.count) : list == MUHomeListLAN ? (NSInteger)MAX((NSUInteger)1, _lanServices.count) : (NSInteger)_recentServers.count;
}
- (UIView *)tableView:(UITableView *)tv viewForHeaderInSection:(NSInteger)s {
    MUHomeSectionHeader *h = [tv dequeueReusableHeaderFooterViewWithIdentifier:@"homeHeader"]; MUHomeList list = [self listForTable:tv section:s];
    if (list == MUHomeListFavourites) [h setTitle:NSLocalizedString(@"Favourite Servers", nil) count:@(_favouriteServers.count)];
    else if (list == MUHomeListLAN) [h setTitle:NSLocalizedString(@"LAN Servers", nil) count:@(_lanServices.count)];
    else [h setTitle:NSLocalizedString(@"Recent", nil) count:nil];
    h.manageButton.hidden = list != MUHomeListFavourites; [h.manageButton removeTarget:nil action:NULL forControlEvents:UIControlEventTouchUpInside]; [h.manageButton addTarget:self action:@selector(showFavourites:) forControlEvents:UIControlEventTouchUpInside]; return h;
}
- (NSString *)addressForHostname:(NSString *)h port:(NSUInteger)p { return [NSString stringWithFormat:@"%@:%lu", ([h containsString:@":"] && ![h hasPrefix:@"["]) ? [NSString stringWithFormat:@"[%@]", h] : h, (unsigned long)p]; }
- (UITableViewCell *)tableView:(UITableView *)tv cellForRowAtIndexPath:(NSIndexPath *)ip {
    UITableViewCell *cell = [tv dequeueReusableCellWithIdentifier:@"homeServerItem"];
    if (!cell) { cell = [[UITableViewCell alloc] initWithStyle:UITableViewCellStyleDefault reuseIdentifier:@"homeServerItem"]; NSLayoutConstraint *h = [cell.contentView.heightAnchor constraintGreaterThanOrEqualToConstant:68]; h.priority = UILayoutPriorityRequired - 1; h.active = YES; }
    static UIImageSymbolConfiguration *symCfg; static dispatch_once_t o; dispatch_once(&o, ^{ symCfg = [UIImageSymbolConfiguration configurationWithTextStyle:UIFontTextStyleTitle3 scale:UIImageSymbolScaleMedium]; });
    UIListContentConfiguration *c = [UIListContentConfiguration subtitleCellConfiguration];
    c.textProperties.font = [UIFont preferredFontForTextStyle:UIFontTextStyleHeadline]; c.textProperties.numberOfLines = 0;
    c.secondaryTextProperties.font = [UIFont preferredFontForTextStyle:UIFontTextStyleFootnote]; c.secondaryTextProperties.color = UIColor.secondaryLabelColor; c.secondaryTextProperties.lineBreakMode = NSLineBreakByTruncatingMiddle;
    c.directionalLayoutMargins = NSDirectionalEdgeInsetsMake(12, 16, 12, 12); CGFloat sz = [[UIFontMetrics metricsForTextStyle:UIFontTextStyleBody] scaledValueForValue:22 compatibleWithTraitCollection:self.traitCollection];
    c.imageProperties.preferredSymbolConfiguration = symCfg; c.imageProperties.maximumSize = CGSizeMake(sz, sz); c.imageProperties.tintColor = UIColor.labelColor; c.imageProperties.reservedLayoutSize = MUHomeSymbolSize; c.imageToTextPadding = 14;
    MUHomeList list = [self listForTable:tv section:ip.section]; BOOL empty = NO;
    if (list == MUHomeListFavourites || list == MUHomeListRecent) {
        NSArray<MUFavouriteServer *> *sv = list == MUHomeListFavourites ? _favouriteServers : _recentServers; empty = !sv.count;
        if (!empty) { MUFavouriteServer *s = sv[(NSUInteger)ip.row]; c.text = s.displayName.length ? s.displayName : s.hostName; c.secondaryText = [self addressForHostname:s.hostName port:s.port]; }
        else c.text = _loadingFavourites ? NSLocalizedString(@"Loading…", nil) : NSLocalizedString(@"No favourite servers", nil);
        c.image = [UIImage systemImageNamed:list == MUHomeListFavourites ? @"star" : @"clock"];
    } else {
        empty = !_lanServices.count;
        if (!empty) { MULanServer *s = _lanServices[(NSUInteger)ip.row]; c.text = s.name; c.secondaryText = s.hostName.length ? [self addressForHostname:s.hostName port:(NSUInteger)s.port] : NSLocalizedString(@"Resolving…", nil); }
        else c.text = _lanDiscoveryFailed ? NSLocalizedString(@"LAN discovery unavailable", nil) : NSLocalizedString(@"No LAN servers found", nil);
        c.image = [UIImage systemImageNamed:@"wifi"];
    }
    cell.accessoryView = nil; cell.accessoryType = empty ? UITableViewCellAccessoryNone : UITableViewCellAccessoryDisclosureIndicator;
    cell.selectionStyle = empty ? UITableViewCellSelectionStyleNone : UITableViewCellSelectionStyleDefault; cell.accessibilityTraits = empty ? UIAccessibilityTraitStaticText : UIAccessibilityTraitButton;
    if (empty) { c.textProperties.font = [UIFont preferredFontForTextStyle:UIFontTextStyleBody]; c.textProperties.color = UIColor.secondaryLabelColor; c.imageProperties.tintColor = UIColor.secondaryLabelColor; }
    cell.contentConfiguration = c; return cell;
}
- (void)tableView:(UITableView *)tv didSelectRowAtIndexPath:(NSIndexPath *)ip {
    [tv deselectRowAtIndexPath:ip animated:YES]; MUHomeList list = [self listForTable:tv section:ip.section];
    if (list == MUHomeListFavourites) { if (_favouriteServers.count) [MUConnectionController.sharedController connectToFavouriteServer:_favouriteServers[(NSUInteger)ip.row] withParentViewController:self]; }
    else if (list == MUHomeListLAN) { if (_lanServices.count) [_lanDiscovery presentActionsForServer:_lanServices[(NSUInteger)ip.row] fromViewController:self sourceView:[tv cellForRowAtIndexPath:ip]]; else [self startLANDiscovery]; }
    else {
        MUFavouriteServer *rec = _recentServers[(NSUInteger)ip.row]; NSString *rHost = MUTrimmedHost(rec.hostName, YES);
        for (MUFavouriteServer *fav in _favouriteServers) if (fav.port == rec.port && [MUTrimmedHost(fav.hostName, YES) caseInsensitiveCompare:rHost] == NSOrderedSame) { [MUConnectionController.sharedController connectToFavouriteServer:fav withParentViewController:self]; return; }
        [MUConnectionController.sharedController connectToHostname:rec.hostName port:rec.port withUsername:rec.userName.length ? rec.userName : [NSUserDefaults.standardUserDefaults stringForKey:@"DefaultUserName"] andPassword:nil displayName:rec.displayName channelPath:nil withParentViewController:self];
    }
}
- (UISwipeActionsConfiguration *)tableView:(UITableView *)tv trailingSwipeActionsConfigurationForRowAtIndexPath:(NSIndexPath *)ip {
    if ([self listForTable:tv section:ip.section] != MUHomeListRecent) return nil;
    MUFavouriteServer *s = _recentServers[(NSUInteger)ip.row]; __weak MUWelcomeScreenPhone *ws = self;
    UIContextualAction *rm = [UIContextualAction contextualActionWithStyle:UIContextualActionStyleDestructive title:NSLocalizedString(@"Delete", nil) handler:^(UIContextualAction *a, UIView *v, void (^done)(BOOL)) { [MUDatabase deleteRecentServer:s]; done(YES); [ws reloadFavourites]; }];
    rm.image = [UIImage systemImageNamed:@"trash"]; return [UISwipeActionsConfiguration configurationWithActions:@[rm]];
}
- (void)showQuickConnect:(id)sender {
    MUFavouriteServerEditViewController *form = [[MUFavouriteServerEditViewController alloc] initForQuickConnect]; form.target = self; form.doneAction = @selector(quickConnectDone:);
    UINavigationController *nav = [[UINavigationController alloc] initWithRootViewController:form]; nav.modalPresentationStyle = UIModalPresentationPageSheet;
    UISheetPresentationController *sh = nav.sheetPresentationController; sh.detents = @[UISheetPresentationControllerDetent.mediumDetent, UISheetPresentationControllerDetent.largeDetent];
    sh.selectedDetentIdentifier = UISheetPresentationControllerDetentIdentifierMedium; sh.prefersGrabberVisible = YES; sh.prefersScrollingExpandsWhenScrolledToEdge = NO; sh.prefersEdgeAttachedInCompactHeight = YES;
    [self presentViewController:nav animated:YES completion:nil];
}
- (void)showFavourites:(id)sender { [self.navigationController pushViewController:[MUFavouriteServerListController new] animated:YES]; }
- (void)showPublicServers:(id)sender { [self.navigationController pushViewController:[MUPublicServerListController new] animated:YES]; }
- (void)quickConnectDone:(MUFavouriteServerEditViewController *)form { MUFavouriteServer *s = [form copyFavouriteFromContent]; [MUConnectionController.sharedController connectToHostname:s.hostName port:s.port withUsername:s.userName andPassword:s.password withParentViewController:self]; }
@end
