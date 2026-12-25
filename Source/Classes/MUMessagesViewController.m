// Copyright 2009-2026 The 'Mumble for iOS' Developers. All rights reserved.
// Use of this source code is governed by the BSD-style license in LICENSE.
// Live bubble extraction, decoupled horizontal/vertical springs, and 4-track `textScaleDip`
// adapted with attribution from Telegram for iOS (`ChatMessageTransitionNode.swift`, Resources/Legal.txt).
@import UniformTypeIdentifiers;
@import UserNotifications;
@import PhotosUI;
@import ImageIO;
@import QuartzCore;

#import "MUApplicationDelegate.h"
#import "MLClient.h"
#import "MUMessagesViewController.h"
#import "MUTextMessage.h"
#import "MUTextMessageProcessor.h"
#import "MUMessageBubbleTableViewCell.h"
#import "MUMessageRecipientViewController.h"
#import "MUMessageAttachmentViewController.h"
#import "MUImageViewController.h"
#import "MUMessagesDatabase.h"
#import "MUImage.h"
#import "MUInterface.h"

static const NSTimeInterval MUMessageClusterWindowSeconds = 120.0, MUMessageTimeSeparatorSeconds = 900.0;

static NSString *MUEscapeHTMLAttribute(NSString *str) {
    if (!str.length) return @"";
    NSString *o = [[[[str stringByReplacingOccurrencesOfString:@"&" withString:@"&amp;"] stringByReplacingOccurrencesOfString:@"<" withString:@"&lt;"] stringByReplacingOccurrencesOfString:@">" withString:@"&gt;"] stringByReplacingOccurrencesOfString:@"\"" withString:@"&quot;"];
    return [o stringByReplacingOccurrencesOfString:@"'" withString:@"&apos;"];
}
static NSString *MUFormatDate(NSDate *date, BOOL separator) {
    if (!date) return nil;
    static NSDateFormatter *shortFmt, *sepFmt; static dispatch_once_t once;
    dispatch_once(&once, ^{ shortFmt = [NSDateFormatter new]; shortFmt.dateStyle = NSDateFormatterNoStyle; shortFmt.timeStyle = NSDateFormatterShortStyle; sepFmt = [NSDateFormatter new]; sepFmt.dateStyle = NSDateFormatterMediumStyle; sepFmt.timeStyle = NSDateFormatterShortStyle; sepFmt.doesRelativeDateFormatting = YES; });
    NSDateFormatter *fmt = separator ? sepFmt : shortFmt; NSLocale *loc = NSLocale.autoupdatingCurrentLocale; NSTimeZone *tz = NSTimeZone.localTimeZone;
    if (![fmt.locale isEqual:loc] || ![fmt.timeZone isEqual:tz]) { fmt.locale = loc; fmt.timeZone = tz; }
    return [fmt stringFromDate:date];
}
static void MUAddFlightSpring(CALayer *l, NSString *k, NSString *kp, id f, id t, CGFloat st, CGFloat d, CFTimeInterval dur, BOOL add, CFTimeInterval beg, BOOL keep) { [l addAnimation:MUMakeProMotionSpring(kp, f, t, st, d, dur, add, beg, keep) forKey:k]; }

@interface MUMessageLiveTransitionHostView : UIView { UIView *_preSQLiteBridgeBubble, *_preSQLiteBridgeText; }
@property(nonatomic,weak) MUMessageBubbleTableViewCell *sourceCell; @property(nonatomic) CGFloat settledHalfHeight; @property(nonatomic) NSUInteger flightGeneration;
- (instancetype)initWithCapsuleFrame:(CGRect)f composerViewSnapshot:(UIView *)snap textFrameInCapsule:(CGRect)tf initialFillColor:(UIColor *)fill;
- (void)clearPreSQLiteBridge;
@end
@implementation MUMessageLiveTransitionHostView
- (instancetype)initWithCapsuleFrame:(CGRect)f composerViewSnapshot:(UIView *)snap textFrameInCapsule:(CGRect)tf initialFillColor:(UIColor *)fill {
    if (!(self = [super initWithFrame:f])) return nil;
    self.userInteractionEnabled = self.opaque = self.clipsToBounds = NO; self.backgroundColor = UIColor.clearColor;
    _preSQLiteBridgeBubble = [[UIView alloc] initWithFrame:CGRectMake(0, 0, f.size.width, f.size.height)]; _preSQLiteBridgeBubble.userInteractionEnabled = NO;
    MUStyleContinuousLayer(_preSQLiteBridgeBubble, fill ?: UIColor.secondarySystemFillColor, MIN(18.0, f.size.height * 0.5), NO); [self addSubview:_preSQLiteBridgeBubble];
    if (snap) { _preSQLiteBridgeText = snap; snap.userInteractionEnabled = NO; snap.frame = tf; [self addSubview:snap]; }
    return self;
}
- (void)clearPreSQLiteBridge { [_preSQLiteBridgeBubble removeFromSuperview]; _preSQLiteBridgeBubble = nil; [_preSQLiteBridgeText removeFromSuperview]; _preSQLiteBridgeText = nil; }
@end

@interface MUMessagesFlightSnapshot : NSObject
@property(nonatomic) CGRect startCapsuleFrameInView, textFrameInCapsule; @property(nonatomic,strong) UIView *composerContentSnapshot; @property(nonatomic,strong) UIColor *initialFillColor; @property(nonatomic,strong) MUMessageLiveTransitionHostView *flightView;
@end
@implementation MUMessagesFlightSnapshot @end

@interface MUMessagesViewController () <UITableViewDelegate, UITableViewDataSource, UITableViewDataSourcePrefetching, MLServerModelDelegate, UITextViewDelegate, PHPickerViewControllerDelegate, MUMessageBubbleTableViewCellDelegate, MUMessageRecipientViewControllerDelegate> {
    MLServerModel *_model; UITableView *_tableView; UIView *_textBarView, *_inputContainer, *_replyComposerBanner, *_replyComposerAccent;
    UITextView *_textView; UILabel *_placeholderLabel, *_replyComposerTitleLabel, *_replyComposerPreviewLabel;
    UIButton *_attachmentButton, *_removePhotoButton, *_sendButton, *_recipientButton, *_replyComposerCloseButton;
    UIImageView *_photoPreview; UIImage *_pendingPhoto;
    BOOL _loadingPhoto, _preparingPhoto, _sendButtonShown, _followKeyboardChanges, _sessionReconnecting;
    NSUInteger _photoGeneration, _storeGeneration, _dateCacheEpoch;
    NSLayoutConstraint *_textViewTop, *_textViewLeading, *_photoPreviewWidth, *_photoPreviewHeight, *_inputTopToReply, *_inputTrailingConstraint, *_recipientHeight, *_composerHeight, *_keyboardBottom, *_replyBannerHeight;
    __weak UIView *_keyboardHost; NSString *_receiverName, *_pendingReplyAuthor, *_pendingReplyPreview; MUMessagesDatabase *_msgdb;
    NSMutableIndexSet *_hiddenFlightRows, *_revealedInvisibleInkRows;
    NSMutableDictionary<NSNumber *, MUMessageLiveTransitionHostView *> *_activeFlightOverlaysByRow;
    NSMutableArray<MUMessageLiveTransitionHostView *> *_unassignedFlightViews;
    MLChannel *_channel; MLUser *_user; CGFloat _messageLayoutWidth, _lastTableHeight, _lastComposerInset;
    NSMutableDictionary<NSNumber *, NSNumber *> *_messageHeights, *_rowLayoutTokens; NSMutableDictionary<NSNumber *, id> *_rowLayouts;
    NSMutableDictionary<NSNumber *, NSString *> *_shortTimeCache, *_sepTimeCache;
}
@end

@implementation MUMessagesViewController

- (id)initWithServerModel:(MLServerModel *)model {
    if (!(self = [super init])) return nil;
    _model = model; [_model addDelegate:self];
    _msgdb = [self makeMessageStore];
    _messageHeights = [NSMutableDictionary dictionary]; _rowLayouts = [NSMutableDictionary dictionary]; _rowLayoutTokens = [NSMutableDictionary dictionary];
    _shortTimeCache = [NSMutableDictionary dictionary]; _sepTimeCache = [NSMutableDictionary dictionary];
    _hiddenFlightRows = [NSMutableIndexSet indexSet]; _revealedInvisibleInkRows = [NSMutableIndexSet indexSet];
    _activeFlightOverlaysByRow = [NSMutableDictionary dictionary]; _unassignedFlightViews = [NSMutableArray array];
    for (NSNotificationName n in @[NSCurrentLocaleDidChangeNotification, NSSystemTimeZoneDidChangeNotification, UIApplicationSignificantTimeChangeNotification])
        [NSNotificationCenter.defaultCenter addObserver:self selector:@selector(invalidateDateCaches) name:n object:nil];
    return self;
}
- (void)dealloc { [_model removeDelegate:self]; [NSNotificationCenter.defaultCenter removeObserver:self]; }
- (BOOL)isComposerFirstResponder { return _textView.isFirstResponder; }
- (CGFloat)tableContentWidth { return CGRectGetWidth(_tableView.bounds) - _tableView.safeAreaInsets.left - _tableView.safeAreaInsets.right; }
- (void)invalidateLayoutCaches { [_messageHeights removeAllObjects]; [_rowLayouts removeAllObjects]; [_rowLayoutTokens removeAllObjects]; }
- (void)invalidateRowLayout:(NSInteger)row { NSNumber *k = @(row); [_messageHeights removeObjectForKey:k]; [_rowLayouts removeObjectForKey:k]; [_rowLayoutTokens removeObjectForKey:k]; }
- (void)invalidateDateCaches { _dateCacheEpoch++; [_shortTimeCache removeAllObjects]; [_sepTimeCache removeAllObjects]; [self invalidateLayoutCaches]; [_tableView reloadData]; }

- (void)teardownFlightView:(MUMessageLiveTransitionHostView *)fv { if (!fv) return; fv.flightGeneration++; [fv.layer removeAllAnimations]; [fv.sourceCell restoreExtractedClusterContainer]; [fv removeFromSuperview]; }
- (void)cancelAllFlightAnimations {
    for (MUMessageLiveTransitionHostView *fv in _unassignedFlightViews) [self teardownFlightView:fv];
    [_unassignedFlightViews removeAllObjects];
    for (NSNumber *k in [_activeFlightOverlaysByRow allKeys]) [self teardownFlightView:_activeFlightOverlaysByRow[k]];
    [_activeFlightOverlaysByRow removeAllObjects]; [_hiddenFlightRows removeAllIndexes];
    for (UITableViewCell *cell in _tableView.visibleCells) {
        [cell.contentView.layer removeAllAnimations]; cell.contentView.transform = CGAffineTransformIdentity; cell.contentView.alpha = 1.0;
        if ([cell isKindOfClass:MUMessageBubbleTableViewCell.class]) { MUMessageBubbleTableViewCell *b = (MUMessageBubbleTableViewCell *)cell; [b restoreExtractedClusterContainer]; b.flightContentHidden = NO; }
    }
}
- (void)clearAllMessages {
    [self cancelAllFlightAnimations]; [_revealedInvisibleInkRows removeAllIndexes]; _msgdb = [self makeMessageStore]; _storeGeneration++;
    [self invalidateLayoutCaches]; [_shortTimeCache removeAllObjects]; [_sepTimeCache removeAllObjects]; [self clearPendingReplyAnimated:NO]; [_tableView reloadData];
}
- (MUMessagesDatabase *)makeMessageStore {
    MUMessagesDatabase *store = [MUMessagesDatabase new]; __weak MUMessagesViewController *weakSelf = self; __weak MUMessagesDatabase *weakStore = store;
    store.messageDidLoad = ^(NSInteger row, MUTextMessage *message) {
        MUMessagesViewController *c = weakSelf; if (!c || c->_msgdb != weakStore) return;
        MUMessageBubbleTableViewCell *cell = [c->_tableView cellForRowAtIndexPath:[NSIndexPath indexPathForRow:row inSection:0]]; if (!cell) return;
        [cell applyConfiguration:[c cellConfigurationForRow:row width:[c tableContentWidth]] animateTailMorph:NO];
        cell.flightContentHidden = [c->_hiddenFlightRows containsIndex:row]; [cell updateViewportGradientInScrollView:c->_tableView];
    };
    return store;
}
- (void)storeMessage:(MLTextMessage *)msg heading:(NSString *)heading senderName:(NSString *)senderName senderSession:(NSUInteger)senderSession clusterKey:(NSString *)clusterKey isDirectMessage:(BOOL)isDM isCustomDestination:(BOOL)isCustom sentBySelf:(BOOL)sentBySelf flightSnapshot:(MUMessagesFlightSnapshot *)flight {
    MUMessagesDatabase *store = _msgdb; __weak MUMessagesViewController *weakSelf = self;
    [store addMessage:msg withHeading:heading senderName:senderName senderSession:senderSession clusterKey:clusterKey isDirectMessage:isDM isCustomDestination:isCustom sentBySelf:sentBySelf completion:^(MUTextMessage *stored) {
        MUMessagesViewController *c = weakSelf; if (c && c->_msgdb == store) [c appendLastMessage:stored sentBySelf:sentBySelf flightSnapshot:flight];
    }];
}

- (void)viewDidLoad {
    [super viewDidLoad];
    self.view.backgroundColor = UIColor.systemBackgroundColor;
    _tableView = [[UITableView alloc] initWithFrame:CGRectZero style:UITableViewStylePlain];
    _tableView.backgroundColor = UIColor.systemBackgroundColor; _tableView.separatorStyle = UITableViewCellSeparatorStyleNone;
    _tableView.estimatedRowHeight = _tableView.estimatedSectionHeaderHeight = _tableView.estimatedSectionFooterHeight = 0;
    _tableView.contentInsetAdjustmentBehavior = UIScrollViewContentInsetAdjustmentNever;
    _tableView.contentInset = UIEdgeInsetsMake(8, 0, 8, 0);
    _tableView.keyboardDismissMode = UIScrollViewKeyboardDismissModeInteractive;
    _tableView.delegate = self; _tableView.dataSource = self; _tableView.prefetchDataSource = self;
    [self.view addSubview:_tableView];

    _textBarView = [UIView new]; _textBarView.backgroundColor = UIColor.clearColor; _textBarView.opaque = NO;
    [self.view addSubview:_textBarView];

    _recipientButton = [UIButton buttonWithType:UIButtonTypeSystem];
    [_recipientButton addTarget:self action:@selector(showRecipientPicker:) forControlEvents:UIControlEventTouchUpInside];
    _recipientButton.contentHorizontalAlignment = UIControlContentHorizontalAlignmentLeading;
    [_textBarView addSubview:_recipientButton];

    _replyComposerBanner = [UIView new];
    MUStyleContinuousLayer(_replyComposerBanner, [UIColor.secondarySystemFillColor colorWithAlphaComponent:0.85], 14.0, YES);
    _replyComposerBanner.hidden = YES; [_textBarView addSubview:_replyComposerBanner];
    _replyComposerAccent = [UIView new]; _replyComposerAccent.backgroundColor = UIColor.systemBlueColor; _replyComposerAccent.layer.cornerRadius = 1.5;
    _replyComposerTitleLabel = MUMakeLabel(1, NSTextAlignmentNatural, UIColor.labelColor, NO);
    _replyComposerPreviewLabel = MUMakeLabel(1, NSTextAlignmentNatural, UIColor.secondaryLabelColor, NO);
    _replyComposerCloseButton = [UIButton buttonWithType:UIButtonTypeSystem];
    [_replyComposerCloseButton setImage:[UIImage systemImageNamed:@"xmark.circle.fill" withConfiguration:[UIImageSymbolConfiguration configurationWithPointSize:14 weight:UIImageSymbolWeightSemibold]] forState:UIControlStateNormal];
    _replyComposerCloseButton.tintColor = UIColor.secondaryLabelColor; _replyComposerCloseButton.accessibilityLabel = NSLocalizedString(@"Dismiss", nil);
    [_replyComposerCloseButton addTarget:self action:@selector(dismissReplyBannerClicked:) forControlEvents:UIControlEventTouchUpInside];
    for (UIView *v in @[_replyComposerAccent, _replyComposerTitleLabel, _replyComposerPreviewLabel, _replyComposerCloseButton]) [_replyComposerBanner addSubview:v];

    _attachmentButton = [UIButton buttonWithType:UIButtonTypeSystem];
    UIButtonConfiguration *addCfg = MUMakeCapsuleButtonConfig(NO, nil, UIColor.labelColor, @"plus", 18, UIImageSymbolWeightRegular, NSDirectionalEdgeInsetsMake(10, 10, 10, 10));
    addCfg.buttonSize = UIButtonConfigurationSizeSmall; _attachmentButton.configuration = addCfg;
    _attachmentButton.accessibilityLabel = NSLocalizedString(@"Add Photo", nil);
    [_attachmentButton addTarget:self action:@selector(showPhotoPicker:) forControlEvents:UIControlEventTouchUpInside];
    [_textBarView addSubview:_attachmentButton];

    UIVisualEffect *effect = [UIBlurEffect effectWithStyle:UIBlurEffectStyleSystemMaterial];
#if __IPHONE_OS_VERSION_MAX_ALLOWED >= 260000
    if (@available(iOS 26.0, *)) effect = [UIGlassEffect effectWithStyle:UIGlassEffectStyleRegular];
#endif
    UIVisualEffectView *inputMaterial = [[UIVisualEffectView alloc] initWithEffect:effect];
    _inputContainer = inputMaterial; _inputContainer.backgroundColor = UIColor.clearColor; _inputContainer.clipsToBounds = YES;
#if __IPHONE_OS_VERSION_MAX_ALLOWED >= 260000
    if (@available(iOS 26.0, *)) _inputContainer.cornerConfiguration = [UICornerConfiguration capsuleConfigurationWithMaximumRadius:24]; else
#endif
        _inputContainer.layer.cornerRadius = 24;
    [_textBarView addSubview:_inputContainer];

    _textView = [UITextView new]; _textView.backgroundColor = UIColor.clearColor; _textView.textColor = UIColor.labelColor;
    _textView.adjustsFontForContentSizeCategory = YES; _textView.contentInsetAdjustmentBehavior = UIScrollViewContentInsetAdjustmentNever;
    _textView.textContainerInset = UIEdgeInsetsMake(11, 0, 11, 0); _textView.textContainer.lineFragmentPadding = 0;
    _textView.scrollEnabled = NO; _textView.delegate = self; _textView.accessibilityLabel = NSLocalizedString(@"Message", nil);
    [inputMaterial.contentView addSubview:_textView];

    _placeholderLabel = MUMakeLabel(1, NSTextAlignmentNatural, UIColor.placeholderTextColor, NO);
    _placeholderLabel.text = NSLocalizedString(@"Message", nil); _placeholderLabel.userInteractionEnabled = NO;
    [_textView addSubview:_placeholderLabel];

    _sendButton = [UIButton buttonWithType:UIButtonTypeSystem];
    UIButtonConfiguration *sendCfg = MUMakeCapsuleButtonConfig(YES, UIColor.systemBlueColor, UIColor.whiteColor, @"arrow.up", 16, UIImageSymbolWeightSemibold, NSDirectionalEdgeInsetsMake(10, 10, 10, 10));
    sendCfg.buttonSize = UIButtonConfigurationSizeSmall; _sendButton.configuration = sendCfg;
    _sendButton.accessibilityLabel = NSLocalizedString(@"Send", nil); _sendButton.showsMenuAsPrimaryAction = NO; _sendButton.menu = [self buildSendWithEffectMenu];
    [_sendButton addTarget:self action:@selector(sendMessage:) forControlEvents:UIControlEventTouchUpInside];
    [_textBarView addSubview:_sendButton];

    _photoPreview = [UIImageView new]; _photoPreview.contentMode = UIViewContentModeScaleAspectFill;
    _photoPreview.clipsToBounds = YES; _photoPreview.layer.cornerRadius = 12; _photoPreview.hidden = YES;
    [inputMaterial.contentView addSubview:_photoPreview];

    _removePhotoButton = [UIButton buttonWithType:UIButtonTypeSystem];
    UIButtonConfiguration *rem = [UIButtonConfiguration plainButtonConfiguration];
    rem.image = [UIImage systemImageNamed:@"xmark" withConfiguration:[UIImageSymbolConfiguration configurationWithPointSize:12 weight:UIImageSymbolWeightSemibold]];
    rem.baseForegroundColor = UIColor.labelColor; rem.background.backgroundColor = UIColor.systemBackgroundColor;
    rem.background.backgroundInsets = NSDirectionalEdgeInsetsMake(8, 8, 8, 8); rem.background.cornerRadius = 14;
    rem.background.strokeColor = UIColor.separatorColor; rem.background.strokeWidth = 1; rem.cornerStyle = UIButtonConfigurationCornerStyleFixed;
    _removePhotoButton.configuration = rem; _removePhotoButton.accessibilityLabel = NSLocalizedString(@"Remove Photo", nil); _removePhotoButton.hidden = YES;
    [_removePhotoButton addTarget:self action:@selector(removePhoto:) forControlEvents:UIControlEventTouchUpInside];
    [_textBarView addSubview:_removePhotoButton];

    for (UIView *v in @[_tableView, _textBarView, _recipientButton, _replyComposerBanner, _replyComposerAccent, _replyComposerTitleLabel, _replyComposerPreviewLabel, _replyComposerCloseButton, _attachmentButton, _inputContainer, _textView, _placeholderLabel, _sendButton, _photoPreview, _removePhotoButton]) v.translatesAutoresizingMaskIntoConstraints = NO;

    UILayoutGuide *safe = self.view.safeAreaLayoutGuide; self.view.keyboardLayoutGuide.followsUndockedKeyboard = YES;
    _composerHeight = [_textBarView.heightAnchor constraintEqualToConstant:78]; _recipientHeight = [_recipientButton.heightAnchor constraintEqualToConstant:44];
    _replyBannerHeight = [_replyComposerBanner.heightAnchor constraintEqualToConstant:0];
    _inputTopToReply = [_inputContainer.topAnchor constraintEqualToAnchor:_replyComposerBanner.bottomAnchor constant:0];
    _inputTrailingConstraint = [_inputContainer.trailingAnchor constraintEqualToAnchor:_textBarView.trailingAnchor constant:-10];
    _textViewTop = [_textView.topAnchor constraintEqualToAnchor:_inputContainer.topAnchor]; _textViewLeading = [_textView.leadingAnchor constraintEqualToAnchor:_inputContainer.leadingAnchor constant:14];
    _photoPreviewWidth = [_photoPreview.widthAnchor constraintEqualToConstant:96]; _photoPreviewHeight = [_photoPreview.heightAnchor constraintEqualToConstant:96];
    _keyboardHost = self.view; _keyboardBottom = [_textBarView.bottomAnchor constraintEqualToAnchor:self.view.keyboardLayoutGuide.topAnchor]; _keyboardBottom.priority = 999;

    [NSLayoutConstraint activateConstraints:@[
        [_tableView.topAnchor constraintEqualToAnchor:safe.topAnchor], [_tableView.leadingAnchor constraintEqualToAnchor:safe.leadingAnchor],
        [_tableView.trailingAnchor constraintEqualToAnchor:safe.trailingAnchor], [_tableView.bottomAnchor constraintEqualToAnchor:_textBarView.bottomAnchor],
        [_textBarView.leadingAnchor constraintEqualToAnchor:safe.leadingAnchor], [_textBarView.trailingAnchor constraintEqualToAnchor:safe.trailingAnchor],
        _keyboardBottom, [_textBarView.bottomAnchor constraintLessThanOrEqualToAnchor:safe.bottomAnchor], [_textBarView.topAnchor constraintGreaterThanOrEqualToAnchor:safe.topAnchor],
        _composerHeight, _recipientHeight,
        [_recipientButton.leadingAnchor constraintEqualToAnchor:_inputContainer.leadingAnchor constant:12], [_recipientButton.trailingAnchor constraintLessThanOrEqualToAnchor:_inputContainer.trailingAnchor], [_recipientButton.topAnchor constraintEqualToAnchor:_textBarView.topAnchor constant:4],
        [_replyComposerBanner.topAnchor constraintEqualToAnchor:_recipientButton.bottomAnchor constant:2], [_replyComposerBanner.leadingAnchor constraintEqualToAnchor:_inputContainer.leadingAnchor], [_replyComposerBanner.trailingAnchor constraintEqualToAnchor:_inputContainer.trailingAnchor], _replyBannerHeight,
        [_replyComposerAccent.leadingAnchor constraintEqualToAnchor:_replyComposerBanner.leadingAnchor constant:10], [_replyComposerAccent.topAnchor constraintEqualToAnchor:_replyComposerBanner.topAnchor constant:7], [_replyComposerAccent.bottomAnchor constraintEqualToAnchor:_replyComposerBanner.bottomAnchor constant:-7], [_replyComposerAccent.widthAnchor constraintEqualToConstant:3],
        [_replyComposerCloseButton.trailingAnchor constraintEqualToAnchor:_replyComposerBanner.trailingAnchor constant:-6], [_replyComposerCloseButton.centerYAnchor constraintEqualToAnchor:_replyComposerBanner.centerYAnchor], [_replyComposerCloseButton.widthAnchor constraintEqualToConstant:32], [_replyComposerCloseButton.heightAnchor constraintEqualToConstant:32],
        [_replyComposerTitleLabel.leadingAnchor constraintEqualToAnchor:_replyComposerAccent.trailingAnchor constant:8], [_replyComposerTitleLabel.trailingAnchor constraintEqualToAnchor:_replyComposerCloseButton.leadingAnchor constant:-4], [_replyComposerTitleLabel.topAnchor constraintEqualToAnchor:_replyComposerBanner.topAnchor constant:5],
        [_replyComposerPreviewLabel.leadingAnchor constraintEqualToAnchor:_replyComposerTitleLabel.leadingAnchor], [_replyComposerPreviewLabel.trailingAnchor constraintEqualToAnchor:_replyComposerTitleLabel.trailingAnchor], [_replyComposerPreviewLabel.topAnchor constraintEqualToAnchor:_replyComposerTitleLabel.bottomAnchor constant:1],
        _inputTopToReply, [_inputContainer.leadingAnchor constraintEqualToAnchor:_textBarView.leadingAnchor constant:60], _inputTrailingConstraint, [_inputContainer.bottomAnchor constraintEqualToAnchor:_textBarView.bottomAnchor constant:-8],
        [_attachmentButton.leadingAnchor constraintEqualToAnchor:_textBarView.leadingAnchor constant:8], [_attachmentButton.centerYAnchor constraintEqualToAnchor:_sendButton.centerYAnchor], [_attachmentButton.widthAnchor constraintEqualToConstant:44], [_attachmentButton.heightAnchor constraintEqualToConstant:44],
        [_sendButton.trailingAnchor constraintEqualToAnchor:_textBarView.trailingAnchor constant:-8], [_sendButton.bottomAnchor constraintEqualToAnchor:_textBarView.bottomAnchor constant:-9], [_sendButton.widthAnchor constraintEqualToConstant:44], [_sendButton.heightAnchor constraintEqualToConstant:44],
        _textViewLeading, [_textView.trailingAnchor constraintEqualToAnchor:_inputContainer.trailingAnchor constant:-14], _textViewTop, [_textView.bottomAnchor constraintEqualToAnchor:_inputContainer.bottomAnchor],
        [_placeholderLabel.leadingAnchor constraintEqualToAnchor:_textView.leadingAnchor], [_placeholderLabel.topAnchor constraintEqualToAnchor:_textView.topAnchor constant:11], [_placeholderLabel.trailingAnchor constraintLessThanOrEqualToAnchor:_textView.trailingAnchor],
        [_photoPreview.leadingAnchor constraintEqualToAnchor:_inputContainer.leadingAnchor constant:12], [_photoPreview.topAnchor constraintEqualToAnchor:_inputContainer.topAnchor constant:10], _photoPreviewWidth, _photoPreviewHeight,
        [_removePhotoButton.centerXAnchor constraintEqualToAnchor:_photoPreview.trailingAnchor constant:-14], [_removePhotoButton.centerYAnchor constraintEqualToAnchor:_photoPreview.topAnchor constant:14], [_removePhotoButton.widthAnchor constraintEqualToConstant:44], [_removePhotoButton.heightAnchor constraintEqualToConstant:44]
    ]];

    [self updateComposerAppearance];
    [self setReceiverName:_model.connectedUser.channel.channelName];
    [self registerForTraitChanges:@[UITraitPreferredContentSizeCategory.class, UITraitUserInterfaceStyle.class, UITraitAccessibilityContrast.class] withHandler:^(__kindof MUMessagesViewController *c, UITraitCollection *prev) {
        [c updateComposerAppearance]; [c invalidateLayoutCaches]; [c->_tableView reloadData];
    }];
}

- (UIMenu *)buildSendWithEffectMenu {
    __weak MUMessagesViewController *weakSelf = self;
    return [UIMenu menuWithTitle:NSLocalizedString(@"Send with Effect", nil) children:@[
        MUMakeAction(NSLocalizedString(@"Slam", nil), @"exclamationmark.bubble.fill", 0, 0, ^{ [weakSelf sendMessageWithEffect:@"slam"]; }),
        MUMakeAction(NSLocalizedString(@"Gentle", nil), @"sparkles", 0, 0, ^{ [weakSelf sendMessageWithEffect:@"gentle"]; }),
        MUMakeAction(NSLocalizedString(@"Invisible Ink", nil), @"eye.slash.fill", 0, 0, ^{ [weakSelf sendMessageWithEffect:@"invisible_ink"]; })
    ]];
}
- (void)updateComposerAppearance {
    _textView.font = _placeholderLabel.font = [UIFont preferredFontForTextStyle:UIFontTextStyleBody compatibleWithTraitCollection:self.traitCollection];
    UIFont *cap = [UIFont preferredFontForTextStyle:UIFontTextStyleCaption1 compatibleWithTraitCollection:self.traitCollection];
    _recipientButton.titleLabel.font = _replyComposerPreviewLabel.font = cap;
    _recipientHeight.constant = MAX(44, ceil(cap.lineHeight) + 12);
    _replyComposerTitleLabel.font = [UIFont systemFontOfSize:cap.pointSize weight:UIFontWeightSemibold];
    [self updateComposerHeight]; [self updateSendButton];
}
- (void)updateComposerHeight {
    CGFloat minimum = MAX(46, ceil(_textView.font.lineHeight) + 22), available = CGFLOAT_MAX;
    if (self.view.window && !CGRectIsEmpty(self.view.bounds)) {
        UIView *host = _keyboardHost ?: self.view;
        CGRect kb = [host convertRect:host.keyboardLayoutGuide.layoutFrame toView:self.view], safe = self.view.safeAreaLayoutGuide.layoutFrame;
        available = MAX(0, MIN(CGRectGetMaxY(safe), CGRectGetMinY(kb)) - CGRectGetMinY(safe));
    }
    BOOL hasReply = _pendingReplyPreview.length > 0;
    CGFloat replyH = hasReply ? 44.0 : 0.0, replyGap = hasReply ? 6.0 : 3.0;
    _replyBannerHeight.constant = replyH; _inputTopToReply.constant = replyGap; _replyComposerBanner.hidden = !hasReply;
    CGFloat fixedHeight = _recipientHeight.constant + 14.0 + replyH + replyGap;
    BOOL inlinePhoto = _pendingPhoto && available < minimum + 114 + fixedHeight;
    _textViewLeading.constant = inlinePhoto ? 78 : 14; _textViewTop.constant = _pendingPhoto && !inlinePhoto ? 114 : 0;
    _photoPreviewWidth.constant = _photoPreviewHeight.constant = inlinePhoto ? 44 : 96;
    if (inlinePhoto) minimum = MAX(minimum, 64);
    CGFloat w = _inputContainer.bounds.size.width - _textViewLeading.constant - 14;
    if (w < 1) w = MAX(100, self.view.bounds.size.width - 150 - (_textViewLeading.constant - 14));
    CGFloat measured = ceil([_textView sizeThatFits:CGSizeMake(w, CGFLOAT_MAX)].height);
    CGFloat maximum = MAX(minimum, MIN(160, ceil(_textView.font.lineHeight * 5) + 22));
    CGFloat textH = MAX(minimum, MIN(maximum, measured));
    if (available > 0) textH = MAX(44, MIN(textH, available - fixedHeight - _textViewTop.constant));
    BOOL shouldScroll = measured > textH;
    if (_textView.scrollEnabled != shouldScroll) _textView.scrollEnabled = shouldScroll;
    if (!shouldScroll && !CGPointEqualToPoint(_textView.contentOffset, CGPointZero)) _textView.contentOffset = CGPointZero;
    _composerHeight.constant = textH + _textViewTop.constant + fixedHeight;
}
- (void)setPendingReplyWithAuthor:(NSString *)author preview:(NSString *)preview {
    _pendingReplyAuthor = [author copy]; _pendingReplyPreview = [preview copy];
    _replyComposerTitleLabel.text = author.length ? [NSString stringWithFormat:NSLocalizedString(@"Replying to %@", nil), author] : NSLocalizedString(@"Reply", nil);
    _replyComposerPreviewLabel.text = preview; [self updateComposerHeight];
    if (!UIAccessibilityIsReduceMotionEnabled() && self.view.window) [UIView animateWithDuration:0.26 delay:0 usingSpringWithDamping:0.82 initialSpringVelocity:0 options:UIViewAnimationOptionBeginFromCurrentState animations:^{ [self.view layoutIfNeeded]; } completion:nil];
    if (self.view.window) [_textView becomeFirstResponder];
}
- (void)clearPendingReplyAnimated:(BOOL)animated {
    if (!_pendingReplyPreview && !_pendingReplyAuthor) return;
    _pendingReplyAuthor = _pendingReplyPreview = nil; [self updateComposerHeight];
    if (animated && !UIAccessibilityIsReduceMotionEnabled() && self.view.window) [UIView animateWithDuration:0.22 animations:^{ [self.view layoutIfNeeded]; }];
}
- (void)dismissReplyBannerClicked:(id)sender { [self clearPendingReplyAnimated:YES]; }
- (void)textViewDidChange:(UITextView *)textView { [self updateComposerHeight]; [self updateSendButtonAnimated:YES]; }
- (void)textViewDidBeginEditing:(UITextView *)textView { _followKeyboardChanges = _tableView.contentOffset.y >= [self bottomMessageOffset].y - 80; }
- (void)updateSendButton { [self updateSendButtonAnimated:NO]; }
- (void)updateSendButtonAnimated:(BOOL)animated {
    BOOL hasContent = [_textView.text stringByTrimmingCharactersInSet:NSCharacterSet.whitespaceAndNewlineCharacterSet].length > 0 || _pendingPhoto != nil;
    _sendButton.enabled = !_sessionReconnecting && hasContent && _receiverName.length > 0 && !_loadingPhoto && !_preparingPhoto;
    _placeholderLabel.hidden = _textView.text.length > 0;
    _attachmentButton.enabled = !_loadingPhoto && !_preparingPhoto;
    _recipientButton.enabled = _removePhotoButton.enabled = !_preparingPhoto;
    UIButtonConfiguration *add = _attachmentButton.configuration;
    if (add.showsActivityIndicator != _loadingPhoto) { add.showsActivityIndicator = _loadingPhoto; _attachmentButton.configuration = add; }
    _sendButton.accessibilityHint = _receiverName;

    BOOL show = hasContent || _loadingPhoto || _preparingPhoto;
    CGFloat targetTrailing = show ? -60.0 : -10.0;
    BOOL changed = (_sendButtonShown != show) || (fabs(_inputTrailingConstraint.constant - targetTrailing) > 0.5);
    _sendButtonShown = show; _inputTrailingConstraint.constant = targetTrailing; _sendButton.userInteractionEnabled = show;
    void (^apply)(void) = ^{ self->_sendButton.alpha = show ? 1.0 : 0.0; self->_sendButton.transform = show ? CGAffineTransformIdentity : CGAffineTransformMakeScale(0.18, 0.18); };
    if (animated && changed && self.view.window && !UIAccessibilityIsReduceMotionEnabled()) {
        [UIView animateWithDuration:0.28 delay:0 usingSpringWithDamping:0.74 initialSpringVelocity:0.3 options:UIViewAnimationOptionBeginFromCurrentState | UIViewAnimationOptionAllowUserInteraction animations:^{ apply(); [self->_textBarView layoutIfNeeded]; } completion:nil];
    } else apply();
}

- (void)viewDidLayoutSubviews {
    [super viewDidLayoutSubviews];
    UIView *kbHost = self.navigationController.view ?: self.view;
    if ([self.view isDescendantOfView:kbHost] && (_keyboardHost != kbHost || !_keyboardBottom.active)) {
        _keyboardBottom.active = NO; _keyboardHost = kbHost; kbHost.keyboardLayoutGuide.followsUndockedKeyboard = YES;
        _keyboardBottom = [_textBarView.bottomAnchor constraintEqualToAnchor:kbHost.keyboardLayoutGuide.topAnchor];
        _keyboardBottom.priority = 999; _keyboardBottom.active = YES;
    }
    [self updateComposerHeight];
    CGFloat w = [self tableContentWidth];
    if (w > 0 && w != _messageLayoutWidth) {
        [self cancelAllFlightAnimations];
        BOOL atBottom = _tableView.contentOffset.y >= [self bottomMessageOffset].y - 80;
        NSIndexPath *anchor = _tableView.indexPathsForVisibleRows.firstObject;
        CGFloat dist = anchor ? _tableView.contentOffset.y - [_tableView rectForRowAtIndexPath:anchor].origin.y : 0;
        _messageLayoutWidth = w; [self invalidateLayoutCaches]; [_tableView reloadData]; [_tableView layoutIfNeeded];
        if (atBottom) [_tableView setContentOffset:[self bottomMessageOffset] animated:NO];
        else if (anchor && anchor.row < [_tableView numberOfRowsInSection:0]) {
            CGFloat off = MIN([self bottomMessageOffset].y, MAX(-_tableView.adjustedContentInset.top, [_tableView rectForRowAtIndexPath:anchor].origin.y + dist));
            [_tableView setContentOffset:CGPointMake(0, off) animated:NO];
        }
    }
    CGFloat h = _tableView.bounds.size.height, inset = _textBarView.bounds.size.height + 8;
    if (h != _lastTableHeight || inset != _lastComposerInset) {
        _lastTableHeight = h; _lastComposerInset = inset;
        _tableView.contentInset = UIEdgeInsetsMake(8, 0, inset, 0); _tableView.verticalScrollIndicatorInsets = UIEdgeInsetsMake(0, 0, inset, 0);
        BOOL inFlight = _activeFlightOverlaysByRow.count > 0 || _unassignedFlightViews.count > 0;
        if (!inFlight && _followKeyboardChanges && _textView.isFirstResponder && !_tableView.isDragging && !_tableView.isDecelerating)
            [_tableView setContentOffset:[self bottomMessageOffset] animated:NO];
    }
    [self updateVisibleBubbleViewportColors];
}

- (void)setReceiverName:(NSString *)receiver {
    if (_preparingPhoto) { ++_photoGeneration; _preparingPhoto = NO; _textView.editable = YES; }
    _receiverName = [receiver copy];
    [_recipientButton setTitle:receiver.length ? [NSString stringWithFormat:NSLocalizedString(@"To %@", @"Message recipient title"), receiver] : NSLocalizedString(@"Choose Recipient", nil) forState:UIControlStateNormal];
    [_recipientButton setImage:[MUImage symbolNamed:@"chevron.down" pointSize:9] forState:UIControlStateNormal];
    _recipientButton.tintColor = _user ? UIColor.systemIndigoColor : UIColor.secondaryLabelColor;
    _recipientButton.accessibilityLabel = NSLocalizedString(@"Choose Recipient", nil); _recipientButton.accessibilityValue = receiver;
    [self updateSendButton];
}
- (void)viewWillAppear:(BOOL)animated { [super viewWillAppear:animated]; [_tableView reloadData]; [self updateVisibleBubbleViewportColors]; }
- (void)viewWillDisappear:(BOOL)animated { [super viewWillDisappear:animated]; [self cancelAllFlightAnimations]; [_textView resignFirstResponder]; }

- (BOOL)editMenuIsVisible { for (UITableViewCell *c in _tableView.visibleCells) if ([c isKindOfClass:MUMessageBubbleTableViewCell.class] && [(MUMessageBubbleTableViewCell *)c isEditMenuVisible]) return YES; return NO; }
- (void)dismissVisibleEditMenus { for (UITableViewCell *c in _tableView.visibleCells) if ([c isKindOfClass:MUMessageBubbleTableViewCell.class]) [(MUMessageBubbleTableViewCell *)c dismissEditMenu]; }
- (void)updateVisibleBubbleViewportColors { for (UITableViewCell *c in _tableView.visibleCells) if ([c isKindOfClass:MUMessageBubbleTableViewCell.class]) [(MUMessageBubbleTableViewCell *)c updateViewportGradientInScrollView:_tableView]; }
- (void)scrollViewDidScroll:(UIScrollView *)sv {
    if (sv == _textView) { if (!_textView.scrollEnabled && !CGPointEqualToPoint(_textView.contentOffset, CGPointZero)) _textView.contentOffset = CGPointZero; return; }
    [self updateVisibleBubbleViewportColors];
}
- (void)scrollViewWillBeginDragging:(UIScrollView *)sv { if (sv == _textView) return; _followKeyboardChanges = NO; [self dismissVisibleEditMenus]; }

#pragma mark - Clustering & Cell Configuration

- (NSInteger)nearestNonDeletedRowBeforeRow:(NSInteger)row { for (NSInteger i = row - 1; i >= 0; i--) if ([_msgdb messageAtIndex:i]) return i; return NSNotFound; }
- (NSInteger)nearestNonDeletedRowAfterRow:(NSInteger)row { NSInteger n = _msgdb.count; for (NSInteger i = row + 1; i < n; i++) if ([_msgdb messageAtIndex:i]) return i; return NSNotFound; }
- (BOOL)messagesShareCluster:(MUTextMessage *)a andLater:(MUTextMessage *)b {
    if (!a || !b || a.isSentBySelf != b.isSentBySelf || !a.clusterKey.length || ![a.clusterKey isEqualToString:b.clusterKey] || [a.clusterKey isEqualToString:@"in:system"] || !a.date || !b.date) return NO;
    NSTimeInterval dt = [b.date timeIntervalSinceDate:a.date]; return dt >= 0 && dt <= MUMessageClusterWindowSeconds;
}
- (NSURL *)primaryWebURLForMessage:(MUTextMessage *)m {
    for (NSString *raw in m.embeddedLinks) { NSURL *u = [NSURL URLWithString:raw]; NSString *s = u.scheme.lowercaseString; if ([s isEqualToString:@"http"] || [s isEqualToString:@"https"]) return u; }
    return nil;
}
- (NSString *)cachedDateForRow:(NSInteger)row date:(NSDate *)date separator:(BOOL)sep {
    NSMutableDictionary<NSNumber *, NSString *> *cache = sep ? _sepTimeCache : _shortTimeCache;
    NSNumber *k = @(row); NSString *s = cache[k];
    if (!s && date) { s = MUFormatDate(date, sep); if (s) cache[k] = s; }
    return s;
}
- (MUMessageCellConfiguration *)cellConfigurationForRow:(NSInteger)row width:(CGFloat)width {
    MUTextMessage *txt = [_msgdb messageAtIndex:row]; if (!txt) return nil;
    NSInteger pi = [self nearestNonDeletedRowBeforeRow:row], ni = [self nearestNonDeletedRowAfterRow:row];
    MUTextMessage *prev = pi != NSNotFound ? [_msgdb messageAtIndex:pi] : nil, *next = ni != NSNotFound ? [_msgdb messageAtIndex:ni] : nil;
    BOOL showsSep = !prev || !prev.date || !txt.date || [txt.date timeIntervalSinceDate:prev.date] >= MUMessageTimeSeparatorSeconds;
    BOOL groupedTop = !showsSep && [self messagesShareCluster:prev andLater:txt];
    BOOL nextSep = next && next.date && txt.date && [next.date timeIntervalSinceDate:txt.date] >= MUMessageTimeSeparatorSeconds;
    BOOL groupedBot = !nextSep && [self messagesShareCluster:txt andLater:next];

    MUMessageCellConfiguration *cfg = [MUMessageCellConfiguration new];
    cfg.accessibilityHeading = txt.heading; cfg.rightSide = txt.isSentBySelf;
    cfg.hasUpperClusterNeighbor = groupedTop; cfg.hasLowerClusterNeighbor = groupedBot;
    cfg.isDirectMessage = txt.isDirectMessage; cfg.message = txt.message;
    cfg.replyAuthor = txt.replyAuthor; cfg.replyPreview = txt.replyPreview;
    cfg.imageSizes = txt.embeddedImageSizes; cfg.images = txt.embeddedImages;
    cfg.primaryLinkURL = [self primaryWebURLForMessage:txt]; cfg.effectIdentifier = txt.effectIdentifier;
    cfg.invisibleInkRevealed = [_revealedInvisibleInkRows containsIndex:row];
    cfg.timeSeparatorText = showsSep ? [self cachedDateForRow:row date:txt.date separator:YES] : nil;
    cfg.sideTimestampText = [self cachedDateForRow:row date:txt.date separator:NO];
    if (!groupedTop) cfg.heading = txt.isSentBySelf ? ((txt.isDirectMessage || txt.isCustomDestination) ? txt.heading : nil) : (txt.senderName.length ? txt.senderName : txt.heading);
    if (!txt.isSentBySelf && txt.senderSession > 0 && _model) {
        MLUser *live = [_model userWithSession:txt.senderSession];
        cfg.canDirectMessageSender = live != nil && live != _model.connectedUser;
        cfg.senderIsSpeaking = live != nil && live.talkState != MLTalkStatePassive;
    }
    if (txt.embeddedLinks.count > 0 && !cfg.primaryLinkURL) cfg.footer = txt.numberOfAttachments > 1 ? [NSString stringWithFormat:NSLocalizedString(@"%li attachments", nil), (long)txt.numberOfAttachments] : NSLocalizedString(@"1 attachment", nil);
    uint64_t tok = (((uint64_t)_storeGeneration & 0xFFFFULL) << 40) | (((uint64_t)_dateCacheEpoch & 0xFFULL) << 32) | (((uint64_t)row & 0xFFFFFFFULL) << 4) | 8ULL | (showsSep ? 4ULL : 0ULL) | (groupedTop ? 2ULL : 0ULL) | (groupedBot ? 1ULL : 0ULL);
    cfg.cacheToken = tok;
    if ([_rowLayoutTokens[@(row)] unsignedLongLongValue] == tok) cfg.precomputedLayout = _rowLayouts[@(row)];
    return cfg;
}

#pragma mark - Table view data source

- (NSInteger)numberOfSectionsInTableView:(UITableView *)tv { return 1; }
- (NSInteger)tableView:(UITableView *)tv numberOfRowsInSection:(NSInteger)s { return _msgdb.count; }
- (UITableViewCell *)tableView:(UITableView *)tv cellForRowAtIndexPath:(NSIndexPath *)path {
    static NSString *const kID = @"MUMessageViewCell";
    MUMessageBubbleTableViewCell *cell = [tv dequeueReusableCellWithIdentifier:kID] ?: [[MUMessageBubbleTableViewCell alloc] initWithReuseIdentifier:kID];
    [cell applyConfiguration:[self cellConfigurationForRow:path.row width:[self tableContentWidth]] animateTailMorph:NO];
    cell.flightContentHidden = [_hiddenFlightRows containsIndex:path.row]; [cell setSelected:NO]; cell.delegate = self;
    [cell updateViewportGradientInScrollView:tv];
    return cell;
}
- (void)tableView:(UITableView *)tv prefetchRowsAtIndexPaths:(NSArray<NSIndexPath *> *)paths { NSMutableIndexSet *s = [NSMutableIndexSet indexSet]; for (NSIndexPath *p in paths) [s addIndex:p.row]; [_msgdb prefetchMessagesAtIndexes:s]; }
- (void)tableView:(UITableView *)tv cancelPrefetchingForRowsAtIndexPaths:(NSArray<NSIndexPath *> *)paths { NSMutableIndexSet *s = [NSMutableIndexSet indexSet]; for (NSIndexPath *p in paths) [s addIndex:p.row]; [_msgdb cancelPrefetchAtIndexes:s]; }
- (CGFloat)tableView:(UITableView *)tv heightForRowAtIndexPath:(NSIndexPath *)path {
    NSNumber *key = @(path.row), *cached = _messageHeights[key]; if (cached) return cached.doubleValue;
    CGFloat w = [self tableContentWidth]; MUMessageCellConfiguration *cfg = [self cellConfigurationForRow:path.row width:w]; if (!cfg) return 0;
    CGFloat h = [MUMessageBubbleTableViewCell heightForCellWithConfiguration:cfg width:w traitCollection:tv.traitCollection];
    _messageHeights[key] = @(h);
    if (cfg.precomputedLayout) { _rowLayouts[key] = cfg.precomputedLayout; _rowLayoutTokens[key] = @(cfg.cacheToken); }
    return h;
}

#pragma mark - Sending, Flight Animation & Particle Effects

- (NSString *)decoratedHTMLFromBaseHTML:(NSString *)base effect:(NSString *)effect {
    NSMutableString *res = [NSMutableString string];
    if (_pendingReplyPreview.length) {
        NSString *sa = MUEscapeHTMLAttribute(_pendingReplyAuthor ?: @""), *sq = MUEscapeHTMLAttribute(_pendingReplyPreview);
        if (sa.length) [res appendFormat:@"<blockquote data-mumble-reply=\"%@\"><i>&gt; %@: %@</i><br/></blockquote>", sa, sa, sq];
        else [res appendFormat:@"<blockquote data-mumble-reply=\"\"><i>&gt; %@</i><br/></blockquote>", sq];
    }
    if (effect.length) [res appendFormat:@"<span data-mumble-effect=\"%@\"></span>", MUEscapeHTMLAttribute(effect)];
    if (base.length) [res appendString:base];
    return res;
}
- (void)sendMessage:(id)sender { [self sendMessageWithEffect:nil]; }
- (void)sendMessageWithEffect:(NSString *)effectIdentifier {
    if (_sessionReconnecting || _preparingPhoto || _loadingPhoto) return;
    [_textView unmarkText];
    NSString *text = _textView.text ?: @"", *trimmed = [text stringByTrimmingCharactersInSet:NSCharacterSet.whitespaceAndNewlineCharacterSet];
    if (!_pendingPhoto && !trimmed.length) return;
    if (self.view.window && !UIAccessibilityIsReduceMotionEnabled()) [[[UIImpactFeedbackGenerator alloc] initWithStyle:UIImpactFeedbackStyleLight] impactOccurred];
    NSString *baseHTML = trimmed.length ? ([MUTextMessageProcessor processedHTMLFromPlainTextMessage:text] ?: @"") : @"";
    NSString *fullHTML = [self decoratedHTMLFromBaseHTML:baseHTML effect:effectIdentifier];

    if (!_pendingPhoto) {
        MUMessagesFlightSnapshot *flight = nil;
        if (self.view.window && !UIAccessibilityIsReduceMotionEnabled() && trimmed.length && ![effectIdentifier isEqualToString:@"slam"]) {
            [self.view layoutIfNeeded];
            CGRect startCap = [_inputContainer convertRect:_inputContainer.bounds toView:self.view], tf = [_textView convertRect:_textView.bounds toView:_inputContainer];
            BOOL wasHid = _placeholderLabel.hidden; _placeholderLabel.hidden = YES;
            UIView *bridge = [_textView snapshotViewAfterScreenUpdates:NO], *morph = [_textView snapshotViewAfterScreenUpdates:NO];
            _placeholderLabel.hidden = wasHid;
            UIColor *rawBg = _inputContainer.backgroundColor, *fill = rawBg ? [rawBg resolvedColorWithTraitCollection:self.traitCollection] : nil;
            if (!fill || CGColorGetAlpha(fill.CGColor) < 0.01) fill = [UIColor.secondarySystemBackgroundColor resolvedColorWithTraitCollection:self.traitCollection];
            flight = [MUMessagesFlightSnapshot new];
            flight.startCapsuleFrameInView = startCap; flight.textFrameInCapsule = tf; flight.composerContentSnapshot = morph; flight.initialFillColor = fill;
            flight.flightView = [[MUMessageLiveTransitionHostView alloc] initWithCapsuleFrame:startCap composerViewSnapshot:bridge textFrameInCapsule:tf initialFillColor:fill];
        }
        [self sendPreparedMessage:[MLTextMessage messageWithHTML:fullHTML] flightSnapshot:flight];
        return;
    }
    if (!_model.allowsHTMLMessages) { [self showPhotoError:NSLocalizedString(@"This server does not allow photos.", nil)]; return; }
    NSUInteger limit = MIN(_model.maximumImageMessageLength ?: 262144, (NSUInteger)262144), gen = ++_photoGeneration;
    UIImage *photo = _pendingPhoto; BOOL restoreKB = _textView.isFirstResponder;
    _preparingPhoto = YES; _textView.editable = NO; [self updateSendButton];
    dispatch_async(dispatch_get_global_queue(QOS_CLASS_USER_INITIATED, 0), ^{
        NSString *body = [self HTMLForPhoto:photo text:fullHTML maximumLength:limit];
        dispatch_async(dispatch_get_main_queue(), ^{
            if (gen != self->_photoGeneration) return;
            self->_preparingPhoto = NO; self->_textView.editable = YES;
            if (restoreKB && self.view.window) [self->_textView becomeFirstResponder];
            [self updateSendButton];
            if (!body || !self->_model.allowsHTMLMessages || (self->_model.maximumImageMessageLength && [body lengthOfBytesUsingEncoding:NSUTF8StringEncoding] > self->_model.maximumImageMessageLength)) {
                [self showPhotoError:NSLocalizedString(@"This photo and message cannot fit within the server’s image size limit. Try a shorter message or a different photo.", nil)]; return;
            }
            [self sendPreparedMessage:[MLTextMessage messageWithHTML:body] flightSnapshot:nil];
        });
    });
}
- (void)sendPreparedMessage:(MLTextMessage *)message flightSnapshot:(MUMessagesFlightSnapshot *)flight {
    if (_sessionReconnecting) return;
    NSString *dest = nil, *ck = nil; BOOL isDM = NO, isCustom = NO;
    if (_user) { dest = _user.userName; isDM = YES; ck = [NSString stringWithFormat:@"self:dm:%lu", (unsigned long)_user.session]; [_model sendTextMessage:message toUser:_user]; }
    else if (_channel) { dest = _channel.channelName; isCustom = (_channel != _model.connectedUser.channel); ck = [NSString stringWithFormat:@"self:chan:%lu", (unsigned long)_channel.channelId]; [_model sendTextMessage:message toChannel:_channel]; }
    else { MLChannel *ch = _model.connectedUser.channel; dest = ch.channelName; ck = [NSString stringWithFormat:@"self:chan:%lu", (unsigned long)ch.channelId]; if (ch) [_model sendTextMessage:message toChannel:ch]; }
    if (!dest.length) return;
    if (flight.flightView) { [self.view addSubview:flight.flightView]; [_unassignedFlightViews addObject:flight.flightView]; }
    [self storeMessage:message heading:[NSString stringWithFormat:NSLocalizedString(@"To %@", @"Message recipient title"), dest] senderName:nil senderSession:0 clusterKey:ck isDirectMessage:isDM isCustomDestination:isCustom sentBySelf:YES flightSnapshot:flight];
    _textView.text = nil; [self removePhoto:nil]; [self clearPendingReplyAnimated:NO]; [self updateComposerHeight]; [self updateSendButtonAnimated:YES];
    CGFloat settled = _composerHeight.constant + 8.0;
    if (fabs(_lastComposerInset - settled) > 0.5) { _lastComposerInset = settled; _tableView.contentInset = UIEdgeInsetsMake(8, 0, settled, 0); _tableView.verticalScrollIndicatorInsets = UIEdgeInsetsMake(0, 0, settled, 0); }
    if (self.view.window && !UIAccessibilityIsReduceMotionEnabled()) [UIView animateWithDuration:0.26 delay:0 usingSpringWithDamping:0.84 initialSpringVelocity:0 options:UIViewAnimationOptionBeginFromCurrentState | UIViewAnimationOptionAllowUserInteraction animations:^{ [self->_textBarView layoutIfNeeded]; } completion:nil];
    if (flight.flightView) { _placeholderLabel.alpha = 0; [UIView animateWithDuration:0.22 delay:0.06 options:UIViewAnimationOptionAllowUserInteraction animations:^{ self->_placeholderLabel.alpha = 1; } completion:nil]; }
    _followKeyboardChanges = YES;
}
- (void)triggerSlamNeighborTremorExcludingIndexPath:(NSIndexPath *)slammedPath {
    if (!self.view.window || UIAccessibilityIsReduceMotionEnabled()) return;
    UIImpactFeedbackGenerator *heavy = [[UIImpactFeedbackGenerator alloc] initWithStyle:UIImpactFeedbackStyleHeavy]; [heavy impactOccurred];
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(0.16 * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
        [heavy impactOccurred];
        for (UITableViewCell *vis in self->_tableView.visibleCells) {
            if ([[self->_tableView indexPathForCell:vis] isEqual:slammedPath]) continue;
            CAKeyframeAnimation *s = [CAKeyframeAnimation animationWithKeyPath:@"transform.translation.y"];
            s.values = @[@0.0, @4.0, @(-2.5), @1.5, @0.0]; s.duration = 0.30; MUConfigureProMotion(s);
            [vis.layer addAnimation:s forKey:@"slamNeighborTremor"];
        }
    });
}
- (NSDictionary<NSNumber *, NSNumber *> *)settleActiveFlightsCapturingMidAirOrigins {
    if (!_activeFlightOverlaysByRow.count) return nil;
    NSMutableDictionary<NSNumber *, NSNumber *> *midY = [NSMutableDictionary dictionary];
    NSArray<NSNumber *> *rows = [_activeFlightOverlaysByRow allKeys];
    MUDisableActions(^{
        for (NSNumber *rowNum in rows) {
            NSInteger r = rowNum.integerValue; MUMessageLiveTransitionHostView *fv = self->_activeFlightOverlaysByRow[rowNum];
            CALayer *pres = fv.layer.presentationLayer ?: fv.layer; CGFloat minY = pres.position.y - fv.settledHalfHeight;
            [self teardownFlightView:fv]; [self->_activeFlightOverlaysByRow removeObjectForKey:rowNum]; [self->_hiddenFlightRows removeIndex:r];
            MUMessageBubbleTableViewCell *cell = [self->_tableView cellForRowAtIndexPath:[NSIndexPath indexPathForRow:r inSection:0]];
            if (cell) { [cell restoreExtractedClusterContainer]; cell.flightContentHidden = NO; [cell.contentView.layer removeAllAnimations]; cell.contentView.transform = CGAffineTransformIdentity; midY[rowNum] = @(minY); }
        }
    });
    return midY;
}
- (void)animateComposerFlight:(MUMessagesFlightSnapshot *)flight forRow:(NSInteger)row targetCell:(MUMessageBubbleTableViewCell *)cell endBubbleFrame:(CGRect)endInView displacedCells:(NSArray<UITableViewCell *> *)displaced effect:(NSString *)effect {
    MUMessageLiveTransitionHostView *host = flight.flightView;
    if (!host || !cell || CGRectIsEmpty(endInView) || endInView.size.width < 12.0) {
        [host removeFromSuperview]; [_hiddenFlightRows removeIndex:row]; cell.flightContentHidden = NO;
        if (effect.length && cell) [cell playBubbleEffect:effect]; return;
    }
    CGRect cellF = [cell.contentView convertRect:cell.contentView.bounds toView:self.view], localB = [cell textBubbleBackgroundFrameInView:cell.contentView];
    CGFloat cw = MAX(1.0, cellF.size.width), ch = MAX(1.0, cellF.size.height);
    UIView *extracted = [cell extractClusterContainerForFlightTransition];
    host.sourceCell = cell; host.settledHalfHeight = ch * 0.5; _activeFlightOverlaysByRow[@(row)] = host;
    NSUInteger gen = ++host.flightGeneration;
    BOOL isGentle = [effect isEqualToString:@"gentle"];
    CFTimeInterval dur = isGentle ? 0.58 : 0.50, hDur = dur * 0.50;
    MUDisableActions(^{ [host clearPreSQLiteBridge]; host.layer.anchorPoint = CGPointMake(0.5, 0.5); host.frame = cellF; extracted.frame = CGRectMake(0, 0, cw, ch); [host addSubview:extracted]; });
    [cell animateExtractedMorphFromCapsuleSize:flight.startCapsuleFrameInView.size composerContentSnapshot:flight.composerContentSnapshot textFrameInCapsule:flight.textFrameInCapsule initialFillColor:flight.initialFillColor horizontalDuration:hDur verticalDuration:dur];
    CGFloat dx = CGRectGetMinX(flight.startCapsuleFrameInView) - (CGRectGetMinX(endInView) + 6.0), dy = CGRectGetMaxY(flight.startCapsuleFrameInView) - CGRectGetMaxY(endInView);
    MUAddFlightSpring(host.layer, @"tgFlightAdditiveX", @"position.x", @(dx), @0.0, 400, 40, hDur, YES, 0, NO);
    MUAddFlightSpring(host.layer, @"tgFlightAdditiveY", @"position.y", @(dy), @0.0, 300, 26, dur, YES, 0, NO);
    CGPoint anc = CGPointMake(CGRectGetMaxX(localB), CGRectGetMaxY(localB)), ctr = CGPointMake(cw * 0.5, ch * 0.5);
    if (isGentle) {
        CGFloat dip = 0.24; CGPoint comp = CGPointMake((anc.x - ctr.x) * dip, (anc.y - ctr.y) * dip);
        MUAddFlightSpring(host.layer, @"tgGentleBloom", @"transform.scale", @(-dip), @0.0, 240, 26, dur, YES, 0, NO);
        MUAddFlightSpring(host.layer, @"tgGentleBloomPos", @"position", [NSValue valueWithCGPoint:comp], [NSValue valueWithCGPoint:CGPointZero], 240, 26, dur, YES, 0, NO);
    } else {
        CGFloat dip = 0.10; CFTimeInterval dn = dur * 0.30, up = dur - dn;
        CGPoint comp = CGPointMake((anc.x - ctr.x) * dip, (anc.y - ctr.y) * dip);
        CFTimeInterval upBeg = [host.layer convertTime:CACurrentMediaTime() fromLayer:nil] + dn;
        MUAddFlightSpring(host.layer, @"sendTransitionScaleDown", @"transform.scale", @0.0, @(-dip), 400, 40, dn, YES, 0, YES);
        MUAddFlightSpring(host.layer, @"sendTransitionScaleDownPosition", @"position", [NSValue valueWithCGPoint:CGPointZero], [NSValue valueWithCGPoint:comp], 400, 40, dn, YES, 0, YES);
        MUAddFlightSpring(host.layer, @"sendTransitionScaleUp", @"transform.scale", @0.0, @(dip), 400, 40, up, YES, upBeg, YES);
        MUAddFlightSpring(host.layer, @"sendTransitionScaleUpPosition", @"position", [NSValue valueWithCGPoint:CGPointZero], [NSValue valueWithCGPoint:CGPointMake(-comp.x, -comp.y)], 400, 40, up, YES, upBeg, YES);
    }
    for (UITableViewCell *vis in displaced) {
        CGFloat py = vis.contentView.transform.ty; MUDisableActions(^{ vis.contentView.transform = CGAffineTransformIdentity; });
        MUAddFlightSpring(vis.contentView.layer, @"tgHistoryPushY", @"transform.translation.y", @(py), @0.0, 300, 26, dur, NO, 0, NO);
    }
    __weak MUMessagesViewController *weakSelf = self;
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(dur * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
        MUMessagesViewController *s = weakSelf;
        if (!s) { [host.sourceCell restoreExtractedClusterContainer]; [host removeFromSuperview]; return; }
        if (host.flightGeneration != gen || s->_activeFlightOverlaysByRow[@(row)] != host) return;
        MUDisableActions(^{
            [s->_hiddenFlightRows removeIndex:row]; [host.layer removeAllAnimations]; [host.sourceCell restoreExtractedClusterContainer];
            MUMessageBubbleTableViewCell *landed = [s->_tableView cellForRowAtIndexPath:[NSIndexPath indexPathForRow:row inSection:0]];
            if (landed && landed != host.sourceCell) [landed restoreExtractedClusterContainer];
            landed.flightContentHidden = NO; [host removeFromSuperview]; [s->_activeFlightOverlaysByRow removeObjectForKey:@(row)];
        });
    });
}
- (void)appendLastMessage:(MUTextMessage *)storedMessage sentBySelf:(BOOL)sentBySelf flightSnapshot:(MUMessagesFlightSnapshot *)flight {
    if (flight.flightView) [_unassignedFlightViews removeObject:flight.flightView];
    NSInteger newRow = _msgdb.count - 1;
    if (newRow < 0) { [flight.flightView removeFromSuperview]; return; }
    NSInteger prevRow = [self nearestNonDeletedRowBeforeRow:newRow];
    if (prevRow != NSNotFound) [self invalidateRowLayout:prevRow];
    [self invalidateRowLayout:newRow];
    if (!_tableView || !self.view.window || CGRectIsEmpty(_tableView.bounds)) { [flight.flightView removeFromSuperview]; [_tableView reloadData]; return; }
    BOOL follow = sentBySelf || (!_tableView.isDragging && !_tableView.isDecelerating && ![self editMenuIsVisible] && _tableView.contentOffset.y >= [self bottomMessageOffset].y - 80);
    NSIndexPath *indexPath = [NSIndexPath indexPathForRow:newRow inSection:0];
    if ([_tableView numberOfRowsInSection:0] != indexPath.row) {
        [flight.flightView removeFromSuperview]; [_tableView reloadData];
        if (follow) { [_tableView layoutIfNeeded]; [_tableView setContentOffset:[self bottomMessageOffset] animated:NO]; }
        [self updateVisibleBubbleViewportColors]; return;
    }
    BOOL animate = !UIAccessibilityIsReduceMotionEnabled(), isSlam = [storedMessage.effectIdentifier isEqualToString:@"slam"];
    BOOL useFlight = sentBySelf && flight.flightView && animate && !isSlam;
    if (!useFlight && flight.flightView) [flight.flightView removeFromSuperview];
    NSDictionary<NSNumber *, NSNumber *> *midAir = [self settleActiveFlightsCapturingMidAirOrigins];
    NSMutableDictionary<NSNumber *, NSNumber *> *oldY = [NSMutableDictionary dictionary];
    if (animate) for (UITableViewCell *vis in _tableView.visibleCells) {
        NSIndexPath *vp = [_tableView indexPathForCell:vis]; if (!vp) continue;
        NSNumber *ov = midAir[@(vp.row)];
        if (ov) oldY[@(vp.row)] = ov;
        else { CALayer *p = vis.contentView.layer.presentationLayer ?: vis.contentView.layer; oldY[@(vp.row)] = @([p convertRect:p.bounds toLayer:self.view.layer].origin.y); }
    }
    if (animate && (useFlight || isSlam)) [_hiddenFlightRows addIndex:newRow];
    [UIView performWithoutAnimation:^{
        [self->_tableView beginUpdates]; [self->_tableView insertRowsAtIndexPaths:@[indexPath] withRowAnimation:UITableViewRowAnimationNone]; [self->_tableView endUpdates];
        [self->_tableView layoutIfNeeded];
        if (follow && (sentBySelf || (!self->_tableView.isDragging && !self->_tableView.isDecelerating && ![self editMenuIsVisible]))) { [self->_tableView setContentOffset:[self bottomMessageOffset] animated:NO]; [self->_tableView layoutIfNeeded]; }
        [self updateVisibleBubbleViewportColors];
    }];
    if (prevRow != NSNotFound) {
        MUMessageBubbleTableViewCell *prevCell = [_tableView cellForRowAtIndexPath:[NSIndexPath indexPathForRow:prevRow inSection:0]];
        if (prevCell) [prevCell applyConfiguration:[self cellConfigurationForRow:prevRow width:[self tableContentWidth]] animateTailMorph:animate];
    }
    NSMutableArray<UITableViewCell *> *displaced = [NSMutableArray array];
    if (animate) for (UITableViewCell *vis in _tableView.visibleCells) {
        NSIndexPath *vp = [_tableView indexPathForCell:vis]; NSNumber *oy = vp ? oldY[@(vp.row)] : nil;
        if (oy && vp.row < newRow) {
            vis.contentView.transform = CGAffineTransformIdentity;
            CGFloat dy = oy.doubleValue - [vis.contentView convertRect:vis.contentView.bounds toView:self.view].origin.y;
            if (fabs(dy) > 0.5) { vis.contentView.transform = CGAffineTransformMakeTranslation(0, dy); [displaced addObject:vis]; }
        }
    }
    MUMessageBubbleTableViewCell *ins = [_tableView cellForRowAtIndexPath:indexPath];
    if (useFlight && ins) [self animateComposerFlight:flight forRow:newRow targetCell:ins endBubbleFrame:[ins textBubbleBackgroundFrameInView:self.view] displacedCells:displaced effect:storedMessage.effectIdentifier];
    else {
        if ([_hiddenFlightRows containsIndex:newRow]) { [_hiddenFlightRows removeIndex:newRow]; ins.flightContentHidden = NO; }
        [flight.flightView removeFromSuperview];
        if (animate) {
            if (!isSlam && ins) { ins.contentView.transform = CGAffineTransformMakeTranslation(0, 18); ins.contentView.alpha = 0; }
            UIViewPropertyAnimator *anim = [[UIViewPropertyAnimator alloc] initWithDuration:0.30 timingParameters:[[UISpringTimingParameters alloc] initWithDampingRatio:0.86 initialVelocity:CGVectorMake(0, 0.15)]];
            [anim addAnimations:^{ for (UITableViewCell *v in displaced) v.contentView.transform = CGAffineTransformIdentity; if (!isSlam && ins) { ins.contentView.transform = CGAffineTransformIdentity; ins.contentView.alpha = 1; } }];
            [anim startAnimation];
        }
        if (storedMessage.effectIdentifier.length && ins) [ins playBubbleEffect:storedMessage.effectIdentifier];
    }
    if (isSlam) [self triggerSlamNeighborTremorExcludingIndexPath:indexPath];
}

#pragma mark - Photo Picker & HTML Encoding

- (void)showPhotoPicker:(id)sender {
    if (_loadingPhoto || _preparingPhoto) return;
    if (!_model.allowsHTMLMessages) { [self showPhotoError:NSLocalizedString(@"This server does not allow photos.", nil)]; return; }
    PHPickerConfiguration *cfg = [PHPickerConfiguration new]; cfg.filter = [PHPickerFilter imagesFilter]; cfg.selectionLimit = 1;
    cfg.preferredAssetRepresentationMode = PHPickerConfigurationAssetRepresentationModeCompatible;
    PHPickerViewController *picker = [[PHPickerViewController alloc] initWithConfiguration:cfg]; picker.delegate = self;
    [self presentViewController:picker animated:YES completion:nil];
}
- (void)picker:(PHPickerViewController *)picker didFinishPicking:(NSArray<PHPickerResult *> *)results {
    NSItemProvider *p = results.firstObject.itemProvider;
    [picker dismissViewControllerAnimated:YES completion:^{ [self->_textView becomeFirstResponder]; if (p) [self loadPhotoFromProvider:p]; }];
}
- (void)loadPhotoFromProvider:(NSItemProvider *)provider {
    _loadingPhoto = YES; NSUInteger gen = ++_photoGeneration; [self updateSendButton];
    [provider loadFileRepresentationForTypeIdentifier:UTTypeImage.identifier completionHandler:^(NSURL *url, NSError *err) {
        UIImage *img = nil;
        if (url) {
            CGImageSourceRef src = CGImageSourceCreateWithURL((__bridge CFURLRef)url, NULL);
            if (src) {
                CGImageRef cg = CGImageSourceCreateThumbnailAtIndex(src, 0, (__bridge CFDictionaryRef)@{(__bridge id)kCGImageSourceCreateThumbnailFromImageAlways:@YES, (__bridge id)kCGImageSourceCreateThumbnailWithTransform:@YES, (__bridge id)kCGImageSourceThumbnailMaxPixelSize:@1024});
                if (cg) { img = [UIImage imageWithCGImage:cg]; CGImageRelease(cg); } CFRelease(src);
            }
        }
        dispatch_async(dispatch_get_main_queue(), ^{
            if (gen != self->_photoGeneration) return;
            self->_loadingPhoto = NO;
            if (img) { self->_pendingPhoto = img; self->_photoPreview.image = img; self->_photoPreview.hidden = self->_removePhotoButton.hidden = NO; }
            else [self showPhotoError:NSLocalizedString(@"The photo could not be loaded. Please try again.", nil)];
            [self updateComposerHeight]; [self updateSendButton];
        });
    }];
}
- (void)removePhoto:(id)sender { _pendingPhoto = nil; _photoPreview.image = nil; _photoPreview.hidden = _removePhotoButton.hidden = YES; [self updateComposerHeight]; [self updateSendButton]; }
- (void)showPhotoError:(NSString *)msg { if (!self.presentedViewController) MUShowSimpleAlert(self, NSLocalizedString(@"Photo", nil), msg); }
- (NSString *)HTMLForPhoto:(UIImage *)photo text:(NSString *)text maximumLength:(NSUInteger)limit {
    if (photo.size.width <= 0 || photo.size.height <= 0) return nil;
    NSString *prefix = [NSString stringWithFormat:@"%@%@<img src=\"data:image/jpeg;base64,", text, text.length ? @"<br/>" : @""];
    NSUInteger prefixBytes = [prefix lengthOfBytesUsingEncoding:NSUTF8StringEncoding];
    if (prefixBytes + 3 >= limit) return nil;
    NSUInteger maxJPEGBytes = ((limit - prefixBytes - 3) / 4) * 3;
    if (!maxJPEGBytes) return nil;
    CGFloat maxDim = MAX(photo.size.width, photo.size.height), edge = MAX(128.0, MIN(1024.0, maxDim));
    for (int iter = 0; iter < 8; iter++) {
        CGFloat scale = MIN(1.0, edge / maxDim);
        UIGraphicsImageRendererFormat *fmt = [UIGraphicsImageRendererFormat defaultFormat]; fmt.scale = 1; fmt.opaque = YES;
        CGSize sz = CGSizeMake(MAX(1, floor(photo.size.width * scale)), MAX(1, floor(photo.size.height * scale)));
        UIImage *resized = [[[UIGraphicsImageRenderer alloc] initWithSize:sz format:fmt] imageWithActions:^(UIGraphicsImageRendererContext *ctx) { [UIColor.whiteColor setFill]; CGRect b = {CGPointZero, sz}; UIRectFill(b); [photo drawInRect:b]; }];
        NSData *fit = nil, *hi = UIImageJPEGRepresentation(resized, 0.8); NSUInteger floorBytes = hi.length;
        if (hi && hi.length <= maxJPEGBytes) fit = hi;
        else if (hi && hi.length <= maxJPEGBytes * 5 / 2) {
            for (NSNumber *q in @[@0.6, @0.4, @0.25]) { NSData *j = UIImageJPEGRepresentation(resized, q.doubleValue); if (j) { floorBytes = j.length; if (j.length <= maxJPEGBytes) { fit = j; break; } } }
        } else {
            NSData *lo = UIImageJPEGRepresentation(resized, 0.25);
            if (lo) { floorBytes = lo.length; if (lo.length <= maxJPEGBytes) { NSData *mid = UIImageJPEGRepresentation(resized, 0.5); fit = (mid && mid.length <= maxJPEGBytes) ? mid : lo; } }
        }
        if (fit) { NSString *html = [NSString stringWithFormat:@"%@%@\"/>", prefix, [fit base64EncodedStringWithOptions:0]]; if ([html lengthOfBytesUsingEncoding:NSUTF8StringEncoding] <= limit) return html; }
        if (edge <= 128.0 || !floorBytes) break;
        CGFloat ratio = sqrt((CGFloat)maxJPEGBytes / (CGFloat)floorBytes) * 0.92, next = floor(edge * MIN(0.75, MAX(0.25, ratio)));
        edge = MAX(128.0, next < edge ? next : edge * 0.75);
    }
    return nil;
}
- (CGPoint)bottomMessageOffset { return CGPointMake(0, MAX(-_tableView.adjustedContentInset.top, _tableView.contentSize.height - CGRectGetHeight(_tableView.bounds) + _tableView.adjustedContentInset.bottom)); }

#pragma mark - Actions & Delegate Callbacks

- (void)showRecipientPicker:(id)sender {
    MUMessageRecipientViewController *vc = [[MUMessageRecipientViewController alloc] initWithServerModel:_model]; vc.delegate = self;
    [self presentViewController:[[UINavigationController alloc] initWithRootViewController:vc] animated:YES completion:nil];
}
- (void)messageBubbleTableViewCellRequestedReply:(MUMessageBubbleTableViewCell *)cell {
    NSIndexPath *p = [_tableView indexPathForCell:cell]; MUTextMessage *m = p ? [_msgdb messageAtIndex:p.row] : nil; if (!m) return;
    NSString *author = m.isSentBySelf ? (_model.connectedUser.userName ?: NSLocalizedString(@"You", nil)) : (m.senderName.length ? m.senderName : m.heading);
    BOOL hid = [m.effectIdentifier isEqualToString:@"invisible_ink"] && ![_revealedInvisibleInkRows containsIndex:p.row];
    NSString *prev = hid ? NSLocalizedString(@"Invisible Ink", nil) : m.message;
    if (!prev.length && m.embeddedImageSizes.count) prev = NSLocalizedString(@"Image", nil);
    [self setPendingReplyWithAuthor:author preview:prev ?: @""];
}
- (void)startDirectMessageWithUser:(MLUser *)user {
    if (!user || !_model || user == _model.connectedUser) return;
    _channel = nil; _user = user; [self setReceiverName:user.userName];
    if (self.viewIfLoaded.window) [_textView becomeFirstResponder];
}
- (void)messageBubbleTableViewCellRequestedDirectMessage:(MUMessageBubbleTableViewCell *)cell {
    NSIndexPath *p = [_tableView indexPathForCell:cell]; MUTextMessage *m = (p && _model) ? [_msgdb messageAtIndex:p.row] : nil;
    if (m && m.senderSession) [self startDirectMessageWithUser:[_model userWithSession:m.senderSession]];
}
- (void)messageBubbleTableViewCell:(MUMessageBubbleTableViewCell *)cell requestedOpenURL:(NSURL *)url { if (url) [UIApplication.sharedApplication openURL:url options:@{} completionHandler:nil]; }
- (void)messageBubbleTableViewCellDidRevealInvisibleInk:(MUMessageBubbleTableViewCell *)cell { NSIndexPath *p = [_tableView indexPathForCell:cell]; if (p) [_revealedInvisibleInkRows addIndex:p.row]; }
- (void)pushImageViewerForRow:(NSInteger)row {
    MUMessagesDatabase *store = _msgdb;
    [self.navigationController pushViewController:[[MUImageViewController alloc] initWithImageDataLoader:^(void (^done)(NSArray<NSData *> *)) { [store loadImageDataAtIndex:row completion:done]; }] animated:YES];
}
- (void)messageBubbleTableViewCellRequestedImageViewer:(MUMessageBubbleTableViewCell *)cell {
    NSIndexPath *p = [_tableView indexPathForCell:cell]; MUTextMessage *m = p ? [_msgdb messageAtIndex:p.row] : nil;
    if (!m || !m.embeddedImageSizes.count) return;
    [self.view endEditing:YES]; [self pushImageViewerForRow:p.row];
}
- (void)messageBubbleTableViewCellRequestedCopy:(MUMessageBubbleTableViewCell *)cell {
    NSIndexPath *p = [_tableView indexPathForCell:cell]; MUTextMessage *m = p ? [_msgdb messageAtIndex:p.row] : nil;
    if (!m || ([m.effectIdentifier isEqualToString:@"invisible_ink"] && ![_revealedInvisibleInkRows containsIndex:p.row])) return;
    [UIPasteboard.generalPasteboard setValue:m.message ?: @"" forPasteboardType:UTTypeUTF8PlainText.identifier];
}
- (void)messageBubbleTableViewCellRequestedDeletion:(MUMessageBubbleTableViewCell *)cell {
    NSIndexPath *p = [_tableView indexPathForCell:cell]; if (!p) return;
    NSInteger row = p.row; MUMessageLiveTransitionHostView *fv = _activeFlightOverlaysByRow[@(row)];
    if (fv) { [self teardownFlightView:fv]; [_activeFlightOverlaysByRow removeObjectForKey:@(row)]; }
    [_hiddenFlightRows removeIndex:row]; [_revealedInvisibleInkRows removeIndex:row];
    NSInteger prev = [self nearestNonDeletedRowBeforeRow:row], next = [self nearestNonDeletedRowAfterRow:row];
    [_msgdb clearMessageAtIndex:row]; [self invalidateRowLayout:row]; [_shortTimeCache removeObjectForKey:@(row)]; [_sepTimeCache removeObjectForKey:@(row)];
    NSMutableArray<NSIndexPath *> *reload = [NSMutableArray arrayWithObject:p];
    if (prev != NSNotFound) { [self invalidateRowLayout:prev]; [reload addObject:[NSIndexPath indexPathForRow:prev inSection:0]]; }
    if (next != NSNotFound) { [self invalidateRowLayout:next]; [reload addObject:[NSIndexPath indexPathForRow:next inSection:0]]; }
    [_tableView reloadRowsAtIndexPaths:reload withRowAnimation:UITableViewRowAnimationFade];
}
- (void)messageBubbleTableViewCellRequestedAttachmentViewer:(MUMessageBubbleTableViewCell *)cell {
    NSIndexPath *p = [_tableView indexPathForCell:cell]; MUTextMessage *m = p ? [_msgdb messageAtIndex:p.row] : nil;
    if (!m.hasAttachments) return;
    [self.view endEditing:YES]; [cell setSelected:YES]; MUMessagesDatabase *store = _msgdb; NSInteger row = p.row;
    if (m.embeddedLinks.count) {
        MUImageLoader loader = m.embeddedImageSizes.count ? ^(void (^done)(NSArray<UIImage *> *)) { [store loadImagesAtIndex:row completion:done]; } : nil;
        [self.navigationController pushViewController:[[MUMessageAttachmentViewController alloc] initWithImages:m.embeddedImages andLinks:m.embeddedLinks imageCount:m.embeddedImageSizes.count imageLoader:loader] animated:YES];
    } else [self pushImageViewerForRow:row];
}

#pragma mark - Recipient & Server Model Delegates

- (void)messageRecipientViewController:(MUMessageRecipientViewController *)vc didSelectChannel:(MLChannel *)ch { _channel = ch; _user = nil; [self setReceiverName:ch.channelName]; }
- (void)messageRecipientViewController:(MUMessageRecipientViewController *)vc didSelectUser:(MLUser *)u { _channel = nil; _user = u; [self setReceiverName:u.userName]; }
- (void)messageRecipientViewControllerDidSelectCurrentChannel:(MUMessageRecipientViewController *)vc { _channel = nil; _user = nil; [self setReceiverName:_model.connectedUser.channel.channelName]; }
- (void)resetRecipientAfterReconnect { _sessionReconnecting = NO; _user = nil; _channel = nil; [self setReceiverName:_model.connectedUser.channel.channelName]; [self updateSendButton]; }
- (void)setConnectionReconnecting:(BOOL)reconnecting { _sessionReconnecting = reconnecting; [self updateSendButton]; }

- (void)serverModel:(MLServerModel *)model userTalkStateChanged:(MLUser *)user {
    if (!user || !_tableView) return;
    BOOL speaking = user.talkState != MLTalkStatePassive;
    for (UITableViewCell *raw in _tableView.visibleCells) {
        if (![raw isKindOfClass:MUMessageBubbleTableViewCell.class]) continue;
        NSIndexPath *ip = [_tableView indexPathForCell:raw]; MUTextMessage *m = ip ? [_msgdb messageAtIndex:ip.row] : nil;
        if (m && !m.isSentBySelf && m.senderSession == user.session) [(MUMessageBubbleTableViewCell *)raw setSenderIsSpeaking:speaking animated:YES];
    }
}
- (void)serverModel:(MLServerModel *)model joinedServerAsUser:(MLUser *)user withWelcomeMessage:(MLTextMessage *)msg {
    if (!_user && !_channel) [self setReceiverName:user.channel.channelName];
    [self storeMessage:msg heading:NSLocalizedString(@"Welcome Message", @"Title for welcome message") senderName:nil senderSession:0 clusterKey:@"in:system" isDirectMessage:NO isCustomDestination:NO sentBySelf:NO flightSnapshot:nil];
}
- (void)serverModel:(MLServerModel *)model userMoved:(MLUser *)user toChannel:(MLChannel *)ch fromChannel:(MLChannel *)prev byUser:(MLUser *)mover {
    if (user == _model.connectedUser && !_user && !_channel) [self setReceiverName:_model.connectedUser.channel.channelName];
}
- (void)serverModel:(MLServerModel *)model userLeft:(MLUser *)user { if (user == _user) { _user = nil; [self setReceiverName:_model.connectedUser.channel.channelName]; } }
- (void)serverModel:(MLServerModel *)model channelRenamed:(MLChannel *)ch {
    if (ch == _channel) [self setReceiverName:ch.channelName];
    else if (!_channel && !_user && _model.connectedUser.channel == ch) [self setReceiverName:_model.connectedUser.channel.channelName];
}
- (void)serverModel:(MLServerModel *)model channelRemoved:(MLChannel *)ch { if (ch == _channel) { _channel = nil; [self setReceiverName:_model.connectedUser.channel.channelName]; } }

- (UNNotificationRequest *)backgroundNotificationRequestForMessage:(MLTextMessage *)msg fromUser:(MLUser *)user {
    NSString *html = msg.HTMLString ?: @"";
    BOOL ink = [html rangeOfString:@"data-mumble-effect=\"invisible_ink\"" options:NSCaseInsensitiveSearch].location != NSNotFound || [html rangeOfString:@"data-mumble-effect='invisible_ink'" options:NSCaseInsensitiveSearch].location != NSNotFound;
    NSString *body = ink ? NSLocalizedString(@"Invisible Ink", nil) : [msg.plainTextString stringByTrimmingCharactersInSet:NSCharacterSet.whitespaceAndNewlineCharacterSet];
    NSUInteger nImg = msg.embeddedImages.count;
    if (!body.length) body = !nImg ? NSLocalizedString(@"(Empty body)", nil) : nImg == 1 ? NSLocalizedString(@"(Message with image attachment)", nil) : NSLocalizedString(@"(Message with image attachments)", nil);
    UNMutableNotificationContent *c = [UNMutableNotificationContent new];
    c.body = body; c.title = user ? user.userName : NSLocalizedString(@"Server Message", @"A message sent from the server itself");
    c.sound = UNNotificationSound.defaultSound; c.threadIdentifier = _model.hostname.length ? _model.hostname : @"mumble";
    return [UNNotificationRequest requestWithIdentifier:[NSString stringWithFormat:@"com.rubycore.mumble.TextMessageNotification.%@", NSUUID.UUID.UUIDString] content:c trigger:nil];
}
- (void)serverModel:(MLServerModel *)model textMessageReceived:(MLTextMessage *)msg fromUser:(MLUser *)user {
    NSString *heading = user ? [NSString stringWithFormat:NSLocalizedString(@"From %@", @"Message sender title"), user.userName] : NSLocalizedString(@"Server Message", @"A message sent from the server itself");
    NSString *ck = user ? [NSString stringWithFormat:@"in:user:%lu:%@", (unsigned long)user.session, user.userName ?: @""] : @"in:system";
    [self storeMessage:msg heading:heading senderName:user.userName senderSession:user.session clusterKey:ck isDirectMessage:NO isCustomDestination:NO sentBySelf:NO flightSnapshot:nil];
    if (UIApplication.sharedApplication.applicationState == UIApplicationStateBackground) {
        [UNUserNotificationCenter.currentNotificationCenter addNotificationRequest:[self backgroundNotificationRequestForMessage:msg fromUser:user] withCompletionHandler:nil];
        [MUApplicationDelegate incrementApplicationBadgeCount];
    }
}
@end
