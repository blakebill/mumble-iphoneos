// Use of this source code is governed by the BSD-style license in LICENSE.
#import "MUServerRootViewController.h"
#import "MUInterface.h"
#import "MUApplicationDelegate.h"
#import "MUServerViewController.h"
#import "MUAccessTokenViewController.h"
#import "MUCertificateViewController.h"
#import "MUNotificationController.h"
#import "MUConnectionController.h"
#import "MUMessagesViewController.h"
#import <AVKit/AVKit.h>
#import "MLClient.h"

#if __IPHONE_OS_VERSION_MAX_ALLOWED >= 270100
static BOOL MUVoiceControlsOnLeft(UITraitCollection *t, UIUserInterfaceLayoutDirection dir) API_AVAILABLE(ios(27.1)) {
    return t.verticalBarEdge != UIVerticalBarEdgeUnspecified && ((t.verticalBarEdge == UIVerticalBarEdgeLeading) != (dir == UIUserInterfaceLayoutDirectionRightToLeft));
}
#endif
static UIView *MUFirstResponderInView(UIView *view) {
    if (view.isFirstResponder) return view;
    for (UIView *c in view.subviews) { UIView *r = MUFirstResponderInView(c); if (r) return r; }
    return nil;
}
@interface MUServerSecondaryViewController : UIViewController
@property(nonatomic) BOOL showsVoiceControls, showsPaneTitle;
- (instancetype)initWithMessages:(MUMessagesViewController *)messages server:(MUServerViewController *)server;
@end
@implementation MUServerSecondaryViewController {
    MUMessagesViewController *_messages; __weak MUServerViewController *_server;
    UIView *_controlsView; UILabel *_paneTitleLabel; CGFloat _controlsHeight;
}
- (instancetype)initWithMessages:(MUMessagesViewController *)m server:(MUServerViewController *)s { if ((self = [super init])) { _messages = m; _server = s; } return self; }
- (void)viewDidLoad {
    [super viewDidLoad]; self.view.clipsToBounds = YES; self.view.backgroundColor = UIColor.systemBackgroundColor; _controlsHeight = 220;
    [self addChildViewController:_messages]; [self.view addSubview:_messages.view]; [_messages didMoveToParentViewController:self];
    _paneTitleLabel = MUMakeLabel(0, NSTextAlignmentNatural, nil, NO); _paneTitleLabel.text = NSLocalizedString(@"Messages", nil);
    _paneTitleLabel.accessibilityTraits = UIAccessibilityTraitHeader; _paneTitleLabel.adjustsFontForContentSizeCategory = YES; [self.view addSubview:_paneTitleLabel];
    [self registerForTraitChanges:@[UITraitPreferredContentSizeCategory.class] withHandler:^(__kindof MUServerSecondaryViewController *c, UITraitCollection *p) { [c.view setNeedsLayout]; }];
    _controlsView = [UIView new]; [self.view addSubview:_controlsView]; [self updateContent];
}
- (void)setShowsVoiceControls:(BOOL)v { if (_showsVoiceControls != v) { _showsVoiceControls = v; if (self.isViewLoaded) [self updateContent]; } }
- (void)setShowsPaneTitle:(BOOL)v { if (_showsPaneTitle != v) { _showsPaneTitle = v; [self.viewIfLoaded setNeedsLayout]; } }
- (void)updateContent {
    _controlsView.hidden = !_showsVoiceControls;
    if (_showsVoiceControls) _server.voiceControlsHostView = _controlsView; else if (_server.voiceControlsHostView == _controlsView) _server.voiceControlsHostView = nil;
    [self.view setNeedsLayout];
}
- (void)viewDidLayoutSubviews {
    [super viewDidLayoutSubviews]; CGRect b = self.view.bounds, safe = self.view.safeAreaLayoutGuide.layoutFrame;
    _paneTitleLabel.font = [UIFont preferredFontForTextStyle:UIFontTextStyleTitle2 compatibleWithTraitCollection:self.traitCollection];
    _paneTitleLabel.hidden = !_showsPaneTitle || CGRectIsEmpty(b);
    CGFloat head = _showsPaneTitle ? ceil([_paneTitleLabel sizeThatFits:CGSizeMake(MAX(1, safe.size.width - 40), CGFLOAT_MAX)].height) : 0;
    _paneTitleLabel.frame = CGRectMake(CGRectGetMinX(safe) + 20, CGRectGetMinY(safe) + 16, MAX(0, safe.size.width - 40), head);
    CGFloat top = _showsPaneTitle ? MIN(b.size.height, CGRectGetMaxY(_paneTitleLabel.frame) + 12) : 0, foot = _showsVoiceControls ? MIN(_controlsHeight, b.size.height) : 0;
    _messages.view.frame = CGRectMake(0, top, b.size.width, MAX(0, b.size.height - top - foot));
    _controlsView.frame = _showsVoiceControls ? CGRectMake(0, b.size.height - foot, b.size.width, foot) : CGRectZero;
    [_server layoutVoiceControls];
    if (_showsVoiceControls) { CGFloat h = [_server voiceControlsContentHeight]; if (h > 0) { CGFloat pref = ceil(h + 24 + _controlsView.safeAreaInsets.top + _controlsView.safeAreaInsets.bottom); if (fabs(pref - _controlsHeight) > 0.5) { _controlsHeight = pref; [self.view setNeedsLayout]; } } }
}
@end
@interface MUServerRootViewController () <MLConnectionDelegate, MLServerModelDelegate> {
    NSString *_reconnectStatus; MLConnection *_connection; MLServerModel *_model;
    NSInteger _segmentIndex, _unreadMessages, _lastVerticalBarEdge; UISegmentedControl *_segmentedControl;
    UIBarButtonItem *_menuButton, *_paneButton, *_routePickerButton, *_disconnectButton; AVRoutePickerView *_routePickerView;
    UIDeferredMenuElement *_menuActions; UIView *_sideVoiceControls, *_nativePTTHost;
    MUServerViewController *_serverView; MUMessagesViewController *_messagesView;
    UIViewController *_conversationContainer, *_arrangementController; NSLayoutConstraint *_arrangementBottom;
    MUServerSecondaryViewController *_secondaryView;
    BOOL _showingBothPanes, _usingFoldedControls, _usingBookLayout, _usingVerticalLayout, _usingSideVoiceControls, _usingNativeVoiceControls, _updatingLayout, _spacebarPTTActive, _hasKeyboardFrame;
    CGRect _keyboardFrameInScreen; UIButton *_mutedSpeechToast; NSUInteger _mutedSpeechToastGeneration;
}
- (NSArray<UIMenuElement *> *)serverMenuActions;
@end
@implementation MUServerRootViewController
- (id)initWithConnection:(MLConnection *)conn andServerModel:(MLServerModel *)model {
    if ((self = [super init])) {
        _connection = conn; _model = model; [_model addDelegate:self];
        _serverView = [[MUServerViewController alloc] initWithServerModel:_model]; _messagesView = [[MUMessagesViewController alloc] initWithServerModel:_model];
        __weak MUServerRootViewController *ws = self; _serverView.directMessageHandler = ^(MLUser *t) { [ws openDirectMessageForUser:t]; };
    }
    return self;
}
- (void)dealloc { [NSNotificationCenter.defaultCenter removeObserver:self]; [_model removeDelegate:self]; }
- (void)viewDidLoad {
    [super viewDidLoad]; self.view.keyboardLayoutGuide.followsUndockedKeyboard = YES; NSNotificationCenter *nc = NSNotificationCenter.defaultCenter;
    for (NSNotificationName n in @[UIKeyboardWillChangeFrameNotification, UIKeyboardWillShowNotification, UIKeyboardWillHideNotification]) [nc addObserver:self selector:@selector(keyboardFrameWillChange:) name:n object:nil];
    for (NSNotificationName n in @[MUAudioTransmissionModeDidChangeNotification, MLAudioDidRestartNotification]) [nc addObserver:self selector:@selector(voiceModeDidChange:) name:n object:nil];
    [nc addObserver:self selector:@selector(voiceSceneWillDeactivate:) name:UISceneWillDeactivateNotification object:nil];
    [nc addObserver:self selector:@selector(mutedSpeechDetected:) name:MLAudioMutedSpeechDetectedNotification object:nil];
    [self registerForTraitChanges:@[UITraitHorizontalSizeClass.class] withHandler:^(__kindof MUServerRootViewController *c, UITraitCollection *p) { [c.view setNeedsLayout]; }];
#if __IPHONE_OS_VERSION_MAX_ALLOWED >= 270100
    if (@available(iOS 27.1, *)) [self registerForTraitChanges:UITraitCollection.systemTraitsAffectingVerticalBarEdge withHandler:^(__kindof MUServerRootViewController *c, UITraitCollection *p) { [c.view setNeedsLayout]; }];
#endif
    _segmentedControl = [[UISegmentedControl alloc] initWithItems:@[NSLocalizedString(@"Server", nil), NSLocalizedString(@"Messages", nil)]];
    _segmentIndex = 0; _segmentedControl.selectedSegmentIndex = 0; [_segmentedControl addTarget:self action:@selector(segmentChanged:) forControlEvents:UIControlEventValueChanged];
    __weak MUServerRootViewController *ws = self;
    _menuActions = [UIDeferredMenuElement elementWithUncachedProvider:^(void (^done)(NSArray<UIMenuElement *> *)) { done([ws serverMenuActions] ?: @[]); }];
    _menuButton = [[UIBarButtonItem alloc] initWithImage:[UIImage systemImageNamed:@"ellipsis.circle"] menu:[UIMenu menuWithChildren:@[_menuActions]]];
    _menuButton.accessibilityLabel = NSLocalizedString(@"Server", nil);
    UIDeferredMenuElement *panes = [UIDeferredMenuElement elementWithUncachedProvider:^(void (^done)(NSArray<UIMenuElement *> *)) {
        MUServerRootViewController *c = ws; if (!c) { done(@[]); return; }
        NSMutableArray *items = [NSMutableArray arrayWithCapacity:2];
        for (NSInteger i = 0; i < 2; i++) [items addObject:MUMakeAction([c->_segmentedControl titleForSegmentAtIndex:(NSUInteger)i], i == 0 ? @"list.bullet" : @"bubble.left.and.bubble.right", 0, c->_segmentedControl.selectedSegmentIndex == i ? UIMenuElementStateOn : UIMenuElementStateOff, ^{ MUServerRootViewController *o = ws; if (o) { o->_segmentedControl.selectedSegmentIndex = i; [o segmentChanged:nil]; } })];
        done(items);
    }];
    _paneButton = [[UIBarButtonItem alloc] initWithImage:[UIImage systemImageNamed:@"rectangle.split.2x1"] menu:[UIMenu menuWithChildren:@[panes]]];
    _paneButton.title = [NSString stringWithFormat:@"%@ / %@", NSLocalizedString(@"Server", nil), NSLocalizedString(@"Messages", nil)];
    _routePickerView = [[AVRoutePickerView alloc] initWithFrame:CGRectMake(0, 0, 36, 36)];
    _routePickerView.prioritizesVideoDevices = NO; _routePickerView.tintColor = UIColor.labelColor; _routePickerView.activeTintColor = UIColor.tintColor;
    _routePickerView.accessibilityLabel = NSLocalizedString(@"Audio Output", nil); _routePickerView.accessibilityHint = NSLocalizedString(@"Choose speaker, receiver, or Bluetooth audio device", nil);
    _routePickerButton = [[UIBarButtonItem alloc] initWithCustomView:_routePickerView]; _routePickerButton.accessibilityLabel = NSLocalizedString(@"Audio Output", nil);
    _disconnectButton = [[UIBarButtonItem alloc] initWithImage:[UIImage systemImageNamed:@"xmark"] style:UIBarButtonItemStylePlain target:self action:@selector(disconnectButtonClicked:)];
    _disconnectButton.tintColor = UIColor.systemRedColor; _disconnectButton.accessibilityLabel = NSLocalizedString(@"Disconnect", nil); _disconnectButton.title = NSLocalizedString(@"Disconnect", nil);
    MUConfigureVerticalBarItem(_disconnectButton);
    [_segmentedControl sizeToFit]; CGRect sf = _segmentedControl.frame; sf.size.width = MAX(sf.size.width, 200.0f); sf.size.height = 32.0f; _segmentedControl.frame = sf; [self updateUnreadMessageCount];
#if __IPHONE_OS_VERSION_MAX_ALLOWED >= 270100
    if (@available(iOS 27.1, *)) {
        UIArrangementViewController *arr = [UIArrangementViewController new]; _arrangementController = arr;
        _conversationContainer = [UIViewController new]; _conversationContainer.view.backgroundColor = UIColor.systemBackgroundColor; _conversationContainer.view.keyboardLayoutGuide.followsUndockedKeyboard = YES;
        [_conversationContainer addChildViewController:arr]; [_conversationContainer.view addSubview:arr.view]; [arr didMoveToParentViewController:_conversationContainer];
        arr.view.translatesAutoresizingMaskIntoConstraints = NO; UILayoutGuide *g = _conversationContainer.view.safeAreaLayoutGuide;
        _arrangementBottom = [arr.view.bottomAnchor constraintEqualToAnchor:g.bottomAnchor];
        [NSLayoutConstraint activateConstraints:@[[arr.view.topAnchor constraintEqualToAnchor:g.topAnchor], [arr.view.leadingAnchor constraintEqualToAnchor:g.leadingAnchor], [arr.view.trailingAnchor constraintEqualToAnchor:g.trailingAnchor], _arrangementBottom]];
        _secondaryView = [[MUServerSecondaryViewController alloc] initWithMessages:_messagesView server:_serverView]; [self updateNativeArrangement];
        [arr setViewController:_serverView forPlacement:UIArrangementViewControllerViewPlacementPrimary animated:NO]; [arr setViewController:_secondaryView forPlacement:UIArrangementViewControllerViewPlacementSecondary animated:NO];
        [self applyNavigationItemsToViewController:_conversationContainer]; [self setViewControllers:@[_conversationContainer] animated:NO];
    } else
#endif
    { [self applyNavigationItemsToViewController:_serverView]; [self setViewControllers:@[_serverView] animated:NO]; }
    self.toolbar.barStyle = UIBarStyleDefault;
}
- (void)viewIsAppearing:(BOOL)animated { [super viewIsAppearing:animated]; [self updateConversationLayout]; [self.view setNeedsLayout]; [self.view layoutIfNeeded]; }
- (void)viewSafeAreaInsetsDidChange { [super viewSafeAreaInsetsDidChange]; [self.view setNeedsLayout]; }
- (void)viewDidLayoutSubviews { [super viewDidLayoutSubviews]; [self updateConversationLayout]; [self updateVoiceToolbar]; [self layoutSideVoiceControls]; }
- (void)viewDidAppear:(BOOL)animated { [super viewDidAppear:animated]; if (!MUFirstResponderInView(self.viewIfLoaded.window)) [self becomeFirstResponder]; }
- (void)viewWillDisappear:(BOOL)animated { [super viewWillDisappear:animated]; [self cancelActivePushToTalk]; }
- (void)cancelActivePushToTalk { _spacebarPTTActive = NO; [_serverView cancelPushToTalk]; }
- (BOOL)resignFirstResponder { if (_spacebarPTTActive) [self cancelActivePushToTalk]; return [super resignFirstResponder]; }
- (void)presentViewController:(UIViewController *)vc animated:(BOOL)flag completion:(void (^)(void))done { [self cancelActivePushToTalk]; [super presentViewController:vc animated:flag completion:done]; }
- (void)voiceModeDidChange:(NSNotification *)n { _spacebarPTTActive = NO; if (_usingSideVoiceControls || _usingNativeVoiceControls) [_serverView refreshVoiceControls]; [self updateVoiceToolbar]; [self.viewIfLoaded setNeedsLayout]; }
- (void)voiceSceneWillDeactivate:(NSNotification *)n { if (n.object == self.viewIfLoaded.window.windowScene) [self cancelActivePushToTalk]; }
- (void)keyboardFrameWillChange:(NSNotification *)n {
    if (!self.viewIfLoaded.window || [n.userInfo[UIKeyboardIsLocalUserInfoKey] isEqual:@NO]) return;
    _keyboardFrameInScreen = [n.userInfo[UIKeyboardFrameEndUserInfoKey] CGRectValue]; _hasKeyboardFrame = YES;
#if __IPHONE_OS_VERSION_MAX_ALLOWED >= 270100
    if (@available(iOS 27.1, *)) if ([self.view reservedRegionsOfKind:UIViewReservedRegionKind.divisionRegionKind].count > 0) {
        NSTimeInterval dur = [n.userInfo[UIKeyboardAnimationDurationUserInfoKey] doubleValue]; UIViewAnimationCurve curve = (UIViewAnimationCurve)[n.userInfo[UIKeyboardAnimationCurveUserInfoKey] integerValue];
        [self.view setNeedsLayout];
        if (dur > 0.0 && !UIAccessibilityIsReduceMotionEnabled()) [UIView animateWithDuration:dur delay:0 options:((UIViewAnimationOptions)curve << 16) | UIViewAnimationOptionBeginFromCurrentState animations:^{ [self.view layoutIfNeeded]; } completion:nil];
    }
#endif
}
- (CGFloat)keyboardClampedBottom:(CGFloat)bottom inRect:(CGRect)rect inset:(CGFloat)inset foldOnly:(BOOL)foldOnly composerActive:(BOOL)active {
    if (!active) return bottom;
    bottom = MIN(bottom, CGRectGetMinY(self.view.keyboardLayoutGuide.layoutFrame) - inset);
    if (!_hasKeyboardFrame) return bottom;
#if __IPHONE_OS_VERSION_MAX_ALLOWED >= 270100
    if (foldOnly) { if (@available(iOS 27.1, *)) { if (![self.view reservedRegionsOfKind:UIViewReservedRegionKind.divisionRegionKind].count) return bottom; } else return bottom; }
#else
    if (foldOnly) return bottom;
#endif
    CGRect kb = [self.view convertRect:_keyboardFrameInScreen fromCoordinateSpace:self.view.window.windowScene.screen.coordinateSpace];
    if (!CGRectIsEmpty(CGRectIntersection(rect, kb)) && (!foldOnly || kb.size.width >= rect.size.width * 0.5)) bottom = MIN(bottom, CGRectGetMinY(kb) - inset);
    return bottom;
}
- (void)clearUnreadMessages { _unreadMessages = 0; [self updateUnreadMessageCount]; [MUApplicationDelegate setApplicationBadgeCount:0]; }
- (void)updateConversationLayout {
    if (_updatingLayout || !self.view.window || self.viewControllers.count != 1) return;
    BOOL wide = NO, foldedControls = NO, bookLayout = NO, verticalLayout = NO, sideVoiceControls = NO, nativeVoiceControls = NO; NSInteger verticalBarEdge = 0;
    BOOL composerActive = [_messagesView isComposerFirstResponder];
#if __IPHONE_OS_VERSION_MAX_ALLOWED >= 270100
    if (@available(iOS 27.1, *)) {
        verticalBarEdge = self.traitCollection.verticalBarEdge; nativeVoiceControls = verticalBarEdge != UIVerticalBarEdgeUnspecified;
        BOOL controlsOnLeft = MUVoiceControlsOnLeft(self.traitCollection, self.view.effectiveUserInterfaceLayoutDirection);
        sideVoiceControls = !nativeVoiceControls && self.traitCollection.horizontalSizeClass == UIUserInterfaceSizeClassRegular;
        CGFloat railInset = sideVoiceControls ? 84 : 0, pttH = (nativeVoiceControls && MLAudio.sharedAudio.transmitType == MLTransmitTypeToggle) ? [self nativePTTHeight] : 0;
        CGRect usable = self.view.safeAreaLayoutGuide.layoutFrame; if (controlsOnLeft) usable.origin.x += railInset;
        usable.size.width = MAX(0, usable.size.width - railInset); usable.size.height = MAX(0, usable.size.height - pttH);
        CGFloat availBottom = [self keyboardClampedBottom:CGRectGetMaxY(usable) inRect:usable inset:pttH foldOnly:YES composerActive:composerActive];
        _arrangementBottom.constant = MIN(0, availBottom - (CGRectGetMaxY(self.view.safeAreaLayoutGuide.layoutFrame) - pttH));
        verticalLayout = usable.size.height > usable.size.width;
        wide = self.traitCollection.horizontalSizeClass == UIUserInterfaceSizeClassRegular && (verticalLayout ? usable.size.width >= 360 && availBottom - CGRectGetMinY(usable) >= 480 : usable.size.width >= 560 && availBottom - CGRectGetMinY(usable) >= 280);
        for (UIViewReservedRegion *region in [self.view reservedRegionsOfKind:UIViewReservedRegionKind.divisionRegionKind]) {
            CGRect div = region.frame; if (CGRectIsEmpty(CGRectIntersection(usable, div))) continue;
            sideVoiceControls = !nativeVoiceControls;
            if (!nativeVoiceControls && railInset == 0) { railInset = 84; if (controlsOnLeft) usable.origin.x += railInset; usable.size.width = MAX(0, usable.size.width - railInset); }
            if (div.size.width > div.size.height) {
                verticalLayout = YES; wide = NO;
                foldedControls = usable.size.width >= 360 && CGRectGetMinY(div) - CGRectGetMinY(usable) >= 260 && availBottom - CGRectGetMaxY(div) >= 260;
                if (!foldedControls && composerActive) _segmentedControl.selectedSegmentIndex = 1;
            } else {
                verticalLayout = NO; BOOL rtl = self.view.effectiveUserInterfaceLayoutDirection == UIUserInterfaceLayoutDirectionRightToLeft;
                CGFloat lead = rtl ? CGRectGetMaxX(usable) - CGRectGetMaxX(div) : CGRectGetMinX(div) - CGRectGetMinX(usable), trail = rtl ? CGRectGetMinX(div) - CGRectGetMinX(usable) : CGRectGetMaxX(usable) - CGRectGetMaxX(div);
                bookLayout = lead >= 280 && trail >= 280 && availBottom - CGRectGetMinY(usable) >= 280; wide = bookLayout;
                if (!wide && composerActive) _segmentedControl.selectedSegmentIndex = 1;
            }
            break;
        }
        UIEdgeInsets ins = _conversationContainer.additionalSafeAreaInsets; CGFloat lI = controlsOnLeft ? railInset : 0, rI = controlsOnLeft ? 0 : railInset;
        if (ins.left != lI || ins.right != rI) { ins.left = lI; ins.right = rI; _conversationContainer.additionalSafeAreaInsets = ins; }
    }
#endif
    if (wide == _showingBothPanes && foldedControls == _usingFoldedControls && bookLayout == _usingBookLayout && verticalLayout == _usingVerticalLayout && sideVoiceControls == _usingSideVoiceControls && nativeVoiceControls == _usingNativeVoiceControls && verticalBarEdge == _lastVerticalBarEdge && _segmentIndex == _segmentedControl.selectedSegmentIndex) return;
    UIView *responder = composerActive ? MUFirstResponderInView(_messagesView.viewIfLoaded) : nil;
    _updatingLayout = YES; [self cancelActivePushToTalk];
#if __IPHONE_OS_VERSION_MAX_ALLOWED >= 270100
    if (@available(iOS 27.1, *)) {
        _showingBothPanes = wide; _usingFoldedControls = foldedControls; _usingBookLayout = bookLayout; _usingVerticalLayout = verticalLayout;
        _usingSideVoiceControls = sideVoiceControls; _usingNativeVoiceControls = nativeVoiceControls; _lastVerticalBarEdge = verticalBarEdge;
        [self applyNavigationItemsToViewController:_conversationContainer];
        if (wide || foldedControls) {
            _conversationContainer.navigationItem.titleView = nil; _conversationContainer.navigationItem.title = nil;
            if (verticalBarEdge != UIVerticalBarEdgeUnspecified) { _conversationContainer.navigationItem.rightBarButtonItems = nil; _conversationContainer.navigationItem.rightBarButtonItem = nil; }
        } else { if (composerActive) _segmentedControl.selectedSegmentIndex = 1; [self applyNavigationItemsToViewController:_conversationContainer]; }
        [self updateNativeArrangement];
    }
#endif
    if (wide || foldedControls || _segmentedControl.selectedSegmentIndex == 1) [self clearUnreadMessages];
    _segmentIndex = _segmentedControl.selectedSegmentIndex; _updatingLayout = NO;
    if (responder) { __weak UIView *wr = responder; dispatch_async(dispatch_get_main_queue(), ^{ if (wr.window) [wr becomeFirstResponder]; }); }
}
- (void)updateNativeArrangement {
#if __IPHONE_OS_VERSION_MAX_ALLOWED >= 270100
    if (@available(iOS 27.1, *)) {
        _serverView.voiceControlsInToolbar = _usingNativeVoiceControls; _serverView.voiceControlsAtSide = _usingSideVoiceControls;
        if (_usingSideVoiceControls && !_sideVoiceControls) { _sideVoiceControls = [UIView new]; [self.view addSubview:_sideVoiceControls]; }
        _sideVoiceControls.hidden = !_usingSideVoiceControls; _secondaryView.showsVoiceControls = _usingFoldedControls && !_usingSideVoiceControls && !_usingNativeVoiceControls;
        _serverView.voiceControlsHostView = _usingSideVoiceControls ? _sideVoiceControls : nil; [self layoutSideVoiceControls]; [self updateVoiceToolbar];
        BOOL splitPanes = _showingBothPanes || _usingFoldedControls; _secondaryView.showsPaneTitle = splitPanes; _serverView.showsPaneTitle = splitPanes;
        UISplitArrangement *split = [UISplitArrangement splitArrangement]; split.axes = (_usingFoldedControls || _usingVerticalLayout) ? UIAxisVertical : UIAxisHorizontal;
        for (NSUInteger i = 0; i < 2; i++) {
            BOOL vis = splitPanes || _segmentedControl.selectedSegmentIndex == (NSInteger)i;
            UISplitArrangementViewProperties *p = [UISplitArrangementViewProperties new]; p.layoutPriority = vis ? 1 : 0;
            if (splitPanes) {
                p.width.minimum = [UISplitArrangementDimension absoluteDimension:280]; p.height.minimum = [UISplitArrangementDimension absoluteDimension:240];
                if (i == 0 && !_usingBookLayout && !_usingVerticalLayout) { p.width.preferred = [UISplitArrangementDimension fractionalDimension:0.36]; p.width.maximum = [UISplitArrangementDimension absoluteDimension:420]; }
            } else {
                UISplitArrangementDimension *z = [UISplitArrangementDimension absoluteDimension:0]; p.width.minimum = z; p.height.minimum = z;
                p.width.preferred = vis ? [UISplitArrangementDimension fractionalDimension:1] : z; p.height.preferred = vis ? [UISplitArrangementDimension fractionalDimension:1] : z;
                if (!vis) { p.width.maximum = z; p.height.maximum = z; }
            }
            [split setViewProperties:p forPlacement:i == 0 ? UIArrangementViewControllerViewPlacementPrimary : UIArrangementViewControllerViewPlacementSecondary];
        }
        if (!splitPanes) split.axes = UIAxisHorizontal | UIAxisVertical;
        [(UIArrangementViewController *)_arrangementController updateArrangement:split animated:NO];
    }
#endif
}
- (void)updateVoiceToolbar {
    if (!_conversationContainer) return;
    NSArray *items = _usingNativeVoiceControls ? _serverView.voiceControlBarItems : nil, *cur = _conversationContainer.toolbarItems;
    if (cur != items && ![cur isEqualToArray:items]) _conversationContainer.toolbarItems = items;
    if (self.isToolbarHidden == _usingNativeVoiceControls) [self setToolbarHidden:!_usingNativeVoiceControls animated:NO];
    BOOL ptt = _usingNativeVoiceControls && MLAudio.sharedAudio.transmitType == MLTransmitTypeToggle; CGFloat h = ptt ? [self nativePTTHeight] : 0;
    UIEdgeInsets ins = _conversationContainer.additionalSafeAreaInsets; if (ins.bottom != h) { ins.bottom = h; _conversationContainer.additionalSafeAreaInsets = ins; }
    if (ptt && !_nativePTTHost) { _nativePTTHost = [UIView new]; [self.view addSubview:_nativePTTHost]; }
    _nativePTTHost.hidden = !ptt;
    if (ptt) {
        CGRect area = self.view.safeAreaLayoutGuide.layoutFrame;
        CGFloat bottom = [self keyboardClampedBottom:CGRectGetMaxY(area) inRect:area inset:0 foldOnly:NO composerActive:[_messagesView isComposerFirstResponder]];
#if __IPHONE_OS_VERSION_MAX_ALLOWED >= 270100
        if (@available(iOS 27.1, *)) for (UIViewReservedRegion *region in [self.view reservedRegionsOfKind:UIViewReservedRegionKind.divisionRegionKind]) {
            CGRect div = region.frame; if (div.size.height <= div.size.width) continue;
            if (MUVoiceControlsOnLeft(self.traitCollection, self.view.effectiveUserInterfaceLayoutDirection)) area.size.width = MAX(0, CGRectGetMinX(div) - CGRectGetMinX(area));
            else { CGFloat r = CGRectGetMaxX(area); area.origin.x = MAX(area.origin.x, CGRectGetMaxX(div)); area.size.width = MAX(0, r - area.origin.x); }
        }
#endif
        _nativePTTHost.frame = CGRectMake(area.origin.x, MAX(area.origin.y, bottom - h), area.size.width, h);
        _serverView.voiceControlsHostView = _nativePTTHost; [self.view bringSubviewToFront:_nativePTTHost]; [_serverView layoutVoiceControls];
    } else if (_serverView.voiceControlsHostView == _nativePTTHost) _serverView.voiceControlsHostView = _usingSideVoiceControls ? _sideVoiceControls : nil;
}
- (CGFloat)nativePTTHeight { return ceil(MAX(96, [UIFont preferredFontForTextStyle:UIFontTextStyleHeadline compatibleWithTraitCollection:self.traitCollection].lineHeight + 76)); }
- (void)layoutSideVoiceControls {
    if (!_usingSideVoiceControls || !_sideVoiceControls) return;
    CGRect safe = self.view.safeAreaLayoutGuide.layoutFrame;
    CGFloat bottom = [self keyboardClampedBottom:CGRectGetMaxY(safe) - 8 inRect:safe inset:8 foldOnly:NO composerActive:[_messagesView isComposerFirstResponder]];
    BOOL onLeft = NO;
#if __IPHONE_OS_VERSION_MAX_ALLOWED >= 270100
    if (@available(iOS 27.1, *)) onLeft = MUVoiceControlsOnLeft(self.traitCollection, self.view.effectiveUserInterfaceLayoutDirection);
#endif
    CGRect controls = CGRectMake(onLeft ? CGRectGetMinX(safe) + 10 : CGRectGetMaxX(safe) - 74, MAX(CGRectGetMinY(safe) + 8, bottom - 136), 64, 136);
#if __IPHONE_OS_VERSION_MAX_ALLOWED >= 270100
    if (@available(iOS 27.1, *)) {
        NSArray<UIViewReservedRegion *> *obs = [[self.view reservedRegionsOfKind:UIViewReservedRegionKind.occlusionRegionKind] arrayByAddingObjectsFromArray:[self.view reservedRegionsOfKind:UIViewReservedRegionKind.divisionRegionKind]];
        for (NSUInteger pass = 0; pass < obs.count; pass++) { BOOL moved = NO; for (UIViewReservedRegion *r in obs) if (!CGRectIsEmpty(CGRectIntersection(controls, r.frame))) { controls.origin.y = CGRectGetMinY(r.frame) - 144; moved = YES; } if (!moved) break; }
    }
#endif
    _sideVoiceControls.frame = controls; [self.view bringSubviewToFront:_sideVoiceControls]; [_serverView layoutVoiceControls];
}
- (void)applyNavigationItemsToViewController:(UIViewController *)c {
    c.navigationItem.prompt = _reconnectStatus; c.navigationItem.leftBarButtonItem = _disconnectButton; BOOL showRoute = _showingBothPanes || _usingFoldedControls;
#if __IPHONE_OS_VERSION_MAX_ALLOWED >= 270100
    if (@available(iOS 27.1, *)) {
        BOOL v = self.traitCollection.verticalBarEdge != UIVerticalBarEdgeUnspecified; c.navigationItem.titleView = (v || showRoute) ? nil : _segmentedControl;
        if (v) { c.navigationItem.rightBarButtonItems = nil; c.navigationItem.rightBarButtonItem = _paneButton; } else c.navigationItem.rightBarButtonItems = (showRoute && _routePickerButton) ? @[_routePickerButton] : nil;
        c.navigationItem.additionalOverflowItems = _menuActions;
    } else
#endif
    { c.navigationItem.titleView = showRoute ? nil : _segmentedControl; c.navigationItem.rightBarButtonItems = (showRoute && _routePickerButton) ? @[_menuButton, _routePickerButton] : @[_menuButton]; }
}
- (void)disconnectButtonClicked:(id)sender {
    MUShowConfirmAlert(self.visibleViewController ?: self, NSLocalizedString(@"Disconnect", nil), NSLocalizedString(@"Leave this server?", nil), NSLocalizedString(@"Cancel", nil), NSLocalizedString(@"Disconnect", nil), UIAlertActionStyleDestructive, ^{ [self requestDisconnectWithTitle:nil message:nil]; });
}
- (void)segmentChanged:(id)sender {
    if (_segmentedControl.selectedSegmentIndex == 0) [_messagesView.viewIfLoaded endEditing:YES];
#if __IPHONE_OS_VERSION_MAX_ALLOWED >= 270100
    if (@available(iOS 27.1, *)) [self updateConversationLayout]; else
#endif
    { UIViewController *sel = _segmentedControl.selectedSegmentIndex == 1 ? _messagesView : _serverView; [self applyNavigationItemsToViewController:sel]; [self setViewControllers:@[sel] animated:NO]; }
    if (_segmentedControl.selectedSegmentIndex == 1) [self clearUnreadMessages];
    _segmentIndex = _segmentedControl.selectedSegmentIndex; [self cancelActivePushToTalk];
}
- (void)connection:(MLConnection *)c willReconnectAfterDelay:(NSTimeInterval)d attempt:(NSUInteger)a { _reconnectStatus = [NSString stringWithFormat:NSLocalizedString(@"Reconnecting… (attempt %lu)", nil), (unsigned long)a]; self.topViewController.navigationItem.prompt = _reconnectStatus; [_messagesView setConnectionReconnecting:YES]; [self cancelActivePushToTalk]; }
- (void)connectionDidRestoreSession:(MLConnection *)c { _reconnectStatus = nil; self.topViewController.navigationItem.prompt = nil; [_messagesView resetRecipientAfterReconnect]; [_serverView refreshVoiceControls]; [MLAudio.sharedAudio resumeIfNeeded]; }
- (void)requestDisconnectWithTitle:(NSString *)t message:(NSString *)m { if (self.disconnectHandler) self.disconnectHandler(t, m); else [MUConnectionController.sharedController disconnectFromServer]; }
- (void)showNotice:(NSString *)m { [MUNotificationController.sharedController addNotification:m fromViewController:self]; }
- (void)handleRemovedUser:(MLUser *)u model:(MLServerModel *)m actor:(MLUser *)a reason:(NSString *)r title:(NSString *)t format:(NSString *)fmt {
    if (u == m.connectedUser) [self requestDisconnectWithTitle:t message:[NSString stringWithFormat:fmt, a.userName.length ? a.userName : NSLocalizedString(@"Server", nil), r.length ? r : NSLocalizedString(@"(No reason)", nil)]];
}
- (void)serverModel:(MLServerModel *)m userKicked:(MLUser *)u byUser:(MLUser *)a forReason:(NSString *)r { [self handleRemovedUser:u model:m actor:a reason:r title:NSLocalizedString(@"You were kicked", nil) format:NSLocalizedString(@"Kicked by %@ for reason: \"%@\"", @"Kicked by user for reason")]; }
- (void)serverModel:(MLServerModel *)m userBanned:(MLUser *)u byUser:(MLUser *)a forReason:(NSString *)r { [self handleRemovedUser:u model:m actor:a reason:r title:NSLocalizedString(@"You were banned", nil) format:NSLocalizedString(@"Banned by %@ for reason: \"%@\"", nil)]; }
- (void)serverModel:(MLServerModel *)m permissionDenied:(MLPermission)p forUser:(MLUser *)u inChannel:(MLChannel *)ch { [self showNotice:NSLocalizedString(@"Permission denied", nil)]; }
- (void)serverModelInvalidChannelNameError:(MLServerModel *)m { [self showNotice:NSLocalizedString(@"Invalid channel name", nil)]; }
- (void)serverModelModifySuperUserError:(MLServerModel *)m { [self showNotice:NSLocalizedString(@"Cannot modify SuperUser", nil)]; }
- (void)serverModelTextMessageTooLongError:(MLServerModel *)m { [self showNotice:NSLocalizedString(@"Message too long", nil)]; }
- (void)serverModelTemporaryChannelError:(MLServerModel *)m { [self showNotice:NSLocalizedString(@"Not permitted in temporary channel", nil)]; }
- (void)serverModelChannelFullError:(MLServerModel *)m { [self showNotice:NSLocalizedString(@"Channel is full", nil)]; }
- (void)serverModel:(MLServerModel *)m missingCertificateErrorForUser:(MLUser *)u { [self showNotice:u ? NSLocalizedString(@"Missing certificate for user", nil) : NSLocalizedString(@"Missing certificate", nil)]; }
- (void)serverModel:(MLServerModel *)m invalidUsernameErrorForName:(NSString *)n { [self showNotice:n.length ? [NSString stringWithFormat:NSLocalizedString(@"Invalid username: %@", nil), n] : NSLocalizedString(@"Invalid username", nil)]; }
- (void)serverModel:(MLServerModel *)m permissionDeniedForReason:(NSString *)r { [self showNotice:r.length ? [NSString stringWithFormat:NSLocalizedString(@"Permission denied: %@", @"Permission denied with reason"), r] : NSLocalizedString(@"Permission denied", nil)]; }
- (void)openDirectMessageForUser:(MLUser *)u {
    if (!u || u == _model.connectedUser) return;
    if (!_showingBothPanes && !_usingFoldedControls && _segmentedControl.selectedSegmentIndex != 1) { _segmentedControl.selectedSegmentIndex = 1; [self segmentChanged:nil]; }
    [_messagesView startDirectMessageWithUser:u]; dispatch_async(dispatch_get_main_queue(), ^{ [self->_messagesView startDirectMessageWithUser:u]; });
}
- (void)mutedSpeechDetected:(NSNotification *)n {
    MLUser *me = _model.connectedUser; if (!self.viewIfLoaded.window || !me || !me.isSelfMuted || me.isSelfDeafened || me.isMuted || me.isSuppressed) return;
    if (!_mutedSpeechToast) {
        UIButtonConfiguration *cfg;
#if __IPHONE_OS_VERSION_MAX_ALLOWED >= 260000
        if (@available(iOS 26.0, *)) cfg = [UIButtonConfiguration glassButtonConfiguration]; else
#endif
        { cfg = [UIButtonConfiguration plainButtonConfiguration]; cfg.background.visualEffect = [UIBlurEffect effectWithStyle:UIBlurEffectStyleSystemThickMaterial]; }
        cfg.cornerStyle = UIButtonConfigurationCornerStyleCapsule; cfg.baseForegroundColor = UIColor.labelColor; cfg.image = [UIImage systemImageNamed:@"mic.slash.fill"];
        cfg.preferredSymbolConfigurationForImage = [UIImageSymbolConfiguration configurationWithPointSize:15 weight:UIImageSymbolWeightSemibold];
        cfg.imageColorTransformer = ^UIColor *(UIColor *c) { return UIColor.systemRedColor; }; cfg.imagePadding = 8; cfg.contentInsets = NSDirectionalEdgeInsetsMake(10, 16, 10, 16);
        cfg.title = NSLocalizedString(@"You are muted — tap to unmute", nil); cfg.titleLineBreakMode = NSLineBreakByWordWrapping;
        cfg.titleTextAttributesTransformer = ^NSDictionary *(NSDictionary *a) { NSMutableDictionary *d = [a mutableCopy]; d[NSFontAttributeName] = [UIFont preferredFontForTextStyle:UIFontTextStyleSubheadline]; return d; };
        UIButton *toast = [UIButton buttonWithConfiguration:cfg primaryAction:nil]; toast.translatesAutoresizingMaskIntoConstraints = NO; toast.alpha = 0; toast.hidden = YES;
        [toast addTarget:self action:@selector(handleMutedSpeechToastTap:) forControlEvents:UIControlEventTouchUpInside]; [self.view addSubview:toast]; UILayoutGuide *safe = self.view.safeAreaLayoutGuide;
        [NSLayoutConstraint activateConstraints:@[[toast.topAnchor constraintEqualToAnchor:safe.topAnchor constant:8], [toast.centerXAnchor constraintEqualToAnchor:safe.centerXAnchor], [toast.leadingAnchor constraintGreaterThanOrEqualToAnchor:safe.leadingAnchor constant:16], [toast.trailingAnchor constraintLessThanOrEqualToAnchor:safe.trailingAnchor constant:-16]]];
        _mutedSpeechToast = toast;
    }
    [self.view bringSubviewToFront:_mutedSpeechToast];
    if (_mutedSpeechToast.hidden || _mutedSpeechToast.alpha < 0.05) { _mutedSpeechToast.transform = CGAffineTransformMakeScale(0.92, 0.92); _mutedSpeechToast.hidden = NO; }
    [UIView animateWithDuration:0.32 delay:0 usingSpringWithDamping:0.78 initialSpringVelocity:0.6 options:UIViewAnimationOptionAllowUserInteraction | UIViewAnimationOptionBeginFromCurrentState animations:^{ self->_mutedSpeechToast.alpha = 1.0; self->_mutedSpeechToast.transform = CGAffineTransformIdentity; } completion:nil];
    UIAccessibilityPostNotification(UIAccessibilityAnnouncementNotification, NSLocalizedString(@"You are muted — tap to unmute", nil));
    NSUInteger gen = ++_mutedSpeechToastGeneration; __weak MUServerRootViewController *ws = self;
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(3.5 * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{ MUServerRootViewController *c = ws; if (c && c->_mutedSpeechToastGeneration == gen) [c dismissMutedSpeechToastAnimated:YES]; });
}
- (void)handleMutedSpeechToastTap:(id)sender { [_serverView toggleMicrophone:sender]; [self dismissMutedSpeechToastAnimated:YES]; }
- (void)dismissMutedSpeechToastAnimated:(BOOL)animated {
    if (!_mutedSpeechToast || _mutedSpeechToast.hidden) return;
    ++_mutedSpeechToastGeneration;
    void (^hide)(void) = ^{ self->_mutedSpeechToast.alpha = 0; self->_mutedSpeechToast.transform = CGAffineTransformMakeScale(0.95, 0.95); };
    void (^done)(BOOL) = ^(BOOL f) { if (self->_mutedSpeechToast.alpha < 0.01) { self->_mutedSpeechToast.hidden = YES; self->_mutedSpeechToast.transform = CGAffineTransformIdentity; } };
    if (animated) [UIView animateWithDuration:0.2 delay:0 options:UIViewAnimationOptionBeginFromCurrentState animations:hide completion:done]; else { hide(); done(YES); }
}
- (void)serverModel:(MLServerModel *)m userSelfMuteDeafenStateChanged:(MLUser *)u { if (u == m.connectedUser && !u.isSelfMuted) [self dismissMutedSpeechToastAnimated:YES]; }
- (void)serverModel:(MLServerModel *)m textMessageReceived:(MLTextMessage *)msg fromUser:(MLUser *)u { if (!_showingBothPanes && !_usingFoldedControls && _segmentedControl.selectedSegmentIndex != 1) { _unreadMessages++; [self updateUnreadMessageCount]; } }
- (void)updateUnreadMessageCount {
    NSString *t = NSLocalizedString(@"Messages", nil);
    if (_unreadMessages) t = [NSString stringWithFormat:@"%@ (%@)", t, _unreadMessages > 99 ? @"99+" : [NSString stringWithFormat:@"%ld", (long)_unreadMessages]];
    [_segmentedControl setTitle:t forSegmentAtIndex:1];
}
- (NSArray<UIMenuElement *> *)serverMenuActions {
    MLUser *cu = _model.connectedUser; BOOL inMsg = _showingBothPanes || _usingFoldedControls || _segmentedControl.selectedSegmentIndex == 1; __weak MUServerRootViewController *ws = self;
    NSMutableArray<UIMenuElement *> *actions = [NSMutableArray array];
    NSArray *methods = @[@"vad", @"ptt", @"continuous"], *titles = @[NSLocalizedString(@"Voice Activated", nil), NSLocalizedString(@"Push-to-talk", nil), NSLocalizedString(@"Continuous", nil)], *syms = @[@"waveform", @"hand.tap", @"mic.fill"];
    NSString *cur = [NSUserDefaults.standardUserDefaults stringForKey:@"AudioTransmitMethod"] ?: @"vad"; NSMutableArray *modes = [NSMutableArray arrayWithCapacity:3];
    for (NSUInteger i = 0; i < 3; i++) { NSString *m = methods[i]; UIAction *a = [UIAction actionWithTitle:titles[i] image:[UIImage systemImageNamed:syms[i]] identifier:m handler:^(UIAction *act) { [(MUApplicationDelegate *)UIApplication.sharedApplication.delegate setAudioTransmitMethod:m]; }]; a.state = [m isEqualToString:cur] ? UIMenuElementStateOn : UIMenuElementStateOff; [modes addObject:a]; }
    [actions addObject:[UIMenu menuWithTitle:NSLocalizedString(@"Transmission", nil) image:[UIImage systemImageNamed:@"mic"] identifier:nil options:UIMenuOptionsSingleSelection children:modes]];
    [actions addObject:MUMakeAction(NSLocalizedString(@"Access Tokens", nil), @"key", 0, UIMenuElementStateOff, ^{ MUServerRootViewController *c = ws; if (c) MUPresentFormSheet(c, [[MUAccessTokenViewController alloc] initWithServerModel:c->_model]); })];
    if (_showingBothPanes || _usingFoldedControls || !inMsg) [actions addObject:MUMakeAction(NSLocalizedString(@"Certificates", nil), @"checkmark.seal", 0, UIMenuElementStateOff, ^{ MUServerRootViewController *c = ws; if (!c) return; MUCertificateViewController *cv = [[MUCertificateViewController alloc] initWithCertificates:c->_model.serverCertificates]; cv.navigationItem.leftBarButtonItem = [[UIBarButtonItem alloc] initWithBarButtonSystemItem:UIBarButtonSystemItemDone target:c action:@selector(childDoneButton:)]; MUPresentFormSheet(c, cv); })];
    if (cu && !cu.isAuthenticated) [actions addObject:MUMakeAction(NSLocalizedString(@"Self-Register", nil), @"person.crop.circle.badge.checkmark", 0, UIMenuElementStateOff, ^{
        MUServerRootViewController *c = ws; if (!c) return;
        NSString *msg = [NSString stringWithFormat:NSLocalizedString(@"You are about to register yourself on this server. "
                                                                     @"This cannot be undone, and your username cannot be changed once this is done. "
                                                                     @"You will forever be known as '%@' on this server.\n\n"
                                                                     @"Are you sure you want to register yourself?", @"Self-registration with given username"), cu.userName];
        MUShowConfirmAlert(c, NSLocalizedString(@"User Registration", nil), msg, NSLocalizedString(@"No", nil), NSLocalizedString(@"Yes", nil), UIAlertActionStyleDefault, ^{ [c->_model registerConnectedUser]; });
    })];
    if (inMsg) [actions addObject:MUMakeAction(NSLocalizedString(@"Clear Messages", nil), @"trash", 0, UIMenuElementStateOff, ^{ MUServerRootViewController *c = ws; if (c) [c->_messagesView clearAllMessages]; })];
    if (_connection.connected && (_connection.udpPackets > 0 || _connection.tcpPackets > 0)) {
        BOOL udp = _connection.udpActive && _connection.udpPackets > 0;
        UIAction *ping = [UIAction actionWithTitle:[NSString stringWithFormat:udp ? @"UDP · %.0f ms" : @"TCP · %.0f ms", udp ? _connection.udpPingAverage : _connection.tcpPingAverage] image:[UIImage systemImageNamed:@"network"] identifier:@"connection_ping_status" handler:^(__kindof UIAction *a) {}];
        ping.attributes = UIMenuElementAttributesDisabled; if (udp && _connection.tcpPackets > 0) ping.subtitle = [NSString stringWithFormat:@"TCP · %.0f ms", _connection.tcpPingAverage];
        [actions addObject:[UIMenu menuWithTitle:@"" image:nil identifier:nil options:UIMenuOptionsDisplayInline children:@[ping]]];
    }
    return actions;
}
- (void)childDoneButton:(id)sender { [self.presentedViewController dismissViewControllerAnimated:YES completion:nil]; }
static BOOL MUIsEditingTextInWindow(UIWindow *w) { UIView *r = MUFirstResponderInView(w); return r && ([r conformsToProtocol:@protocol(UITextInput)] || [r isKindOfClass:UITextField.class] || [r isKindOfClass:UITextView.class]); }
- (BOOL)canBecomeFirstResponder { return YES; }
- (NSArray<UIKeyCommand *> *)keyCommands {
    return @[[UIKeyCommand commandWithTitle:NSLocalizedString(@"Toggle Mute", nil) image:nil action:@selector(toggleMuteKeyCommand:) input:@"m" modifierFlags:UIKeyModifierCommand propertyList:nil],
             [UIKeyCommand commandWithTitle:NSLocalizedString(@"Toggle Deafen", nil) image:nil action:@selector(toggleDeafenKeyCommand:) input:@"d" modifierFlags:UIKeyModifierCommand | UIKeyModifierShift propertyList:nil]];
}
- (void)toggleMuteKeyCommand:(id)sender { [_serverView toggleMicrophone:sender]; }
- (void)toggleDeafenKeyCommand:(id)sender { [_serverView toggleSpeaker:sender]; }
- (BOOL)containsSpacebarPress:(NSSet<UIPress *> *)presses unmodifiedOnly:(BOOL)unmod {
    for (UIPress *p in presses) { UIKey *k = p.key; if (k && k.keyCode == UIKeyboardHIDUsageKeyboardSpacebar && (!unmod || !(k.modifierFlags & (UIKeyModifierCommand | UIKeyModifierControl | UIKeyModifierAlternate)))) return YES; }
    return NO;
}
- (BOOL)releaseSpacebarPTT:(NSSet<UIPress *> *)p { if (!_spacebarPTTActive || ![self containsSpacebarPress:p unmodifiedOnly:NO]) return NO; _spacebarPTTActive = NO; [_serverView cancelPushToTalk]; return YES; }
- (void)pressesBegan:(NSSet<UIPress *> *)p withEvent:(UIPressesEvent *)e { if (MLAudio.sharedAudio.transmitType == MLTransmitTypeToggle && !MUIsEditingTextInWindow(self.viewIfLoaded.window) && [self containsSpacebarPress:p unmodifiedOnly:YES]) { _spacebarPTTActive = YES; [_serverView beginPushToTalk]; return; } [super pressesBegan:p withEvent:e]; }
- (void)pressesEnded:(NSSet<UIPress *> *)p withEvent:(UIPressesEvent *)e { if (![self releaseSpacebarPTT:p]) [super pressesEnded:p withEvent:e]; }
- (void)pressesCancelled:(NSSet<UIPress *> *)p withEvent:(UIPressesEvent *)e { if (![self releaseSpacebarPTT:p]) [super pressesCancelled:p withEvent:e]; }
@end
