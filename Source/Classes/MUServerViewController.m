// Use of this source code is governed by the BSD-style license in LICENSE.
#import "MUServerViewController.h"
#import "MUUserStateAcessoryView.h"
#import "MUNotificationController.h"
#import "MUImage.h"
#import "MUImageViewController.h"
#import "MUInterface.h"
#import "MUDatabase.h"
#import "MUServerTableViewCell.h"
#import "MUApplicationDelegate.h"
#import <AVFAudio/AVFAudio.h>
#import <AVKit/AVKit.h>
#import "MLClient.h"

@interface MUUserStateAcessoryView (Reuse)
+ (UIView *)updateView:(UIView *)existing forUser:(MLUser *)user;
@end
typedef NS_ENUM(NSUInteger, MUFontSlot) { MUFontTitle2, MUFontTitle2Bold, MUFontCaption1, MUFontSubheadline, MUFontFootnoteBold, MUFontBody, MUFontBodyBold, MUFontHeadline, MUFontHeadlineBold, MUFontSlotCount };
static UIFont *MUServerFont(MUFontSlot slot, UITraitCollection *traits) {
    static UIContentSizeCategory sCat; static UIFont *sFonts[MUFontSlotCount];
    UIContentSizeCategory cat = traits.preferredContentSizeCategory ?: UIContentSizeCategoryLarge;
    if (![cat isEqualToString:sCat]) { sCat = cat; for (NSUInteger i = 0; i < MUFontSlotCount; i++) sFonts[i] = nil; }
    if (!sFonts[slot]) {
        UIFontTextStyle st[MUFontSlotCount] = {UIFontTextStyleTitle2, UIFontTextStyleTitle2, UIFontTextStyleCaption1, UIFontTextStyleSubheadline, UIFontTextStyleFootnote, UIFontTextStyleBody, UIFontTextStyleBody, UIFontTextStyleHeadline, UIFontTextStyleHeadline};
        BOOL bold = slot == MUFontTitle2Bold || slot == MUFontFootnoteBold || slot == MUFontBodyBold || slot == MUFontHeadlineBold;
        UIFont *f = [UIFont preferredFontForTextStyle:st[slot] compatibleWithTraitCollection:traits];
        sFonts[slot] = bold ? [UIFont fontWithDescriptor:[f.fontDescriptor fontDescriptorWithSymbolicTraits:f.fontDescriptor.symbolicTraits | UIFontDescriptorTraitBold] size:0] : f;
    }
    return sFonts[slot];
}
@interface MUChannelAccessoryView : UIView
- (void)configureCount:(NSUInteger)count current:(BOOL)current font:(UIFont *)font;
@end
@implementation MUChannelAccessoryView { UIImageView *_check; UILabel *_count; NSUInteger _lastCount; BOOL _lastCurrent, _hasState; UIFont *_lastFont; }
- (instancetype)init {
    if ((self = [super initWithFrame:CGRectZero])) {
        static UIImage *img; static dispatch_once_t o; dispatch_once(&o, ^{ img = [UIImage systemImageNamed:@"checkmark.circle.fill"]; });
        self.accessibilityElementsHidden = YES; _check = [[UIImageView alloc] initWithImage:img]; _check.tintColor = UIColor.labelColor; _check.contentMode = UIViewContentModeScaleAspectFit;
        _count = MUMakeLabel(1, NSTextAlignmentRight, UIColor.secondaryLabelColor, NO); [self addSubview:_check]; [self addSubview:_count];
    }
    return self;
}
- (void)configureCount:(NSUInteger)count current:(BOOL)cur font:(UIFont *)font {
    if (_hasState && _lastCount == count && _lastCurrent == cur && _lastFont == font) return;
    _hasState = YES; _lastCount = count; _lastCurrent = cur; _lastFont = font; _check.hidden = !cur; _count.font = font; _count.text = [NSString stringWithFormat:@"%lu", (unsigned long)count];
    CGSize ts = [_count sizeThatFits:CGSizeMake(CGFLOAT_MAX, CGFLOAT_MAX)]; CGFloat tw = ceil(ts.width), th = ceil(ts.height), h = MAX(th, cur ? 18 : 0);
    self.frame = CGRectMake(0, 0, tw + (cur ? 26 : 0), h);
    if (cur) _check.frame = CGRectMake(0, floor((h - 18) * 0.5), 18, 18);
    _count.frame = CGRectMake(cur ? 26 : 0, floor((h - th) * 0.5), tw, th);
}
@end
@interface MUChannelNavigationItem : NSObject { id _object; NSInteger _indentLevel; }
+ (MUChannelNavigationItem *)navigationItemWithObject:(id)obj indentLevel:(NSInteger)lvl;
- (id)object;
- (NSInteger)indentLevel;
@end
@implementation MUChannelNavigationItem
+ (MUChannelNavigationItem *)navigationItemWithObject:(id)obj indentLevel:(NSInteger)lvl { MUChannelNavigationItem *it = [MUChannelNavigationItem new]; it->_object = obj; it->_indentLevel = lvl; return it; }
- (id)object { return _object; }
- (NSInteger)indentLevel { return _indentLevel; }
@end
@interface MUServerViewController () <AVRoutePickerViewDelegate> {
    MLServerModel *_serverModel; NSMutableArray *_modelItems; NSMutableDictionary *_userIndexMap;
    BOOL _pttState, _viewIsVisible, _speakerShowingRoutePicker, _routePickerPresentingSheet, _routePickerSawExtraWindow, _routePickerSawSceneDeactivate, _modelRefreshScheduled, _needsForegroundRefresh;
    CGSize _lastPaneSize, _lastVoiceHostSize; __weak UIView *_voiceControlsHostView;
    UIButton *_talkButton, *_microphoneButton, *_speakerButton; UIStackView *_muteControls;
    AVRoutePickerView *_routePickerView; UILongPressGestureRecognizer *_speakerLongPressGesture;
    NSTimer *_routePickerWatchTimer; NSArray *_routeTokens; CFTimeInterval _routePickerPresentedAt;
    __weak UIViewController *_routePickerBaselinePresentedVC, *_routePickerObservedPresentedVC;
    NSUInteger _routePickerBaselineWindowCount, _pendingCommentSession, _pendingAvatarSession;
    UIVisualEffectView *_voiceDock; UILabel *_voiceStatusLabel, *_paneTitleLabel, *_serverNameLabel, *_channelTitleLabel, *_channelMetaLabel;
    UIView *_channelHeader; NSInteger _maximumIndent; NSArray<UIBarButtonItem *> *_voiceControlBarItems;
    NSMutableDictionary<NSString *, NSNumber *> *_savedVolumes; NSString *_savedVolumesServerKey;
    __weak UIAlertController *_pendingCommentAlert; void (^_pendingAvatarCompletion)(NSArray<UIImage *> *);
}
- (NSInteger)indexForUser:(MLUser *)user;
- (void)rebuildModelArrayFromChannel:(MLChannel *)channel;
@end
@implementation MUServerViewController
@synthesize voiceControlsHostView = _voiceControlsHostView, speakerShowingRoutePicker = _speakerShowingRoutePicker;
- (id)initWithServerModel:(MLServerModel *)serverModel { if ((self = [super initWithStyle:UITableViewStylePlain])) { _serverModel = serverModel; [_serverModel addDelegate:self]; } return self; }
- (void)dealloc { [self stopMonitoringRoutePickerDismissal]; [NSNotificationCenter.defaultCenter removeObserver:self]; [_serverModel removeDelegate:self]; }
- (void)viewDidLoad {
    [super viewDidLoad];
    self.tableView.backgroundColor = UIColor.systemBackgroundColor; self.tableView.separatorColor = UIColor.separatorColor;
    self.tableView.rowHeight = UITableViewAutomaticDimension; self.tableView.estimatedRowHeight = 56; self.tableView.selfSizingInvalidation = UITableViewSelfSizingInvalidationEnabledIncludingConstraints;
    _channelHeader = [UIView new];
    _paneTitleLabel = MUMakeLabel(0, NSTextAlignmentNatural, nil, !_showsPaneTitle); _paneTitleLabel.text = NSLocalizedString(@"Server", nil); _paneTitleLabel.accessibilityTraits = UIAccessibilityTraitHeader;
    _serverNameLabel = MUMakeLabel(0, NSTextAlignmentNatural, UIColor.secondaryLabelColor, NO);
    _channelTitleLabel = MUMakeLabel(0, NSTextAlignmentNatural, UIColor.labelColor, NO); _channelMetaLabel = MUMakeLabel(0, NSTextAlignmentNatural, UIColor.secondaryLabelColor, NO);
    NSArray<UILabel *> *labels = @[_paneTitleLabel, _serverNameLabel, _channelTitleLabel, _channelMetaLabel];
    for (UILabel *l in labels) l.adjustsFontForContentSizeCategory = YES;
    UIStackView *summary = [[UIStackView alloc] initWithArrangedSubviews:labels]; summary.axis = UILayoutConstraintAxisVertical; summary.spacing = 6; summary.translatesAutoresizingMaskIntoConstraints = NO;
    [_channelHeader addSubview:summary]; NSLayoutConstraint *sb = [summary.bottomAnchor constraintEqualToAnchor:_channelHeader.bottomAnchor constant:-16]; sb.priority = UILayoutPriorityRequired - 1;
    [NSLayoutConstraint activateConstraints:@[[summary.leadingAnchor constraintEqualToAnchor:_channelHeader.safeAreaLayoutGuide.leadingAnchor constant:20], [summary.trailingAnchor constraintEqualToAnchor:_channelHeader.safeAreaLayoutGuide.trailingAnchor constant:-20], [summary.topAnchor constraintEqualToAnchor:_channelHeader.topAnchor constant:16], sb]];
    [self updateChannelSummary]; [self resizeChannelHeader];
    [self registerForTraitChanges:@[UITraitPreferredContentSizeCategory.class] withHandler:^(__kindof MUServerViewController *c, UITraitCollection *p) { [c updateChannelSummary]; [c.tableView reloadData]; if (c.view.window) { [c removeVoiceDock]; [c installVoiceDock]; } }];
}
- (void)viewWillAppear:(BOOL)animated { [super viewWillAppear:animated]; _modelRefreshScheduled = NO; [self rebuildModelArrayFromChannel:_serverModel.rootChannel]; [self.tableView reloadData]; [self updateChannelSummary]; }
- (void)viewDidAppear:(BOOL)animated {
    [super viewDidAppear:animated]; _viewIsVisible = YES; [self layoutVoiceControls]; NSNotificationCenter *nc = NSNotificationCenter.defaultCenter;
    for (NSNotificationName n in @[UISceneWillDeactivateNotification, UIApplicationWillEnterForegroundNotification, MLAudioDidRestartNotification, MUAudioTransmissionModeDidChangeNotification]) [nc removeObserver:self name:n object:nil];
    [nc addObserver:self selector:@selector(appDidEnterBackground:) name:UISceneWillDeactivateNotification object:self.view.window.windowScene];
    [nc addObserver:self selector:@selector(appWillEnterForeground:) name:UIApplicationWillEnterForegroundNotification object:nil];
    [nc addObserver:self selector:@selector(audioSettingsUpdated:) name:MLAudioDidRestartNotification object:nil];
    [nc addObserver:self selector:@selector(audioSettingsUpdated:) name:MUAudioTransmissionModeDidChangeNotification object:nil];
}
- (void)viewDidLayoutSubviews {
    [super viewDidLayoutSubviews]; CGSize sz = self.view.bounds.size;
    if (!CGSizeEqualToSize(sz, _lastPaneSize)) { BOOL wasCol = _lastPaneSize.width < 1 || _lastPaneSize.height < 1; _lastPaneSize = sz; if (_pttState) [self talkOff:_talkButton]; if (wasCol && _viewIsVisible) [self scheduleModelRefresh]; }
    [self layoutVoiceControls]; [self resizeChannelHeader];
    CGFloat b = _voiceDock && !_voiceControlsHostView ? ceil(_voiceDock.bounds.size.height) + 12 : 0;
    if (self.tableView.contentInset.bottom != b) { UIEdgeInsets ins = self.tableView.contentInset; ins.bottom = b; self.tableView.contentInset = ins; self.tableView.verticalScrollIndicatorInsets = UIEdgeInsetsMake(0, 0, b, 0); }
}
- (void)resizeChannelHeader {
    CGFloat w = self.tableView.bounds.size.width; if (w < 1) return;
    CGFloat cw = MAX(1, w - _channelHeader.safeAreaInsets.left - _channelHeader.safeAreaInsets.right - 40), h = 32; NSUInteger vis = 0;
    UILabel *ls[4] = {_paneTitleLabel, _serverNameLabel, _channelTitleLabel, _channelMetaLabel};
    for (int i = 0; i < 4; i++) if (!ls[i].hidden) { vis++; h += ceil([ls[i] sizeThatFits:CGSizeMake(cw, CGFLOAT_MAX)].height); }
    if (vis > 1) h += (vis - 1) * 6;
    CGRect frame = CGRectMake(0, 0, w, h); BOOL ch = !CGRectEqualToRect(_channelHeader.frame, frame);
    if (ch) _channelHeader.frame = frame; if (ch || self.tableView.tableHeaderView != _channelHeader) self.tableView.tableHeaderView = _channelHeader;
}
- (void)setShowsPaneTitle:(BOOL)v { if (_showsPaneTitle != v) { _showsPaneTitle = v; _paneTitleLabel.hidden = !v; [self.viewIfLoaded setNeedsLayout]; } }
- (void)updateChannelSummary {
    if (!self.isViewLoaded) return;
    MLChannel *ch = _serverModel.connectedUser.channel ?: _serverModel.rootChannel;
    _paneTitleLabel.font = MUServerFont(MUFontTitle2, self.traitCollection);
    _serverNameLabel.text = _serverModel.hostname.length ? _serverModel.hostname : NSLocalizedString(@"Current Channel", nil); _serverNameLabel.font = MUServerFont(MUFontCaption1, self.traitCollection);
    _channelTitleLabel.text = ch.channelName; _channelTitleLabel.font = MUServerFont(MUFontTitle2Bold, self.traitCollection);
    NSString *members = ch.users.count == 1 ? NSLocalizedString(@"1 member", nil) : [NSString stringWithFormat:NSLocalizedString(@"%lu members", nil), (unsigned long)ch.users.count];
    _channelMetaLabel.text = [NSString stringWithFormat:@"%@ · %@", members, [self transmissionModeTitle]]; _channelMetaLabel.font = MUServerFont(MUFontSubheadline, self.traitCollection);
    [self.view setNeedsLayout];
}
- (NSString *)transmissionModeTitle { switch (MLAudio.sharedAudio.transmitType) { case MLTransmitTypeToggle: return NSLocalizedString(@"Push-to-talk", nil); case MLTransmitTypeContinuous: return NSLocalizedString(@"Continuous", nil); default: return NSLocalizedString(@"Voice Activated", nil); } }
- (void)setVoiceControlsHostView:(UIView *)h { if (_voiceControlsHostView != h) { [self removeVoiceDock]; _voiceControlsHostView = h; [self layoutVoiceControls]; [self.viewIfLoaded setNeedsLayout]; } }
- (void)layoutVoiceControls {
    if (_voiceControlsInToolbar && !_voiceControlsHostView) { if (_voiceDock) [self removeVoiceDock]; return; }
    UIView *host = _voiceControlsHostView ?: self.viewIfLoaded.superview; BOOL side = (_voiceControlsAtSide || _voiceControlsInToolbar) && _voiceControlsHostView.window;
    if ((!side && (!_viewIsVisible || ![self hasVisibleChannelPane])) || CGRectIsEmpty(host.bounds)) { if (_voiceDock) [self removeVoiceDock]; return; }
    if (!CGSizeEqualToSize(host.bounds.size, _lastVoiceHostSize)) { _lastVoiceHostSize = host.bounds.size; if (_pttState) [self talkOff:_talkButton]; }
    if (_voiceDock && _voiceDock.superview != host) [self removeVoiceDock];
    if (!_voiceDock) [self installVoiceDock];
}
- (CGFloat)voiceControlsContentHeight { return _voiceDock ? ceil([_voiceDock systemLayoutSizeFittingSize:UILayoutFittingCompressedSize].height) : 0; }
- (void)setVoiceControlsAtSide:(BOOL)v { if (_voiceControlsAtSide != v) { _voiceControlsAtSide = v; [self removeVoiceDock]; [self layoutVoiceControls]; [self.viewIfLoaded setNeedsLayout]; } }
- (void)installVoiceDock {
    BOOL ptt = MLAudio.sharedAudio.transmitType == MLTransmitTypeToggle;
    if (_voiceControlsInToolbar && (!_voiceControlsHostView || !ptt)) return;
    UIView *host = _voiceControlsHostView ?: self.view.superview;
    if (_voiceDock || !host.window || (!_voiceControlsAtSide && !_voiceControlsInToolbar && CGRectIsEmpty(self.view.bounds)) || CGRectIsEmpty(host.bounds)) return;
    UIVisualEffect *effect = [UIBlurEffect effectWithStyle:UIBlurEffectStyleSystemMaterial]; BOOL glass = NO;
#if __IPHONE_OS_VERSION_MAX_ALLOWED >= 260000
    if (@available(iOS 26.0, *)) { UIGlassContainerEffect *g = [UIGlassContainerEffect new]; g.spacing = 12; effect = g; glass = YES; }
#endif
    _voiceDock = [[UIVisualEffectView alloc] initWithEffect:effect]; _voiceDock.translatesAutoresizingMaskIntoConstraints = NO;
    if (!glass) { _voiceDock.layer.cornerRadius = 24; _voiceDock.clipsToBounds = YES; }
    _voiceDock.traitOverrides.preferredContentSizeCategory = self.traitCollection.preferredContentSizeCategory;
    _voiceStatusLabel = MUMakeLabel(0, NSTextAlignmentCenter, UIColor.secondaryLabelColor, NO); _voiceStatusLabel.font = MUServerFont(MUFontFootnoteBold, self.traitCollection); _voiceStatusLabel.adjustsFontForContentSizeCategory = YES;
    UIView *statusRow = [UIView new]; statusRow.hidden = _voiceControlsAtSide || _voiceControlsInToolbar; [statusRow addSubview:_voiceStatusLabel]; MUPinEdges(_voiceStatusLabel, statusRow, UIEdgeInsetsZero);
    UIStackView *stack = [[UIStackView alloc] initWithArrangedSubviews:@[statusRow]]; stack.axis = UILayoutConstraintAxisVertical; stack.alignment = ptt ? UIStackViewAlignmentFill : UIStackViewAlignmentCenter; stack.spacing = 12; [_voiceDock.contentView addSubview:stack];
    if (ptt) {
        _talkButton = [UIButton buttonWithType:UIButtonTypeSystem];
        UIButtonConfiguration *cfg = MUMakeCapsuleButtonConfig(NO, nil, UIColor.labelColor, @"mic.fill", _voiceControlsAtSide ? 20 : 22, UIImageSymbolWeightMedium, _voiceControlsAtSide ? NSDirectionalEdgeInsetsMake(10, 8, 10, 8) : NSDirectionalEdgeInsetsMake(16, 16, 16, 16));
        cfg.title = _voiceControlsAtSide ? nil : NSLocalizedString(@"Hold to speak", nil); cfg.imagePadding = _voiceControlsAtSide ? 0 : 10; cfg.titleLineBreakMode = NSLineBreakByWordWrapping;
        UIFont *tf = MUServerFont(MUFontHeadline, self.traitCollection);
        cfg.titleTextAttributesTransformer = ^NSDictionary *(NSDictionary *a) { NSMutableDictionary *u = [a mutableCopy]; u[NSFontAttributeName] = tf; return u; };
        _talkButton.configuration = cfg; _talkButton.accessibilityLabel = NSLocalizedString(@"Push to Talk", nil); _talkButton.accessibilityHint = NSLocalizedString(@"Hold to speak", nil);
        __weak MUServerViewController *ws = self;
        _talkButton.configurationUpdateHandler = ^(UIButton *b) {
            MUServerViewController *c = ws; MLUser *u = c ? c->_serverModel.connectedUser : nil;
            BOOL act = b.highlighted || (c && c->_pttState), muted = u.isSelfMuted || u.isMuted || u.isSuppressed;
            UIButtonConfiguration *up = b.configuration; up.baseForegroundColor = act ? UIColor.systemGreenColor : muted ? UIColor.systemRedColor : UIColor.labelColor; b.configuration = up;
        };
        [_talkButton setContentHuggingPriority:UILayoutPriorityDefaultLow forAxis:UILayoutConstraintAxisHorizontal];
        if (!_voiceControlsInToolbar) {
            _speakerButton = [UIButton buttonWithType:UIButtonTypeSystem]; _speakerButton.configuration = [self muteButtonConfigurationWithSymbol:@"speaker.wave.2.fill" muted:NO];
            [_speakerButton addTarget:self action:@selector(toggleSpeaker:) forControlEvents:UIControlEventTouchUpInside];
            if (!_voiceControlsAtSide) [self configureCompactRoutePickerOnSpeakerButton];
        }
        _muteControls = [[UIStackView alloc] initWithArrangedSubviews:_speakerButton ? @[_talkButton, _speakerButton] : @[_talkButton]];
        [_talkButton.heightAnchor constraintGreaterThanOrEqualToConstant:(_voiceControlsAtSide || _voiceControlsInToolbar) ? 44 : 64].active = YES;
        if (_speakerButton) [NSLayoutConstraint activateConstraints:@[[_speakerButton.widthAnchor constraintEqualToConstant:_voiceControlsAtSide ? 44 : 64], [_speakerButton.heightAnchor constraintEqualToConstant:_voiceControlsAtSide ? 44 : 64]]];
        if (_voiceControlsAtSide) [NSLayoutConstraint activateConstraints:@[[_talkButton.widthAnchor constraintEqualToConstant:44], [_talkButton.heightAnchor constraintEqualToConstant:44]]];
        [_talkButton addTarget:self action:@selector(talkOn:) forControlEvents:UIControlEventTouchDown | UIControlEventTouchDragEnter];
        [_talkButton addTarget:self action:@selector(talkOff:) forControlEvents:UIControlEventTouchUpInside | UIControlEventTouchUpOutside | UIControlEventTouchCancel | UIControlEventTouchDragExit];
    } else {
        _microphoneButton = [self floatingMuteButtonWithSymbol:@"mic.fill" action:@selector(toggleMicrophone:)];
        _speakerButton = [self floatingMuteButtonWithSymbol:@"speaker.wave.2.fill" action:@selector(toggleSpeaker:)];
        if (!_voiceControlsAtSide && !_voiceControlsInToolbar) [self configureCompactRoutePickerOnSpeakerButton];
        _muteControls = [[UIStackView alloc] initWithArrangedSubviews:@[_microphoneButton, _speakerButton]];
    }
    _muteControls.axis = _voiceControlsAtSide ? UILayoutConstraintAxisVertical : UILayoutConstraintAxisHorizontal; _muteControls.alignment = UIStackViewAlignmentCenter; _muteControls.spacing = _voiceControlsAtSide ? 12 : 8;
    [stack addArrangedSubview:_muteControls]; [host addSubview:_voiceDock];
#if __IPHONE_OS_VERSION_MAX_ALLOWED >= 260000
    if (@available(iOS 26.0, *)) if (!_voiceControlsHostView) { UIScrollEdgeElementContainerInteraction *e = [UIScrollEdgeElementContainerInteraction new]; e.scrollView = self.tableView; e.edge = UIRectEdgeBottom; [_voiceDock addInteraction:e]; self.tableView.bottomEdgeEffect.style = UIScrollEdgeEffectStyle.softStyle; }
#endif
    if (ptt && !_voiceControlsAtSide) { NSLayoutConstraint *fill = [_voiceDock.widthAnchor constraintEqualToAnchor:host.safeAreaLayoutGuide.widthAnchor constant:-32]; fill.priority = UILayoutPriorityDefaultHigh; [NSLayoutConstraint activateConstraints:@[fill, [_voiceDock.widthAnchor constraintLessThanOrEqualToConstant:600]]]; }
    id hg = _voiceControlsAtSide ? (id)host : (id)host.safeAreaLayoutGuide;
    if (_voiceControlsAtSide || _voiceControlsHostView) { CGFloat p = _voiceControlsAtSide ? 8 : 12; [NSLayoutConstraint activateConstraints:@[[_voiceDock.centerYAnchor constraintEqualToAnchor:[hg centerYAnchor]], [_voiceDock.topAnchor constraintGreaterThanOrEqualToAnchor:[hg topAnchor] constant:p], [_voiceDock.bottomAnchor constraintLessThanOrEqualToAnchor:[hg bottomAnchor] constant:-p]]]; }
    else [NSLayoutConstraint activateConstraints:@[[_muteControls.bottomAnchor constraintEqualToAnchor:host.keyboardLayoutGuide.topAnchor constant:-4], [_voiceDock.bottomAnchor constraintLessThanOrEqualToAnchor:host.keyboardLayoutGuide.topAnchor constant:-2]]];
    CGFloat hp = _voiceControlsAtSide ? 0 : 16;
    [NSLayoutConstraint activateConstraints:@[[_voiceDock.centerXAnchor constraintEqualToAnchor:[hg centerXAnchor]], [_voiceDock.leadingAnchor constraintGreaterThanOrEqualToAnchor:[hg leadingAnchor] constant:hp], [_voiceDock.trailingAnchor constraintLessThanOrEqualToAnchor:[hg trailingAnchor] constant:-hp], [statusRow.widthAnchor constraintEqualToAnchor:stack.widthAnchor]]];
    MUPinEdges(stack, _voiceDock.contentView, UIEdgeInsetsMake(10, 10, (_voiceControlsAtSide || _voiceControlsHostView) ? 10 : 2, 10));
    [self updateMuteControls]; [self.view setNeedsLayout]; if (_voiceControlsHostView) [_voiceControlsHostView.superview setNeedsLayout];
}
- (void)removeVoiceDock {
    if (!_voiceDock && _voiceControlsInToolbar) return;
    [self cancelPushToTalk]; [self stopMonitoringRoutePickerDismissal]; [_voiceDock removeFromSuperview];
    _speakerShowingRoutePicker = NO; _routePickerPresentingSheet = NO; _voiceDock = nil; _muteControls = nil; _talkButton = nil; _microphoneButton = nil; _speakerButton = nil; _routePickerView = nil; _speakerLongPressGesture = nil; _voiceStatusLabel = nil;
}
- (void)viewWillDisappear:(BOOL)animated {
    [super viewWillDisappear:animated]; _viewIsVisible = NO; _modelRefreshScheduled = NO; if (!_voiceControlsAtSide && !_voiceControlsInToolbar) [self removeVoiceDock];
    UIEdgeInsets ins = self.tableView.contentInset; ins.bottom = 0; self.tableView.contentInset = ins; self.tableView.verticalScrollIndicatorInsets = UIEdgeInsetsZero;
    for (NSNotificationName n in @[UISceneWillDeactivateNotification, MLAudioDidRestartNotification, MUAudioTransmissionModeDidChangeNotification]) [NSNotificationCenter.defaultCenter removeObserver:self name:n object:nil];
}
- (void)audioSettingsUpdated:(NSNotification *)n { if (!_voiceControlsAtSide && !_voiceControlsInToolbar && [self hasVisibleChannelPane]) [self refreshVoiceControls]; }
- (void)refreshVoiceControls { if (_voiceControlsInToolbar) { [self cancelPushToTalk]; _voiceControlBarItems = nil; } [self removeVoiceDock]; [self layoutVoiceControls]; [self updateChannelSummary]; }
- (void)beginPushToTalk {
    if (_talkButton) { [self talkOn:_talkButton]; return; }
    MLUser *u = _serverModel.connectedUser; if (!u || u.isSelfMuted || u.isMuted || u.isSuppressed || u.isSelfDeafened || u.isDeafened) return;
    _pttState = YES; [MLAudio.sharedAudio setForceTransmit:YES]; [self reloadUser:u];
}
- (void)cancelPushToTalk { if (_pttState) [self talkOff:_talkButton]; }
- (void)setVoiceControlsInToolbar:(BOOL)v { if (_voiceControlsInToolbar != v) { [self cancelPushToTalk]; [self removeVoiceDock]; _voiceControlsInToolbar = v; _voiceControlBarItems = nil; _talkButton = nil; [self layoutVoiceControls]; [self.viewIfLoaded setNeedsLayout]; } }
- (NSArray<UIBarButtonItem *> *)voiceControlBarItems {
    if (!_voiceControlBarItems) {
        UIBarButtonItem *mic = [[UIBarButtonItem alloc] initWithTitle:NSLocalizedString(@"Mute Microphone", nil) image:[UIImage systemImageNamed:@"mic.fill"] target:self action:@selector(toggleMicrophone:) menu:nil];
        UIBarButtonItem *spk = [[UIBarButtonItem alloc] initWithTitle:NSLocalizedString(@"Mute Speaker", nil) image:[UIImage systemImageNamed:@"speaker.wave.2.fill"] target:self action:@selector(toggleSpeaker:) menu:nil];
        _voiceControlBarItems = @[mic, spk]; MUConfigureVerticalBarItem(mic); MUConfigureVerticalBarItem(spk); [self updateMuteControls];
    }
    return _voiceControlBarItems;
}
static UIButton *MURoutePickerTriggerButton(UIView *r) { for (UIView *s in r.subviews) { if ([s isKindOfClass:UIButton.class]) return (UIButton *)s; UIButton *n = MURoutePickerTriggerButton(s); if (n) return n; } return nil; }
static UIViewController *MUTopPresentedVC(UIViewController *r) { while (r.presentedViewController) r = r.presentedViewController; return r; }
static NSUInteger MUVisibleWindowCount(UIWindowScene *s) { NSUInteger c = 0; for (UIWindow *w in s.windows) if (!w.hidden && w.alpha > 0.01) c++; return c; }
- (BOOL)presentAudioRoutePicker { UIButton *t = _routePickerView.window ? MURoutePickerTriggerButton(_routePickerView) : nil; if (!t) return NO; [t sendActionsForControlEvents:UIControlEventTouchUpInside]; return YES; }
- (void)stopMonitoringRoutePickerDismissal {
    [_routePickerWatchTimer invalidate]; _routePickerWatchTimer = nil;
    for (id tok in _routeTokens) [NSNotificationCenter.defaultCenter removeObserver:tok];
    _routeTokens = nil; _routePickerBaselinePresentedVC = nil; _routePickerObservedPresentedVC = nil; _routePickerSawExtraWindow = NO; _routePickerSawSceneDeactivate = NO;
}
- (void)finishRoutePickerPresentation { _routePickerPresentingSheet = NO; [self stopMonitoringRoutePickerDismissal]; [self setSpeakerShowingRoutePicker:NO animated:YES]; }
- (void)startMonitoringRoutePickerDismissal {
    [self stopMonitoringRoutePickerDismissal]; UIWindow *win = _speakerButton.window; UIWindowScene *scene = win.windowScene;
    _routePickerBaselinePresentedVC = MUTopPresentedVC(win.rootViewController); _routePickerBaselineWindowCount = MUVisibleWindowCount(scene); _routePickerPresentedAt = CACurrentMediaTime();
    __weak MUServerViewController *ws = self; NSNotificationCenter *nc = NSNotificationCenter.defaultCenter;
    void (^onAct)(NSNotification *) = ^(NSNotification *n) { MUServerViewController *c = ws; if (c && c->_speakerShowingRoutePicker && (CACurrentMediaTime() - c->_routePickerPresentedAt) >= 0.2) [c finishRoutePickerPresentation]; };
    _routeTokens = @[
        [nc addObserverForName:AVAudioSessionRouteChangeNotification object:nil queue:NSOperationQueue.mainQueue usingBlock:^(NSNotification *n) { dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(0.15 * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{ MUServerViewController *c = ws; if (c && c->_speakerShowingRoutePicker) [c finishRoutePickerPresentation]; }); }],
        [nc addObserverForName:UISceneDidActivateNotification object:scene queue:NSOperationQueue.mainQueue usingBlock:onAct],
        [nc addObserverForName:UIApplicationDidBecomeActiveNotification object:nil queue:NSOperationQueue.mainQueue usingBlock:onAct]
    ];
    _routePickerWatchTimer = [NSTimer scheduledTimerWithTimeInterval:0.1 repeats:YES block:^(NSTimer *timer) {
        MUServerViewController *c = ws; if (!c || !c->_speakerShowingRoutePicker) { [timer invalidate]; return; }
        UIWindow *w = c->_speakerButton.window; if (!w) { [c finishRoutePickerPresentation]; return; }
        UIWindowScene *s = w.windowScene; UIViewController *top = MUTopPresentedVC(w.rootViewController); NSUInteger vis = MUVisibleWindowCount(s); BOOL inact = s && s.activationState != UISceneActivationStateForegroundActive;
        if (top && top != c->_routePickerBaselinePresentedVC && !top.isBeingDismissed) c->_routePickerObservedPresentedVC = top;
        if (vis > c->_routePickerBaselineWindowCount) c->_routePickerSawExtraWindow = YES;
        if (inact) c->_routePickerSawSceneDeactivate = YES;
        CFTimeInterval el = CACurrentMediaTime() - c->_routePickerPresentedAt; if (el < 0.25) return;
        UIViewController *obs = c->_routePickerObservedPresentedVC;
        BOOL doneObs = obs && (obs.isBeingDismissed || !obs.presentingViewController || top == c->_routePickerBaselinePresentedVC), active = c->_routePickerPresentingSheet || top != c->_routePickerBaselinePresentedVC || vis > c->_routePickerBaselineWindowCount || inact;
        if (doneObs || (c->_routePickerSawExtraWindow && vis <= c->_routePickerBaselineWindowCount) || (c->_routePickerSawSceneDeactivate && !inact) || (!active && el >= 1.8)) [c finishRoutePickerPresentation];
    }];
}
- (void)setSpeakerShowingRoutePicker:(BOOL)showing animated:(BOOL)animated {
    if (!_speakerButton || !_routePickerView) { _speakerShowingRoutePicker = NO; [self stopMonitoringRoutePickerDismissal]; return; }
    if (!showing) { _routePickerPresentingSheet = NO; [self stopMonitoringRoutePickerDismissal]; }
    if (_speakerShowingRoutePicker == showing) return;
    _speakerShowingRoutePicker = showing;
    if (animated && _speakerButton.window) {
        [UIView transitionWithView:_speakerButton duration:0.22 options:UIViewAnimationOptionTransitionCrossDissolve | UIViewAnimationOptionAllowUserInteraction | UIViewAnimationOptionBeginFromCurrentState animations:^{ [self updateMuteControls]; } completion:nil];
        _speakerButton.transform = CGAffineTransformMakeScale(0.92, 0.92);
        [UIView animateWithDuration:0.32 delay:0 usingSpringWithDamping:0.62 initialSpringVelocity:0.8 options:UIViewAnimationOptionAllowUserInteraction | UIViewAnimationOptionBeginFromCurrentState animations:^{ self->_speakerButton.transform = CGAffineTransformIdentity; } completion:nil];
    } else [self updateMuteControls];
}
- (void)handleSpeakerLongPress:(UILongPressGestureRecognizer *)rec {
    if (rec.state != UIGestureRecognizerStateBegan) return;
    [_speakerButton cancelTrackingWithEvent:nil]; _speakerButton.highlighted = NO; [[[UIImpactFeedbackGenerator alloc] initWithStyle:UIImpactFeedbackStyleMedium] impactOccurred];
    [self setSpeakerShowingRoutePicker:YES animated:YES]; [self startMonitoringRoutePickerDismissal]; if (![self presentAudioRoutePicker]) [self finishRoutePickerPresentation];
}
- (void)routePickerViewWillBeginPresentingRoutes:(AVRoutePickerView *)v { _routePickerPresentingSheet = YES; }
- (void)routePickerViewDidEndPresentingRoutes:(AVRoutePickerView *)v { _routePickerPresentingSheet = NO; if ((CACurrentMediaTime() - _routePickerPresentedAt) >= 0.2) [self finishRoutePickerPresentation]; }
- (void)configureCompactRoutePickerOnSpeakerButton {
    if (!_speakerButton) return;
    _speakerShowingRoutePicker = NO; _routePickerPresentingSheet = NO;
    _routePickerView = [[AVRoutePickerView alloc] initWithFrame:CGRectZero]; _routePickerView.translatesAutoresizingMaskIntoConstraints = NO;
    _routePickerView.prioritizesVideoDevices = NO; _routePickerView.delegate = self; _routePickerView.userInteractionEnabled = NO;
    _routePickerView.tintColor = UIColor.clearColor; _routePickerView.activeTintColor = UIColor.clearColor; _routePickerView.backgroundColor = UIColor.clearColor;
    _routePickerView.alpha = 0.015; _routePickerView.isAccessibilityElement = NO; _routePickerView.accessibilityElementsHidden = YES;
    _routePickerView.accessibilityLabel = NSLocalizedString(@"Audio Output", nil); _routePickerView.accessibilityHint = NSLocalizedString(@"Choose speaker, receiver, or Bluetooth audio device", nil);
    [_speakerButton addSubview:_routePickerView];
    [NSLayoutConstraint activateConstraints:@[[_routePickerView.centerXAnchor constraintEqualToAnchor:_speakerButton.centerXAnchor], [_routePickerView.centerYAnchor constraintEqualToAnchor:_speakerButton.centerYAnchor], [_routePickerView.widthAnchor constraintEqualToConstant:40], [_routePickerView.heightAnchor constraintEqualToConstant:40]]];
    _speakerLongPressGesture = [[UILongPressGestureRecognizer alloc] initWithTarget:self action:@selector(handleSpeakerLongPress:)];
    _speakerLongPressGesture.minimumPressDuration = 0.5; _speakerLongPressGesture.delaysTouchesBegan = NO; _speakerLongPressGesture.cancelsTouchesInView = YES;
    [_speakerButton addGestureRecognizer:_speakerLongPressGesture]; _speakerButton.accessibilityHint = NSLocalizedString(@"Choose speaker, receiver, or Bluetooth audio device", nil);
    __weak MUServerViewController *ws = self;
    _speakerButton.accessibilityCustomActions = @[[[UIAccessibilityCustomAction alloc] initWithName:NSLocalizedString(@"Audio Output", nil) actionHandler:^BOOL(UIAccessibilityCustomAction *a) { return [ws presentAudioRoutePicker]; }]];
}
- (UIButton *)floatingMuteButtonWithSymbol:(NSString *)symbol action:(SEL)action {
    UIButton *b = [UIButton buttonWithType:UIButtonTypeSystem]; b.configuration = [self muteButtonConfigurationWithSymbol:symbol muted:NO];
    [b addTarget:self action:action forControlEvents:UIControlEventTouchUpInside];
    NSLayoutConstraint *pw = [b.widthAnchor constraintEqualToConstant:_voiceControlsAtSide ? 44 : 84]; pw.priority = _voiceControlsAtSide ? UILayoutPriorityRequired : UILayoutPriorityDefaultHigh;
    [NSLayoutConstraint activateConstraints:@[pw, [b.widthAnchor constraintGreaterThanOrEqualToConstant:44], [b.heightAnchor constraintEqualToConstant:_voiceControlsAtSide ? 44 : 64]]]; return b;
}
- (UIButtonConfiguration *)muteButtonConfigurationWithSymbol:(NSString *)symbol muted:(BOOL)muted {
    return MUMakeCapsuleButtonConfig(muted, muted ? UIColor.systemRedColor : nil, muted ? UIColor.whiteColor : UIColor.labelColor, symbol, _voiceControlsAtSide ? 20 : 22, UIImageSymbolWeightMedium, _voiceControlsAtSide ? NSDirectionalEdgeInsetsMake(10, 8, 10, 8) : NSDirectionalEdgeInsetsMake(10, 12, 10, 12));
}
- (void)updateMuteControls {
    if (!_muteControls && !_voiceControlBarItems) return;
    MLUser *u = _serverModel.connectedUser; BOOL micM = u.isSelfMuted || u.isMuted || u.isSuppressed, spkM = u.isSelfDeafened || u.isDeafened;
    _microphoneButton.enabled = u && !u.isMuted && !u.isSuppressed; _speakerButton.enabled = _speakerShowingRoutePicker || (u && !u.isDeafened);
    _microphoneButton.selected = micM; _speakerButton.selected = !_speakerShowingRoutePicker && spkM;
    if (_microphoneButton) _microphoneButton.configuration = [self muteButtonConfigurationWithSymbol:micM ? @"mic.slash.fill" : @"mic.fill" muted:micM];
    if (_speakerButton) _speakerButton.configuration = (_speakerShowingRoutePicker && _routePickerView) ? [self muteButtonConfigurationWithSymbol:@"airplayaudio" muted:NO] : [self muteButtonConfigurationWithSymbol:spkM ? @"speaker.slash.fill" : @"speaker.wave.2.fill" muted:spkM];
    _microphoneButton.accessibilityLabel = micM ? NSLocalizedString(@"Unmute Microphone", nil) : NSLocalizedString(@"Mute Microphone", nil);
    _speakerButton.accessibilityLabel = _speakerShowingRoutePicker ? NSLocalizedString(@"Audio Output", nil) : (spkM ? NSLocalizedString(@"Unmute Speaker", nil) : NSLocalizedString(@"Mute Speaker", nil));
    _microphoneButton.accessibilityValue = micM ? NSLocalizedString(@"Muted", nil) : NSLocalizedString(@"On", nil);
    _speakerButton.accessibilityValue = _speakerShowingRoutePicker ? nil : (spkM ? NSLocalizedString(@"Muted", nil) : NSLocalizedString(@"On", nil));
    _talkButton.enabled = u && !micM && !spkM; if (_pttState && (!u || micM || spkM)) [self cancelPushToTalk];
    if (_voiceControlBarItems) {
        UIBarButtonItem *mic = _voiceControlBarItems[0], *spk = _voiceControlBarItems[1];
        mic.title = micM ? NSLocalizedString(@"Unmute Microphone", nil) : NSLocalizedString(@"Mute Microphone", nil); mic.image = [UIImage systemImageNamed:micM ? @"mic.slash.fill" : @"mic.fill"]; mic.enabled = u && !u.isMuted && !u.isSuppressed; mic.tintColor = micM ? UIColor.systemRedColor : UIColor.labelColor;
        spk.title = spkM ? NSLocalizedString(@"Unmute Speaker", nil) : NSLocalizedString(@"Mute Speaker", nil); spk.image = [UIImage systemImageNamed:spkM ? @"speaker.slash.fill" : @"speaker.wave.2.fill"]; spk.enabled = u && !u.isDeafened; spk.tintColor = spkM ? UIColor.systemRedColor : UIColor.labelColor;
    }
    [_talkButton setNeedsUpdateConfiguration]; MLTalkState st = [self talkStateForUser:u];
    _voiceStatusLabel.text = spkM ? NSLocalizedString(@"Audio off", nil) : micM ? NSLocalizedString(@"Microphone muted", nil) : st != MLTalkStatePassive ? NSLocalizedString(@"Speaking", nil) : [self transmissionModeTitle];
    _voiceStatusLabel.textColor = (spkM || micM) ? UIColor.systemRedColor : st != MLTalkStatePassive ? UIColor.systemGreenColor : UIColor.secondaryLabelColor;
}
- (void)toggleMicrophone:(id)sender { MLUser *u = _serverModel.connectedUser; if (!u || u.isMuted || u.isSuppressed) return; BOOL m = !u.isSelfMuted; [_serverModel setSelfMuted:m andSelfDeafened:m && u.isSelfDeafened]; }
- (void)toggleSpeaker:(id)sender { if (_speakerShowingRoutePicker) { [self finishRoutePickerPresentation]; return; } MLUser *u = _serverModel.connectedUser; if (u && !u.isDeafened) [_serverModel setSelfMuted:u.isSelfDeafened ? NO : u.isSelfMuted andSelfDeafened:!u.isSelfDeafened]; }
- (NSInteger)indexForUser:(MLUser *)u { NSNumber *n = u ? _userIndexMap[@(u.session)] : nil; return n ? n.integerValue : NSNotFound; }
- (void)reloadUser:(MLUser *)u {
    if (UIApplication.sharedApplication.applicationState == UIApplicationStateBackground) { _needsForegroundRefresh = YES; return; }
    if (u == _serverModel.connectedUser) [self updateMuteControls];
    if (![self hasVisibleChannelPane]) return;
    NSInteger idx = [self indexForUser:u];
    if (idx != NSNotFound && (NSUInteger)idx < _modelItems.count) { MUServerTableViewCell *cell = (id)[self.tableView cellForRowAtIndexPath:[NSIndexPath indexPathForRow:idx inSection:0]]; if ([cell isKindOfClass:MUServerTableViewCell.class]) [self configureCell:cell item:_modelItems[(NSUInteger)idx]]; }
}
- (BOOL)hasVisibleChannelPane { UIView *v = self.viewIfLoaded; return v.window && !CGRectIsEmpty(v.bounds) && UIApplication.sharedApplication.applicationState != UIApplicationStateBackground; }
- (void)scheduleModelRefresh {
    if (UIApplication.sharedApplication.applicationState == UIApplicationStateBackground) { _needsForegroundRefresh = YES; return; }
    if (![self hasVisibleChannelPane] || _modelRefreshScheduled) return;
    _modelRefreshScheduled = YES; __weak MUServerViewController *ws = self;
    dispatch_async(dispatch_get_main_queue(), ^{ MUServerViewController *c = ws; if (!c || !c->_modelRefreshScheduled) return; c->_modelRefreshScheduled = NO; if (![c hasVisibleChannelPane]) return; [c rebuildModelArrayFromChannel:c->_serverModel.rootChannel]; [c.tableView reloadData]; [c updateMuteControls]; });
}
- (void)ensureSavedVolumesLoaded {
    if (!_serverModel.hostname.length) return;
    NSString *key = [NSString stringWithFormat:@"%@:%ld", _serverModel.hostname.lowercaseString, (long)_serverModel.port];
    if (![_savedVolumesServerKey isEqualToString:key]) { _savedVolumesServerKey = key; _savedVolumes = [[MUDatabase userVolumesForServerWithHostname:_serverModel.hostname port:_serverModel.port] mutableCopy]; }
}
- (NSString *)volumeIdentityForUser:(MLUser *)u { return u.userHash.length ? [@"h:" stringByAppendingString:u.userHash] : (u.userName.length ? [@"n:" stringByAppendingString:u.userName.lowercaseString] : nil); }
- (void)applySavedVolumeForUser:(MLUser *)u { if (!u || u == _serverModel.connectedUser || !_savedVolumes.count) return; NSString *ident = [self volumeIdentityForUser:u]; NSNumber *stored = ident.length ? _savedVolumes[ident] : nil; if (stored) u.localVolume = stored.floatValue; }
- (void)rebuildModelArrayFromChannel:(MLChannel *)ch { _maximumIndent = 0; _modelItems = [NSMutableArray new]; _userIndexMap = [NSMutableDictionary new]; [self ensureSavedVolumesLoaded]; if (ch) [self addChannelTreeToModel:ch indentLevel:0]; [self updateChannelSummary]; }
- (void)addChannelTreeToModel:(MLChannel *)ch indentLevel:(NSInteger)lvl {
    _maximumIndent = MAX(_maximumIndent, lvl + (ch.users.count ? 1 : 0)); [_modelItems addObject:[MUChannelNavigationItem navigationItemWithObject:ch indentLevel:lvl]];
    for (MLUser *u in ch.users) { [self applySavedVolumeForUser:u]; _userIndexMap[@(u.session)] = @(_modelItems.count); [_modelItems addObject:[MUChannelNavigationItem navigationItemWithObject:u indentLevel:lvl + 1]]; }
    for (MLChannel *sub in ch.channels) [self addChannelTreeToModel:sub indentLevel:lvl + 1];
}
- (NSInteger)numberOfSectionsInTableView:(UITableView *)tv { return 1; }
- (NSInteger)tableView:(UITableView *)tv numberOfRowsInSection:(NSInteger)s { return (NSInteger)_modelItems.count; }
- (MLTalkState)talkStateForUser:(MLUser *)u { return (u == _serverModel.connectedUser && MLAudio.sharedAudio.transmitType == MLTransmitTypeToggle && MLAudio.sharedAudio.forceTransmit) ? MLTalkStateTalking : u.talkState; }
- (NSString *)statusForUser:(MLUser *)u {
    NSString *st;
    if (u.isSelfDeafened || u.isDeafened) st = NSLocalizedString(@"Audio off", nil);
    else if (u.isMuted || u.isSuppressed) st = NSLocalizedString(@"Muted by server", nil);
    else if (u.isSelfMuted) st = NSLocalizedString(@"Microphone muted", nil);
    else if (u.isLocalMuted) st = NSLocalizedString(@"Locally muted", nil);
    else switch ([self talkStateForUser:u]) { case MLTalkStateWhispering: st = NSLocalizedString(@"Whispering", nil); break; case MLTalkStateShouting: st = NSLocalizedString(@"Shouting", nil); break; case MLTalkStateTalking: st = NSLocalizedString(@"Speaking", nil); break; default: st = NSLocalizedString(@"Listening", nil); break; }
    return (u != _serverModel.connectedUser && !u.isLocalMuted && fabsf(u.localVolume - 1.0f) >= 0.01f) ? [NSString stringWithFormat:@"%@ · %.0f%%", st, roundf(u.localVolume * 100.0f)] : st;
}
- (NSString *)userAccessibilityValueForSecondary:(NSString *)sec user:(MLUser *)u {
    if (!u.isAuthenticated && !u.isPrioritySpeaker) return sec;
    NSMutableArray *v = [NSMutableArray arrayWithObject:sec]; if (u.isAuthenticated) [v addObject:NSLocalizedString(@"Authenticated", nil)]; if (u.isPrioritySpeaker) [v addObject:NSLocalizedString(@"Priority speaker", nil)];
    return [v componentsJoinedByString:@", "];
}
- (void)updateUserAppearance:(UITableViewCell *)cell user:(MLUser *)u {
    if (!cell) return;
    MLTalkState st = [self talkStateForUser:u]; UIImage *img = [MUImage userTalkSymbolForState:st]; UIColor *tint = [MUImage userTalkColorForState:st];
    NSString *status = [self statusForUser:u], *sec = u == _serverModel.connectedUser ? [NSString stringWithFormat:@"%@ · %@", NSLocalizedString(@"You", nil), status] : status;
    UIListContentConfiguration *cur = (id)cell.contentConfiguration;
    if (cur.image == img && [cur.imageProperties.tintColor isEqual:tint] && [cur.secondaryText isEqualToString:sec]) return;
    UIListContentConfiguration *c = [cur copy]; c.image = img; c.imageProperties.tintColor = tint; c.secondaryText = sec; c.secondaryTextProperties.color = st != MLTalkStatePassive ? UIColor.systemGreenColor : UIColor.secondaryLabelColor;
    cell.contentConfiguration = c; cell.accessibilityValue = [self userAccessibilityValueForSecondary:sec user:u];
}
- (UITableViewCell *)tableView:(UITableView *)tv cellForRowAtIndexPath:(NSIndexPath *)ip {
    MUServerTableViewCell *cell = [tv dequeueReusableCellWithIdentifier:@"ChannelNavigationCell"] ?: [[MUServerTableViewCell alloc] initWithReuseIdentifier:@"ChannelNavigationCell"];
    [self configureCell:cell item:_modelItems[(NSUInteger)ip.row]]; return cell;
}
- (void)configureCell:(MUServerTableViewCell *)cell item:(MUChannelNavigationItem *)item {
    id obj = item.object; BOOL chRow = [obj isKindOfClass:MLChannel.class]; cell.channelRow = chRow;
    CGFloat indent = MIN(14, MAX(4, (self.tableView.bounds.size.width - 220) / MAX(1, _maximumIndent)));
    UIListContentConfiguration *c = [UIListContentConfiguration subtitleCellConfiguration];
    c.textProperties.font = MUServerFont((chRow || obj == _serverModel.connectedUser) ? MUFontBodyBold : MUFontBody, self.traitCollection); c.textProperties.numberOfLines = 0;
    c.secondaryTextProperties.font = MUServerFont(MUFontCaption1, self.traitCollection); c.secondaryTextProperties.numberOfLines = 0;
    c.imageProperties.maximumSize = CGSizeMake(40, 24); c.imageProperties.reservedLayoutSize = CGSizeMake(40, 24); c.imageToTextPadding = 8; c.textToSecondaryTextVerticalPadding = 2;
    c.directionalLayoutMargins = NSDirectionalEdgeInsetsMake(10, 16 + item.indentLevel * indent, 10, 16);
    cell.backgroundColor = chRow ? UIColor.secondarySystemGroupedBackgroundColor : UIColor.systemBackgroundColor;
    CGSize prevAcc = cell.accessoryView.frame.size;
    if (chRow) {
        MLChannel *ch = obj; BOOL cur = ch == _serverModel.connectedUser.channel; c.image = [MUImage channelSymbolForCurrentChannel:cur]; c.imageProperties.tintColor = UIColor.secondaryLabelColor; c.text = ch.channelName;
        MUChannelAccessoryView *acc = [cell.accessoryView isKindOfClass:MUChannelAccessoryView.class] ? (id)cell.accessoryView : [MUChannelAccessoryView new];
        [acc configureCount:ch.users.count current:cur font:MUServerFont(MUFontCaption1, self.traitCollection)];
        if (cell.accessoryView != acc) cell.accessoryView = acc; else if (!CGSizeEqualToSize(prevAcc, acc.frame.size)) [cell setNeedsLayout];
        cell.selectionStyle = UITableViewCellSelectionStyleDefault; cell.accessibilityTraits = UIAccessibilityTraitButton;
        cell.accessibilityValue = [NSString stringWithFormat:@"%@%lu", cur ? [NSLocalizedString(@"Current Channel", nil) stringByAppendingString:@", "] : @"", (unsigned long)ch.users.count];
    } else {
        MLUser *u = obj; MLTalkState st = [self talkStateForUser:u];
        NSString *status = [self statusForUser:u], *sec = u == _serverModel.connectedUser ? [NSString stringWithFormat:@"%@ · %@", NSLocalizedString(@"You", nil), status] : status;
        c.text = u.userName; c.image = [MUImage userTalkSymbolForState:st]; c.imageProperties.tintColor = [MUImage userTalkColorForState:st]; c.secondaryText = sec; c.secondaryTextProperties.color = st != MLTalkStatePassive ? UIColor.systemGreenColor : UIColor.secondaryLabelColor;
        UIView *acc = [MUUserStateAcessoryView updateView:cell.accessoryView forUser:u];
        if (cell.accessoryView != acc) cell.accessoryView = acc; else if (acc && !CGSizeEqualToSize(prevAcc, acc.frame.size)) [cell setNeedsLayout];
        cell.selectionStyle = UITableViewCellSelectionStyleNone; cell.accessibilityTraits = UIAccessibilityTraitStaticText; cell.accessibilityValue = [self userAccessibilityValueForSecondary:sec user:u];
    }
    cell.contentConfiguration = c; cell.accessibilityLabel = c.text;
}
- (void)tableView:(UITableView *)tv didSelectRowAtIndexPath:(NSIndexPath *)ip {
    if ((NSUInteger)ip.row < _modelItems.count) { id o = [_modelItems[(NSUInteger)ip.row] object]; if ([o isKindOfClass:MLChannel.class]) [_serverModel joinChannel:o]; }
    [self.tableView deselectRowAtIndexPath:ip animated:YES];
}
- (CGFloat)tableView:(UITableView *)tv heightForRowAtIndexPath:(NSIndexPath *)ip { return UITableViewAutomaticDimension; }
- (UIContextMenuConfiguration *)tableView:(UITableView *)tv contextMenuConfigurationForRowAtIndexPath:(NSIndexPath *)ip point:(CGPoint)pt {
    if ((NSUInteger)ip.row >= _modelItems.count) return nil;
    id o = [_modelItems[(NSUInteger)ip.row] object]; if (![o isKindOfClass:MLUser.class]) return nil;
    MLUser *u = o; [_serverModel requestMetadataForUser:u]; __weak MUServerViewController *ws = self;
    return [UIContextMenuConfiguration configurationWithIdentifier:nil previewProvider:nil actionProvider:^UIMenu *(NSArray<UIMenuElement *> *s) {
        MUServerViewController *c = ws; if (!c) return nil;
        NSMutableArray<UIMenuElement *> *items = [NSMutableArray array];
        if (u != c->_serverModel.connectedUser) {
            [items addObject:MUMakeAction([NSString stringWithFormat:@"%@ (%.0f%%)", NSLocalizedString(@"User Volume", nil), roundf(u.localVolume * 100.0f)], @"speaker.wave.2", 0, UIMenuElementStateOff, ^{ [ws presentVolumeSheetForUser:u sourceCell:[ws.tableView cellForRowAtIndexPath:ip]]; })];
            [items addObject:MUMakeAction(NSLocalizedString(@"Local Mute", nil), @"mic.slash", 0, u.isLocalMuted ? UIMenuElementStateOn : UIMenuElementStateOff, ^{ u.localMuted = !u.isLocalMuted; [ws reloadUser:u]; })];
            [items addObject:MUMakeAction(NSLocalizedString(@"Direct Message", nil), @"bubble.left", 0, UIMenuElementStateOff, ^{ MUServerViewController *ow = ws; if (ow.directMessageHandler) ow.directMessageHandler(u); })];
        } else if (!u.isMuted && !u.isSuppressed) [items addObject:MUMakeAction(u.isSelfMuted ? NSLocalizedString(@"Unmute Microphone", nil) : NSLocalizedString(@"Mute Microphone", nil), u.isSelfMuted ? @"mic" : @"mic.slash", 0, UIMenuElementStateOff, ^{ [ws toggleMicrophone:nil]; })];
        if (u.comment.length || u.commentHash.length) [items addObject:MUMakeAction(NSLocalizedString(@"View Comment", nil), @"text.bubble", 0, UIMenuElementStateOff, ^{ [ws presentCommentForUser:u]; })];
        if (u.texture.length || u.textureHash.length) [items addObject:MUMakeAction(NSLocalizedString(@"View Avatar", nil), @"person.crop.square", 0, UIMenuElementStateOff, ^{ [ws presentAvatarForUser:u]; })];
        return items.count ? [UIMenu menuWithTitle:u.userName children:items] : nil;
    }];
}
- (void)presentVolumeSheetForUser:(MLUser *)u sourceCell:(UIView *)cell {
    UIViewController *vc = [UIViewController new]; vc.view.backgroundColor = UIColor.systemBackgroundColor;
    UILabel *tl = MUMakeLabel(1, NSTextAlignmentNatural, nil, NO); tl.font = MUServerFont(MUFontHeadlineBold, self.traitCollection); tl.adjustsFontForContentSizeCategory = YES; tl.text = u.userName;
    UILabel *vl = MUMakeLabel(1, NSTextAlignmentNatural, UIColor.secondaryLabelColor, NO); vl.font = [UIFont monospacedDigitSystemFontOfSize:17 weight:UIFontWeightSemibold]; vl.text = [NSString stringWithFormat:@"%.0f%%", roundf(u.localVolume * 100.0f)];
    __weak MUServerViewController *ws = self;
    void (^applyVol)(float) = ^(float raw) {
        MUServerViewController *c = ws; if (!c) return;
        float v = (fabsf(raw - 1.0f) < 0.025f) ? 1.0f : fminf(fmaxf(raw, 0.0f), 2.0f); u.localVolume = v; vl.text = [NSString stringWithFormat:@"%.0f%%", roundf(v * 100.0f)];
        NSString *ident = [c volumeIdentityForUser:u];
        if (ident.length && c->_serverModel.hostname.length) { if (!c->_savedVolumes) c->_savedVolumes = [NSMutableDictionary dictionary]; if (fabsf(v - 1.0f) < 0.005f) [c->_savedVolumes removeObjectForKey:ident]; else c->_savedVolumes[ident] = @(v); [MUDatabase storeVolume:v forUserIdentity:ident hostname:c->_serverModel.hostname port:c->_serverModel.port]; }
        [c reloadUser:u];
    };
    UISlider *sl = [UISlider new]; sl.minimumValue = 0; sl.maximumValue = 2; sl.value = u.localVolume; sl.accessibilityLabel = NSLocalizedString(@"User Volume", nil);
    [sl addAction:[UIAction actionWithHandler:^(UIAction *a) { applyVol(sl.value); if (fabsf(sl.value - u.localVolume) > 1e-4f) sl.value = u.localVolume; }] forControlEvents:UIControlEventValueChanged];
    UIButton *rst = [UIButton buttonWithType:UIButtonTypeSystem]; [rst setTitle:NSLocalizedString(@"Reset", nil) forState:UIControlStateNormal]; [rst addAction:[UIAction actionWithHandler:^(UIAction *a) { sl.value = 1.0f; applyVol(1.0f); }] forControlEvents:UIControlEventTouchUpInside];
    UIStackView *hdr = [[UIStackView alloc] initWithArrangedSubviews:@[tl, vl, rst]]; hdr.spacing = 10; hdr.alignment = UIStackViewAlignmentCenter; [tl setContentHuggingPriority:UILayoutPriorityDefaultLow forAxis:UILayoutConstraintAxisHorizontal];
    UIStackView *stk = [[UIStackView alloc] initWithArrangedSubviews:@[hdr, sl]]; stk.axis = UILayoutConstraintAxisVertical; stk.spacing = 16; stk.translatesAutoresizingMaskIntoConstraints = NO; [vc.view addSubview:stk]; UILayoutGuide *g = vc.view.safeAreaLayoutGuide;
    [NSLayoutConstraint activateConstraints:@[[stk.leadingAnchor constraintEqualToAnchor:g.leadingAnchor constant:20], [stk.trailingAnchor constraintEqualToAnchor:g.trailingAnchor constant:-20], [stk.topAnchor constraintEqualToAnchor:g.topAnchor constant:24], [sl.heightAnchor constraintGreaterThanOrEqualToConstant:44]]];
    if (UIDevice.currentDevice.userInterfaceIdiom == UIUserInterfaceIdiomPad && cell) { vc.modalPresentationStyle = UIModalPresentationPopover; vc.preferredContentSize = CGSizeMake(300, 128); vc.popoverPresentationController.sourceView = cell; vc.popoverPresentationController.sourceRect = cell.bounds; }
    else { vc.modalPresentationStyle = UIModalPresentationPageSheet; vc.sheetPresentationController.prefersGrabberVisible = YES; vc.sheetPresentationController.detents = @[[UISheetPresentationControllerDetent customDetentWithIdentifier:@"volume" resolver:^CGFloat(id<UISheetPresentationControllerDetentResolutionContext> ctx) { return 156; }]]; }
    [self presentViewController:vc animated:YES completion:nil];
}
- (void)presentCommentForUser:(MLUser *)u {
    [_serverModel requestMetadataForUser:u];
    UIAlertController *al = [UIAlertController alertControllerWithTitle:u.userName message:u.comment.length ? [MLTextMessage messageWithHTML:u.comment].plainTextString : NSLocalizedString(@"Loading…", nil) preferredStyle:UIAlertControllerStyleAlert];
    [al addAction:[UIAlertAction actionWithTitle:NSLocalizedString(@"OK", nil) style:UIAlertActionStyleCancel handler:nil]]; _pendingCommentAlert = al; _pendingCommentSession = u.session; [self presentViewController:al animated:YES completion:nil];
}
- (void)presentAvatarForUser:(MLUser *)u {
    [_serverModel requestMetadataForUser:u]; __weak MUServerViewController *ws = self;
    MUImageViewController *v = [[MUImageViewController alloc] initWithImageLoader:^(void (^done)(NSArray<UIImage *> *)) { UIImage *img = [MUImage imageFromMumbleTextureData:u.texture]; if (img) { done(@[img]); return; } MUServerViewController *c = ws; if (!c) { done(@[]); return; } c->_pendingAvatarSession = u.session; c->_pendingAvatarCompletion = [done copy]; }];
    if (self.navigationController) [self.navigationController pushViewController:v animated:YES]; else [self presentViewController:v animated:YES completion:nil];
}
- (void)serverModel:(MLServerModel *)m joinedServerAsUser:(MLUser *)u { [self scheduleModelRefresh]; }
- (void)serverModel:(MLServerModel *)m userJoined:(MLUser *)u { [self scheduleModelRefresh]; }
- (void)serverModel:(MLServerModel *)m userLeft:(MLUser *)u { [self scheduleModelRefresh]; }
- (void)serverModel:(MLServerModel *)m channelAdded:(MLChannel *)ch { [self scheduleModelRefresh]; }
- (void)serverModel:(MLServerModel *)m channelRemoved:(MLChannel *)ch { [self scheduleModelRefresh]; }
- (void)serverModel:(MLServerModel *)m channelMoved:(MLChannel *)ch { [self scheduleModelRefresh]; }
- (void)serverModel:(MLServerModel *)m channelRenamed:(MLChannel *)ch { [self scheduleModelRefresh]; }
- (void)serverModel:(MLServerModel *)m channelPositionChanged:(MLChannel *)ch { [self scheduleModelRefresh]; }
- (void)serverModel:(MLServerModel *)m userRenamed:(MLUser *)u { [self scheduleModelRefresh]; }
- (void)serverModel:(MLServerModel *)m userMoved:(MLUser *)u toChannel:(MLChannel *)ch fromChannel:(MLChannel *)p byUser:(MLUser *)mv { [self scheduleModelRefresh]; }
- (void)serverModel:(MLServerModel *)m userSelfMuteDeafenStateChanged:(MLUser *)u { [self reloadUser:u]; }
- (void)serverModel:(MLServerModel *)m userMuteStateChanged:(MLUser *)u { [self reloadUser:u]; }
- (void)serverModel:(MLServerModel *)m userPrioritySpeakerChanged:(MLUser *)u { [self reloadUser:u]; }
- (void)serverModel:(MLServerModel *)m userAuthenticatedStateChanged:(MLUser *)u { [self ensureSavedVolumesLoaded]; [self applySavedVolumeForUser:u]; [self reloadUser:u]; }
- (void)serverModel:(MLServerModel *)m userTalkStateChanged:(MLUser *)u { if (UIApplication.sharedApplication.applicationState == UIApplicationStateBackground) { _needsForegroundRefresh = YES; return; } if (u == m.connectedUser) [self updateMuteControls]; if (![self hasVisibleChannelPane]) return; NSInteger r = [self indexForUser:u]; if (r != NSNotFound) [self updateUserAppearance:[self.tableView cellForRowAtIndexPath:[NSIndexPath indexPathForRow:r inSection:0]] user:u]; }
- (void)serverModel:(MLServerModel *)m userCommentChanged:(MLUser *)u { if (_pendingCommentAlert && u.session == _pendingCommentSession && u.comment.length) _pendingCommentAlert.message = [MLTextMessage messageWithHTML:u.comment].plainTextString; }
- (void)serverModel:(MLServerModel *)m userTextureChanged:(MLUser *)u { if (_pendingAvatarCompletion && u.session == _pendingAvatarSession && u.texture.length) { void (^done)(NSArray<UIImage *> *) = _pendingAvatarCompletion; _pendingAvatarCompletion = nil; UIImage *img = [MUImage imageFromMumbleTextureData:u.texture]; done(img ? @[img] : @[]); } }
- (void)talkOn:(UIButton *)b { MLUser *u = _serverModel.connectedUser; if (!u || u.isSelfMuted || u.isMuted || u.isSuppressed || u.isSelfDeafened || u.isDeafened) return; _pttState = YES; [MLAudio.sharedAudio setForceTransmit:YES]; [b setNeedsUpdateConfiguration]; [self reloadUser:u]; }
- (void)talkOff:(UIButton *)b { _pttState = NO; [MLAudio.sharedAudio setForceTransmit:NO]; [b setNeedsUpdateConfiguration]; [self reloadUser:_serverModel.connectedUser]; }
- (void)appDidEnterBackground:(NSNotification *)n { [self cancelPushToTalk]; }
- (void)appWillEnterForeground:(NSNotification *)n { if (_needsForegroundRefresh) { _needsForegroundRefresh = NO; [self scheduleModelRefresh]; } }
@end
