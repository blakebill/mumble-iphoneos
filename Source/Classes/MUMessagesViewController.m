// Copyright 2009-2026 The 'Mumble for iOS' Developers. All rights reserved.
// Use of this source code is governed by a BSD-style
// license that can be found in the LICENSE file.
//
// Third-party open-source attributions (see Resources/Legal.html):
// - Live bubble extraction transition, decoupled horizontal/vertical spring physics, and
//   4-track center-compensated `textScaleDip` adapted with attribution from Telegram for iOS
//   (`ChatMessageTransitionNode.swift`, https://github.com/TelegramMessenger/Telegram-iOS),
//   Copyright (c) Telegram Messenger Inc.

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
#import "MUDataURL.h"
#import "MUImage.h"

static const NSTimeInterval MUMessageClusterWindowSeconds = 120.0;
static const NSTimeInterval MUMessageTimeSeparatorSeconds = 900.0;

static NSString *MUEscapeHTMLAttribute(NSString *str) {
    if (!str.length) return @"";
    NSString *out = [str stringByReplacingOccurrencesOfString:@"&" withString:@"&amp;"];
    out = [out stringByReplacingOccurrencesOfString:@"<" withString:@"&lt;"];
    out = [out stringByReplacingOccurrencesOfString:@">" withString:@"&gt;"];
    out = [out stringByReplacingOccurrencesOfString:@"\"" withString:@"&quot;"];
    out = [out stringByReplacingOccurrencesOfString:@"'" withString:@"&apos;"];
    return out;
}

static NSString *MUFormattedShortTime(NSDate *date) {
    if (!date) return nil;
    static NSDateFormatter *shortFmt;
    static dispatch_once_t onceToken;
    dispatch_once(&onceToken, ^{
        shortFmt = [NSDateFormatter new];
        shortFmt.dateStyle = NSDateFormatterNoStyle;
        shortFmt.timeStyle = NSDateFormatterShortStyle;
    });
    NSLocale *loc = NSLocale.autoupdatingCurrentLocale;
    NSTimeZone *tz = NSTimeZone.localTimeZone;
    if (![shortFmt.locale isEqual:loc] || ![shortFmt.timeZone isEqual:tz]) {
        shortFmt.locale = loc;
        shortFmt.timeZone = tz;
    }
    return [shortFmt stringFromDate:date];
}

static NSString *MUFormattedTimeSeparator(NSDate *date) {
    if (!date) return nil;
    static NSDateFormatter *dayTimeFmt;
    static dispatch_once_t onceToken;
    dispatch_once(&onceToken, ^{
        dayTimeFmt = [NSDateFormatter new];
        dayTimeFmt.dateStyle = NSDateFormatterMediumStyle;
        dayTimeFmt.timeStyle = NSDateFormatterShortStyle;
        dayTimeFmt.doesRelativeDateFormatting = YES;
    });
    NSLocale *loc = NSLocale.autoupdatingCurrentLocale;
    NSTimeZone *tz = NSTimeZone.localTimeZone;
    if (![dayTimeFmt.locale isEqual:loc] || ![dayTimeFmt.timeZone isEqual:tz]) {
        dayTimeFmt.locale = loc;
        dayTimeFmt.timeZone = tz;
    }
    return [dayTimeFmt stringFromDate:date];
}

static inline void MUConfigureHighFrameRateAnimation(CAAnimation *anim) {
    anim.preferredFrameRateRange = CAFrameRateRangeMake(80.0f, 120.0f, 120.0f);
}

static CASpringAnimation *MUTelegramSpringAnimation(NSString *keyPath,
                                                    CGFloat mass,
                                                    CGFloat stiffness,
                                                    CGFloat damping,
                                                    CFTimeInterval targetDuration) {
    CASpringAnimation *spring = [CASpringAnimation animationWithKeyPath:keyPath];
    spring.mass = mass;
    spring.stiffness = stiffness;
    spring.damping = damping;
    spring.initialVelocity = 0.0;
    CFTimeInterval safeTarget = MAX(0.04, targetDuration);
    CFTimeInterval naturalSettling = spring.settlingDuration > 0.01 ? spring.settlingDuration : safeTarget;
    spring.duration = naturalSettling;
    spring.speed = (float)(naturalSettling / safeTarget);
    MUConfigureHighFrameRateAnimation(spring);
    return spring;
}

@interface MUMessageLiveTransitionHostView : UIView {
    UIView *_preSQLiteBridgeBubble;
    UIView *_preSQLiteBridgeText;
}
@property(nonatomic,weak) MUMessageBubbleTableViewCell *sourceCell;
@property(nonatomic) CGFloat settledHalfHeight;
@property(nonatomic) NSUInteger flightGeneration;
- (instancetype)initWithCapsuleFrame:(CGRect)capsuleFrame
                composerViewSnapshot:(UIView *)composerSnapshot
                  textFrameInCapsule:(CGRect)textFrameInCapsule
                    initialFillColor:(UIColor *)fillColor;
- (void)clearPreSQLiteBridge;
@end

@implementation MUMessageLiveTransitionHostView
- (instancetype)initWithCapsuleFrame:(CGRect)capsuleFrame
                composerViewSnapshot:(UIView *)composerSnapshot
                  textFrameInCapsule:(CGRect)textFrameInCapsule
                    initialFillColor:(UIColor *)fillColor {
    if ((self = [super initWithFrame:capsuleFrame])) {
        self.userInteractionEnabled = NO;
        self.opaque = NO;
        self.backgroundColor = UIColor.clearColor;
        self.clipsToBounds = NO;

        // Zero-gap 100% GPU pre-SQLite bridge (visible for the ~1ms async persistence hop before live cell extraction)
        _preSQLiteBridgeBubble = [[UIView alloc] initWithFrame:CGRectMake(0.0, 0.0, capsuleFrame.size.width, capsuleFrame.size.height)];
        _preSQLiteBridgeBubble.userInteractionEnabled = NO;
        _preSQLiteBridgeBubble.backgroundColor = fillColor ?: UIColor.secondarySystemFillColor;
        _preSQLiteBridgeBubble.layer.cornerRadius = MIN(18.0, capsuleFrame.size.height * 0.5);
        _preSQLiteBridgeBubble.layer.cornerCurve = kCACornerCurveContinuous;
        [self addSubview:_preSQLiteBridgeBubble];

        if (composerSnapshot) {
            _preSQLiteBridgeText = composerSnapshot;
            _preSQLiteBridgeText.userInteractionEnabled = NO;
            _preSQLiteBridgeText.frame = textFrameInCapsule;
            [self addSubview:_preSQLiteBridgeText];
        }
    }
    return self;
}

- (void)clearPreSQLiteBridge {
    [_preSQLiteBridgeBubble removeFromSuperview];
    _preSQLiteBridgeBubble = nil;
    [_preSQLiteBridgeText removeFromSuperview];
    _preSQLiteBridgeText = nil;
}
@end

@interface MUMessagesFlightSnapshot : NSObject
@property(nonatomic) CGRect startCapsuleFrameInView;
@property(nonatomic) CGRect textFrameInCapsule;
@property(nonatomic,strong) UIView *composerContentSnapshot;
@property(nonatomic,strong) UIColor *initialFillColor;
@property(nonatomic,strong) MUMessageLiveTransitionHostView *flightView;
@end
@implementation MUMessagesFlightSnapshot
@end

@interface MUMessagesViewController () <UITableViewDelegate, UITableViewDataSource, UITableViewDataSourcePrefetching, MLServerModelDelegate, UITextViewDelegate, PHPickerViewControllerDelegate, MUMessageBubbleTableViewCellDelegate, MUMessageRecipientViewControllerDelegate> {
    MLServerModel            *_model;
    UITableView              *_tableView;
    UIView                   *_textBarView;
    UITextView               *_textView;
    UILabel                  *_placeholderLabel;
    UIButton                 *_attachmentButton;
    UIImageView              *_photoPreview;
    UIButton                 *_removePhotoButton;
    UIImage                  *_pendingPhoto;
    BOOL                     _loadingPhoto, _preparingPhoto;
    NSUInteger               _photoGeneration;
    NSLayoutConstraint       *_textViewTop;
    NSLayoutConstraint       *_textViewLeading, *_photoPreviewWidth, *_photoPreviewHeight;
    NSLayoutConstraint       *_inputTopToReply;
    NSLayoutConstraint       *_inputTrailingConstraint;
    BOOL                     _sendButtonShown;
    UIView                   *_inputContainer;
    UIButton                 *_sendButton;
    UIButton                 *_recipientButton;
    NSLayoutConstraint       *_recipientHeight;
    NSLayoutConstraint       *_composerHeight;
    NSLayoutConstraint       *_keyboardBottom;
    __weak UIView            *_keyboardHost;
    NSString                 *_receiverName;
    MUMessagesDatabase       *_msgdb;

    // Reply banner state
    UIView                   *_replyComposerBanner;
    UIView                   *_replyComposerAccent;
    UILabel                  *_replyComposerTitleLabel;
    UILabel                  *_replyComposerPreviewLabel;
    UIButton                 *_replyComposerCloseButton;
    NSLayoutConstraint       *_replyBannerHeight;
    NSString                 *_pendingReplyAuthor;
    NSString                 *_pendingReplyPreview;

    // Seamless composer-to-bubble send transition & revealed spoiler tracking
    NSMutableIndexSet        *_hiddenFlightRows;
    NSMutableIndexSet        *_revealedInvisibleInkRows;
    NSMutableDictionary<NSNumber *, MUMessageLiveTransitionHostView *> *_activeFlightOverlaysByRow;
    NSMutableArray<MUMessageLiveTransitionHostView *> *_unassignedFlightViews;

    MLChannel                *_channel;
    MLUser                   *_user;
    CGFloat                  _messageLayoutWidth;
    NSMutableDictionary<NSNumber *, NSNumber *> *_messageHeights;
    CGFloat                  _lastTableHeight;
    CGFloat                  _lastComposerInset;
    BOOL                     _followKeyboardChanges;
    BOOL                     _sessionReconnecting;
}
- (void)setReceiverName:(NSString *)receiver;
@end

@implementation MUMessagesViewController

- (id)initWithServerModel:(MLServerModel *)model {
    if ((self = [super init])) {
        _model = model;
        [_model addDelegate:self];
        _msgdb = [self makeMessageStore];
        _messageHeights = [NSMutableDictionary dictionary];
        _hiddenFlightRows = [NSMutableIndexSet indexSet];
        _revealedInvisibleInkRows = [NSMutableIndexSet indexSet];
        _activeFlightOverlaysByRow = [NSMutableDictionary dictionary];
        _unassignedFlightViews = [NSMutableArray array];
    }
    return self;
}

- (void)dealloc {
    [_model removeDelegate:self];
}

- (void)cancelAllFlightAnimations {
    for (MUMessageLiveTransitionHostView *fv in _unassignedFlightViews) {
        [fv.layer removeAllAnimations];
        [fv removeFromSuperview];
    }
    [_unassignedFlightViews removeAllObjects];
    for (NSNumber *rowKey in [_activeFlightOverlaysByRow allKeys]) {
        MUMessageLiveTransitionHostView *fv = _activeFlightOverlaysByRow[rowKey];
        fv.flightGeneration++;
        [fv.layer removeAllAnimations];
        [fv.sourceCell restoreExtractedClusterContainer];
        [fv removeFromSuperview];
    }
    [_activeFlightOverlaysByRow removeAllObjects];
    [_hiddenFlightRows removeAllIndexes];
    for (UITableViewCell *cell in _tableView.visibleCells) {
        [cell.contentView.layer removeAllAnimations];
        cell.contentView.transform = CGAffineTransformIdentity;
        cell.contentView.alpha = 1.0;
        if ([cell isKindOfClass:MUMessageBubbleTableViewCell.class]) {
            MUMessageBubbleTableViewCell *bubbleCell = (MUMessageBubbleTableViewCell *)cell;
            [bubbleCell restoreExtractedClusterContainer];
            [bubbleCell setFlightContentHidden:NO];
        }
    }
}

- (void)clearAllMessages {
    [self cancelAllFlightAnimations];
    [_revealedInvisibleInkRows removeAllIndexes];
    _msgdb = [self makeMessageStore];
    [_messageHeights removeAllObjects];
    [self clearPendingReplyAnimated:NO];
    [_tableView reloadData];
}

#pragma mark - View lifecycle

- (MUMessagesDatabase *)makeMessageStore {
    MUMessagesDatabase *store = [MUMessagesDatabase new];
    __weak MUMessagesViewController *weakSelf = self;
    __weak MUMessagesDatabase *weakStore = store;
    store.messageDidLoad = ^(NSInteger row, MUTextMessage *message) {
        MUMessagesViewController *controller = weakSelf;
        if (!controller || controller->_msgdb != weakStore) return;
        MUMessageBubbleTableViewCell *cell = [controller->_tableView cellForRowAtIndexPath:[NSIndexPath indexPathForRow:row inSection:0]];
        if (cell) {
            CGFloat width = CGRectGetWidth(controller->_tableView.bounds) - controller->_tableView.safeAreaInsets.left - controller->_tableView.safeAreaInsets.right;
            [cell applyConfiguration:[controller cellConfigurationForRow:row width:width] animateTailMorph:NO];
            [cell setFlightContentHidden:[controller->_hiddenFlightRows containsIndex:row]];
            [cell updateViewportGradientInScrollView:controller->_tableView];
        }
    };
    return store;
}

- (void)storeMessage:(MLTextMessage *)message
             heading:(NSString *)heading
          senderName:(NSString *)senderName
       senderSession:(NSUInteger)senderSession
          clusterKey:(NSString *)clusterKey
     isDirectMessage:(BOOL)isDirectMessage
 isCustomDestination:(BOOL)isCustomDestination
          sentBySelf:(BOOL)sentBySelf
      flightSnapshot:(MUMessagesFlightSnapshot *)flight {
    MUMessagesDatabase *store = _msgdb;
    __weak MUMessagesViewController *weakSelf = self;
    [store addMessage:message
          withHeading:heading
           senderName:senderName
        senderSession:senderSession
           clusterKey:clusterKey
      isDirectMessage:isDirectMessage
  isCustomDestination:isCustomDestination
           sentBySelf:sentBySelf
           completion:^(MUTextMessage *storedMessage) {
        MUMessagesViewController *controller = weakSelf;
        if (controller && controller->_msgdb == store) {
            [controller appendLastMessage:storedMessage sentBySelf:sentBySelf flightSnapshot:flight];
        }
    }];
}

- (void)viewDidLoad {
    [super viewDidLoad];
    self.view.backgroundColor = [UIColor systemBackgroundColor];
    _tableView = [[UITableView alloc] initWithFrame:CGRectZero style:UITableViewStylePlain];
    _tableView.backgroundColor = [UIColor systemBackgroundColor];
    _tableView.separatorStyle = UITableViewCellSeparatorStyleNone;
    _tableView.estimatedRowHeight = 0;
    _tableView.estimatedSectionHeaderHeight = 0;
    _tableView.estimatedSectionFooterHeight = 0;
    _tableView.contentInsetAdjustmentBehavior = UIScrollViewContentInsetAdjustmentNever;
    _tableView.contentInset = UIEdgeInsetsMake(8, 0, 8, 0);
    _tableView.keyboardDismissMode = UIScrollViewKeyboardDismissModeInteractive;
    _tableView.delegate = self;
    _tableView.dataSource = self;
    _tableView.prefetchDataSource = self;
    [self.view addSubview:_tableView];

    _textBarView = [UIView new];
    _textBarView.backgroundColor = [UIColor clearColor];
    _textBarView.opaque = NO;
    [self.view addSubview:_textBarView];

    _recipientButton = [UIButton buttonWithType:UIButtonTypeSystem];
    [_recipientButton addTarget:self action:@selector(showRecipientPicker:) forControlEvents:UIControlEventTouchUpInside];
    _recipientButton.contentHorizontalAlignment = UIControlContentHorizontalAlignmentLeading;
    [_textBarView addSubview:_recipientButton];

    // iMessage-style Quoted Reply Banner inside Composer
    _replyComposerBanner = [UIView new];
    _replyComposerBanner.backgroundColor = [UIColor.secondarySystemFillColor colorWithAlphaComponent:0.85];
    _replyComposerBanner.layer.cornerRadius = 14.0;
    _replyComposerBanner.layer.cornerCurve = kCACornerCurveContinuous;
    _replyComposerBanner.clipsToBounds = YES;
    _replyComposerBanner.hidden = YES;
    [_textBarView addSubview:_replyComposerBanner];

    _replyComposerAccent = [UIView new];
    _replyComposerAccent.backgroundColor = UIColor.systemBlueColor;
    _replyComposerAccent.layer.cornerRadius = 1.5;
    [_replyComposerBanner addSubview:_replyComposerAccent];

    _replyComposerTitleLabel = [UILabel new];
    _replyComposerTitleLabel.numberOfLines = 1;
    _replyComposerTitleLabel.textColor = UIColor.labelColor;
    [_replyComposerBanner addSubview:_replyComposerTitleLabel];

    _replyComposerPreviewLabel = [UILabel new];
    _replyComposerPreviewLabel.numberOfLines = 1;
    _replyComposerPreviewLabel.textColor = UIColor.secondaryLabelColor;
    [_replyComposerBanner addSubview:_replyComposerPreviewLabel];

    _replyComposerCloseButton = [UIButton buttonWithType:UIButtonTypeSystem];
    UIImageSymbolConfiguration *closeCfg = [UIImageSymbolConfiguration configurationWithPointSize:14 weight:UIImageSymbolWeightSemibold];
    [_replyComposerCloseButton setImage:[UIImage systemImageNamed:@"xmark.circle.fill" withConfiguration:closeCfg] forState:UIControlStateNormal];
    _replyComposerCloseButton.tintColor = UIColor.secondaryLabelColor;
    _replyComposerCloseButton.accessibilityLabel = NSLocalizedString(@"Dismiss", nil);
    [_replyComposerCloseButton addTarget:self action:@selector(dismissReplyBannerClicked:) forControlEvents:UIControlEventTouchUpInside];
    [_replyComposerBanner addSubview:_replyComposerCloseButton];

    _attachmentButton = [UIButton buttonWithType:UIButtonTypeSystem];
    UIButtonConfiguration *add;
#if __IPHONE_OS_VERSION_MAX_ALLOWED >= 260000
    if (@available(iOS 26.0, *)) add = [UIButtonConfiguration glassButtonConfiguration];
    else
#endif
        add = [UIButtonConfiguration grayButtonConfiguration];
    add.cornerStyle = UIButtonConfigurationCornerStyleCapsule;
    add.buttonSize = UIButtonConfigurationSizeSmall;
    UIImageSymbolConfiguration *addSymbol = [UIImageSymbolConfiguration configurationWithPointSize:18 weight:UIImageSymbolWeightRegular];
    add.image = [UIImage systemImageNamed:@"plus" withConfiguration:addSymbol];
    add.preferredSymbolConfigurationForImage = addSymbol;
    add.contentInsets = NSDirectionalEdgeInsetsMake(10, 10, 10, 10);
    add.baseForegroundColor = [UIColor labelColor];
    _attachmentButton.configuration = add;
    _attachmentButton.accessibilityLabel = NSLocalizedString(@"Add Photo", nil);
    [_attachmentButton addTarget:self action:@selector(showPhotoPicker:) forControlEvents:UIControlEventTouchUpInside];
    [_textBarView addSubview:_attachmentButton];

    UIVisualEffect *effect = [UIBlurEffect effectWithStyle:UIBlurEffectStyleSystemMaterial];
#if __IPHONE_OS_VERSION_MAX_ALLOWED >= 260000
    if (@available(iOS 26.0, *)) effect = [UIGlassEffect effectWithStyle:UIGlassEffectStyleRegular];
#endif
    UIVisualEffectView *inputMaterial = [[UIVisualEffectView alloc] initWithEffect:effect];
    _inputContainer = inputMaterial;
    _inputContainer.backgroundColor = UIColor.clearColor;
    _inputContainer.clipsToBounds = YES;
#if __IPHONE_OS_VERSION_MAX_ALLOWED >= 260000
    if (@available(iOS 26.0, *)) _inputContainer.cornerConfiguration = [UICornerConfiguration capsuleConfigurationWithMaximumRadius:24];
    else
#endif
        _inputContainer.layer.cornerRadius = 24;
    [_textBarView addSubview:_inputContainer];

    _textView = [UITextView new];
    _textView.backgroundColor = [UIColor clearColor];
    _textView.textColor = [UIColor labelColor];
    _textView.adjustsFontForContentSizeCategory = YES;
    _textView.contentInsetAdjustmentBehavior = UIScrollViewContentInsetAdjustmentNever;
    _textView.textContainerInset = UIEdgeInsetsMake(11, 0, 11, 0);
    _textView.textContainer.lineFragmentPadding = 0;
    _textView.scrollEnabled = NO;
    _textView.delegate = self;
    _textView.accessibilityLabel = NSLocalizedString(@"Message", nil);
    [inputMaterial.contentView addSubview:_textView];

    _placeholderLabel = [UILabel new];
    _placeholderLabel.text = NSLocalizedString(@"Message", nil);
    _placeholderLabel.textColor = [UIColor placeholderTextColor];
    _placeholderLabel.userInteractionEnabled = NO;
    [_textView addSubview:_placeholderLabel];

    _sendButton = [UIButton buttonWithType:UIButtonTypeSystem];
    _sendButton.accessibilityLabel = NSLocalizedString(@"Send", nil);
    _sendButton.showsMenuAsPrimaryAction = NO;
    _sendButton.menu = [self buildSendWithEffectMenu];
    [_sendButton addTarget:self action:@selector(sendMessage:) forControlEvents:UIControlEventTouchUpInside];
    [_textBarView addSubview:_sendButton];

    _photoPreview = [UIImageView new];
    _photoPreview.contentMode = UIViewContentModeScaleAspectFill;
    _photoPreview.clipsToBounds = YES;
    _photoPreview.layer.cornerRadius = 12;
    _photoPreview.hidden = YES;
    [inputMaterial.contentView addSubview:_photoPreview];

    _removePhotoButton = [UIButton buttonWithType:UIButtonTypeSystem];
    UIButtonConfiguration *remove = [UIButtonConfiguration plainButtonConfiguration];
    remove.image = [UIImage systemImageNamed:@"xmark" withConfiguration:[UIImageSymbolConfiguration configurationWithPointSize:12 weight:UIImageSymbolWeightSemibold]];
    remove.baseForegroundColor = UIColor.labelColor;
    remove.background.backgroundColor = UIColor.systemBackgroundColor;
    remove.background.backgroundInsets = NSDirectionalEdgeInsetsMake(8, 8, 8, 8);
    remove.background.cornerRadius = 14;
    remove.background.strokeColor = UIColor.separatorColor;
    remove.background.strokeWidth = 1;
    remove.cornerStyle = UIButtonConfigurationCornerStyleFixed;
    _removePhotoButton.configuration = remove;
    _removePhotoButton.accessibilityLabel = NSLocalizedString(@"Remove Photo", nil);
    _removePhotoButton.hidden = YES;
    [_removePhotoButton addTarget:self action:@selector(removePhoto:) forControlEvents:UIControlEventTouchUpInside];
    [_textBarView addSubview:_removePhotoButton];

    for (UIView *view in @[_tableView, _textBarView, _recipientButton, _replyComposerBanner, _replyComposerAccent, _replyComposerTitleLabel, _replyComposerPreviewLabel, _replyComposerCloseButton, _attachmentButton, _inputContainer, _textView, _placeholderLabel, _sendButton, _photoPreview, _removePhotoButton]) {
        view.translatesAutoresizingMaskIntoConstraints = NO;
    }

    UILayoutGuide *safe = self.view.safeAreaLayoutGuide;
    self.view.keyboardLayoutGuide.followsUndockedKeyboard = YES;
    _composerHeight = [_textBarView.heightAnchor constraintEqualToConstant:78];
    _recipientHeight = [_recipientButton.heightAnchor constraintEqualToConstant:44];
    _replyBannerHeight = [_replyComposerBanner.heightAnchor constraintEqualToConstant:0];
    _inputTopToReply = [_inputContainer.topAnchor constraintEqualToAnchor:_replyComposerBanner.bottomAnchor constant:0];
    _inputTrailingConstraint = [_inputContainer.trailingAnchor constraintEqualToAnchor:_textBarView.trailingAnchor constant:-10];
    _textViewTop = [_textView.topAnchor constraintEqualToAnchor:_inputContainer.topAnchor];
    _textViewLeading = [_textView.leadingAnchor constraintEqualToAnchor:_inputContainer.leadingAnchor constant:14];
    _photoPreviewWidth = [_photoPreview.widthAnchor constraintEqualToConstant:96];
    _photoPreviewHeight = [_photoPreview.heightAnchor constraintEqualToConstant:96];
    _keyboardHost = self.view;
    _keyboardBottom = [_textBarView.bottomAnchor constraintEqualToAnchor:self.view.keyboardLayoutGuide.topAnchor];
    _keyboardBottom.priority = 999;

    [NSLayoutConstraint activateConstraints:@[
        [_tableView.topAnchor constraintEqualToAnchor:safe.topAnchor],
        [_tableView.leadingAnchor constraintEqualToAnchor:safe.leadingAnchor],
        [_tableView.trailingAnchor constraintEqualToAnchor:safe.trailingAnchor],
        [_tableView.bottomAnchor constraintEqualToAnchor:_textBarView.bottomAnchor],
        [_textBarView.leadingAnchor constraintEqualToAnchor:safe.leadingAnchor],
        [_textBarView.trailingAnchor constraintEqualToAnchor:safe.trailingAnchor],
        _keyboardBottom,
        [_textBarView.bottomAnchor constraintLessThanOrEqualToAnchor:safe.bottomAnchor],
        [_textBarView.topAnchor constraintGreaterThanOrEqualToAnchor:safe.topAnchor],
        _composerHeight,
        _recipientHeight,
        [_recipientButton.leadingAnchor constraintEqualToAnchor:_inputContainer.leadingAnchor constant:12],
        [_recipientButton.trailingAnchor constraintLessThanOrEqualToAnchor:_inputContainer.trailingAnchor],
        [_recipientButton.topAnchor constraintEqualToAnchor:_textBarView.topAnchor constant:4],

        [_replyComposerBanner.topAnchor constraintEqualToAnchor:_recipientButton.bottomAnchor constant:2],
        [_replyComposerBanner.leadingAnchor constraintEqualToAnchor:_inputContainer.leadingAnchor],
        [_replyComposerBanner.trailingAnchor constraintEqualToAnchor:_inputContainer.trailingAnchor],
        _replyBannerHeight,
        [_replyComposerAccent.leadingAnchor constraintEqualToAnchor:_replyComposerBanner.leadingAnchor constant:10],
        [_replyComposerAccent.topAnchor constraintEqualToAnchor:_replyComposerBanner.topAnchor constant:7],
        [_replyComposerAccent.bottomAnchor constraintEqualToAnchor:_replyComposerBanner.bottomAnchor constant:-7],
        [_replyComposerAccent.widthAnchor constraintEqualToConstant:3],
        [_replyComposerCloseButton.trailingAnchor constraintEqualToAnchor:_replyComposerBanner.trailingAnchor constant:-6],
        [_replyComposerCloseButton.centerYAnchor constraintEqualToAnchor:_replyComposerBanner.centerYAnchor],
        [_replyComposerCloseButton.widthAnchor constraintEqualToConstant:32],
        [_replyComposerCloseButton.heightAnchor constraintEqualToConstant:32],
        [_replyComposerTitleLabel.leadingAnchor constraintEqualToAnchor:_replyComposerAccent.trailingAnchor constant:8],
        [_replyComposerTitleLabel.trailingAnchor constraintEqualToAnchor:_replyComposerCloseButton.leadingAnchor constant:-4],
        [_replyComposerTitleLabel.topAnchor constraintEqualToAnchor:_replyComposerBanner.topAnchor constant:5],
        [_replyComposerPreviewLabel.leadingAnchor constraintEqualToAnchor:_replyComposerTitleLabel.leadingAnchor],
        [_replyComposerPreviewLabel.trailingAnchor constraintEqualToAnchor:_replyComposerTitleLabel.trailingAnchor],
        [_replyComposerPreviewLabel.topAnchor constraintEqualToAnchor:_replyComposerTitleLabel.bottomAnchor constant:1],

        _inputTopToReply,
        [_inputContainer.leadingAnchor constraintEqualToAnchor:_textBarView.leadingAnchor constant:60],
        _inputTrailingConstraint,
        [_inputContainer.bottomAnchor constraintEqualToAnchor:_textBarView.bottomAnchor constant:-8],
        [_attachmentButton.leadingAnchor constraintEqualToAnchor:_textBarView.leadingAnchor constant:8],
        [_attachmentButton.centerYAnchor constraintEqualToAnchor:_sendButton.centerYAnchor],
        [_attachmentButton.widthAnchor constraintEqualToConstant:44],
        [_attachmentButton.heightAnchor constraintEqualToConstant:44],
        [_sendButton.trailingAnchor constraintEqualToAnchor:_textBarView.trailingAnchor constant:-8],
        [_sendButton.bottomAnchor constraintEqualToAnchor:_textBarView.bottomAnchor constant:-9],
        [_sendButton.widthAnchor constraintEqualToConstant:44],
        [_sendButton.heightAnchor constraintEqualToConstant:44],
        _textViewLeading,
        [_textView.trailingAnchor constraintEqualToAnchor:_inputContainer.trailingAnchor constant:-14],
        _textViewTop,
        [_textView.bottomAnchor constraintEqualToAnchor:_inputContainer.bottomAnchor],
        [_placeholderLabel.leadingAnchor constraintEqualToAnchor:_textView.leadingAnchor],
        [_placeholderLabel.topAnchor constraintEqualToAnchor:_textView.topAnchor constant:11],
        [_placeholderLabel.trailingAnchor constraintLessThanOrEqualToAnchor:_textView.trailingAnchor],
        [_photoPreview.leadingAnchor constraintEqualToAnchor:_inputContainer.leadingAnchor constant:12],
        [_photoPreview.topAnchor constraintEqualToAnchor:_inputContainer.topAnchor constant:10],
        _photoPreviewWidth,
        _photoPreviewHeight,
        [_removePhotoButton.centerXAnchor constraintEqualToAnchor:_photoPreview.trailingAnchor constant:-14],
        [_removePhotoButton.centerYAnchor constraintEqualToAnchor:_photoPreview.topAnchor constant:14],
        [_removePhotoButton.widthAnchor constraintEqualToConstant:44],
        [_removePhotoButton.heightAnchor constraintEqualToConstant:44]
    ]];

    [self updateComposerAppearance];
    [self setReceiverName:_model.connectedUser.channel.channelName];
    [self registerForTraitChanges:@[[UITraitPreferredContentSizeCategory class], [UITraitUserInterfaceStyle class], [UITraitAccessibilityContrast class]]
                      withHandler:^(__kindof MUMessagesViewController *controller, UITraitCollection *previousTraits) {
        [controller updateComposerAppearance];
        [controller->_messageHeights removeAllObjects];
        [controller->_tableView reloadData];
    }];
}

- (UIMenu *)buildSendWithEffectMenu {
    __weak MUMessagesViewController *weakSelf = self;
    UIAction *slam = [UIAction actionWithTitle:NSLocalizedString(@"Slam", nil)
                                         image:[UIImage systemImageNamed:@"exclamationmark.bubble.fill"]
                                    identifier:nil
                                       handler:^(__kindof UIAction *a) { [weakSelf sendMessageWithEffect:@"slam"]; }];
    UIAction *gentle = [UIAction actionWithTitle:NSLocalizedString(@"Gentle", nil)
                                           image:[UIImage systemImageNamed:@"sparkles"]
                                      identifier:nil
                                         handler:^(__kindof UIAction *a) { [weakSelf sendMessageWithEffect:@"gentle"]; }];
    UIAction *ink = [UIAction actionWithTitle:NSLocalizedString(@"Invisible Ink", nil)
                                        image:[UIImage systemImageNamed:@"eye.slash.fill"]
                                   identifier:nil
                                      handler:^(__kindof UIAction *a) { [weakSelf sendMessageWithEffect:@"invisible_ink"]; }];
    return [UIMenu menuWithTitle:NSLocalizedString(@"Send with Effect", nil) children:@[slam, gentle, ink]];
}

- (void)updateComposerAppearance {
    _textView.font = [UIFont preferredFontForTextStyle:UIFontTextStyleBody compatibleWithTraitCollection:self.traitCollection];
    _placeholderLabel.font = _textView.font;
    _recipientButton.titleLabel.font = [UIFont preferredFontForTextStyle:UIFontTextStyleCaption1 compatibleWithTraitCollection:self.traitCollection];
    _recipientHeight.constant = MAX(44, ceil(_recipientButton.titleLabel.font.lineHeight) + 12);

    UIFont *capFont = [UIFont preferredFontForTextStyle:UIFontTextStyleCaption1 compatibleWithTraitCollection:self.traitCollection];
    _replyComposerTitleLabel.font = [UIFont systemFontOfSize:capFont.pointSize weight:UIFontWeightSemibold];
    _replyComposerPreviewLabel.font = capFont;

    [self updateComposerHeight];
    [self updateSendButton];
}

- (void)updateComposerHeight {
    CGFloat minimum = MAX(46, ceil(_textView.font.lineHeight) + 22);
    CGFloat available = CGFLOAT_MAX;
    if (self.view.window && !CGRectIsEmpty(self.view.bounds)) {
        UIView *host = _keyboardHost ?: self.view;
        CGRect keyboard = [host convertRect:host.keyboardLayoutGuide.layoutFrame toView:self.view];
        CGRect safe = self.view.safeAreaLayoutGuide.layoutFrame;
        available = MAX(0, MIN(CGRectGetMaxY(safe), CGRectGetMinY(keyboard)) - CGRectGetMinY(safe));
    }
    BOOL hasReply = _pendingReplyPreview.length > 0;
    CGFloat replyH = hasReply ? 44.0 : 0.0;
    CGFloat replyGap = hasReply ? 6.0 : 3.0;
    _replyBannerHeight.constant = replyH;
    _inputTopToReply.constant = replyGap;
    _replyComposerBanner.hidden = !hasReply;

    CGFloat fixedHeight = _recipientHeight.constant + 14.0 + replyH + replyGap;
    BOOL inlinePhoto = _pendingPhoto && available < minimum + 114 + fixedHeight;
    _textViewLeading.constant = inlinePhoto ? 78 : 14;
    _textViewTop.constant = _pendingPhoto && !inlinePhoto ? 114 : 0;
    _photoPreviewWidth.constant = _photoPreviewHeight.constant = inlinePhoto ? 44 : 96;
    if (inlinePhoto) minimum = MAX(minimum, 64);
    CGFloat width = _inputContainer.bounds.size.width - _textViewLeading.constant - 14;
    if (width < 1) width = MAX(100, self.view.bounds.size.width - 150 - (_textViewLeading.constant - 14));
    CGFloat measured = ceil([_textView sizeThatFits:CGSizeMake(width, CGFLOAT_MAX)].height);
    CGFloat maximum = MAX(minimum, MIN(160, ceil(_textView.font.lineHeight * 5) + 22));
    CGFloat textHeight = MAX(minimum, MIN(maximum, measured));
    if (available > 0) textHeight = MAX(44, MIN(textHeight, available - fixedHeight - _textViewTop.constant));
    BOOL shouldScroll = measured > textHeight;
    if (_textView.scrollEnabled != shouldScroll) {
        _textView.scrollEnabled = shouldScroll;
    }
    if (!shouldScroll && !CGPointEqualToPoint(_textView.contentOffset, CGPointZero)) {
        _textView.contentOffset = CGPointZero;
    }
    _composerHeight.constant = textHeight + _textViewTop.constant + fixedHeight;
}

- (void)setPendingReplyWithAuthor:(NSString *)author preview:(NSString *)preview {
    _pendingReplyAuthor = [author copy];
    _pendingReplyPreview = [preview copy];
    _replyComposerTitleLabel.text = author.length
        ? [NSString stringWithFormat:NSLocalizedString(@"Replying to %@", nil), author]
        : NSLocalizedString(@"Reply", nil);
    _replyComposerPreviewLabel.text = preview;
    [self updateComposerHeight];
    if (!UIAccessibilityIsReduceMotionEnabled() && self.view.window) {
        [UIView animateWithDuration:0.26 delay:0 usingSpringWithDamping:0.82 initialSpringVelocity:0 options:UIViewAnimationOptionBeginFromCurrentState animations:^{
            [self.view layoutIfNeeded];
        } completion:nil];
    }
    if (self.view.window) [_textView becomeFirstResponder];
}

- (void)clearPendingReplyAnimated:(BOOL)animated {
    if (!_pendingReplyPreview && !_pendingReplyAuthor) return;
    _pendingReplyAuthor = nil;
    _pendingReplyPreview = nil;
    [self updateComposerHeight];
    if (animated && !UIAccessibilityIsReduceMotionEnabled() && self.view.window) {
        [UIView animateWithDuration:0.22 animations:^{
            [self.view layoutIfNeeded];
        }];
    }
}

- (void)dismissReplyBannerClicked:(id)sender {
    [self clearPendingReplyAnimated:YES];
}

- (void)textViewDidChange:(UITextView *)textView {
    [self updateComposerHeight];
    [self updateSendButtonAnimated:YES];
}

- (void)textViewDidBeginEditing:(UITextView *)textView {
    _followKeyboardChanges = _tableView.contentOffset.y >= [self bottomMessageOffset].y - 80;
}

- (void)updateSendButton {
    [self updateSendButtonAnimated:NO];
}

- (void)updateSendButtonAnimated:(BOOL)animated {
    BOOL hasContent = [_textView.text stringByTrimmingCharactersInSet:NSCharacterSet.whitespaceAndNewlineCharacterSet].length > 0 || _pendingPhoto != nil;
    _sendButton.enabled = !_sessionReconnecting && hasContent && _receiverName.length > 0 && !_loadingPhoto && !_preparingPhoto;
    _placeholderLabel.hidden = _textView.text.length > 0;
    _attachmentButton.enabled = !_loadingPhoto && !_preparingPhoto;
    _recipientButton.enabled = !_preparingPhoto;
    _removePhotoButton.enabled = !_preparingPhoto;
    UIButtonConfiguration *add = _attachmentButton.configuration;
    add.showsActivityIndicator = _loadingPhoto;
    _attachmentButton.configuration = add;
    UIButtonConfiguration *send;
#if __IPHONE_OS_VERSION_MAX_ALLOWED >= 260000
    if (@available(iOS 26.0, *)) {
        send = [UIButtonConfiguration prominentGlassButtonConfiguration];
        send.baseBackgroundColor = [UIColor systemBlueColor];
        send.baseForegroundColor = [UIColor whiteColor];
    } else
#endif
    {
        send = [UIButtonConfiguration filledButtonConfiguration];
        send.baseBackgroundColor = [UIColor systemBlueColor];
        send.baseForegroundColor = [UIColor whiteColor];
    }
    send.cornerStyle = UIButtonConfigurationCornerStyleCapsule;
    send.buttonSize = UIButtonConfigurationSizeSmall;
    UIImageSymbolConfiguration *sendSymbol = [UIImageSymbolConfiguration configurationWithPointSize:16 weight:UIImageSymbolWeightSemibold];
    send.image = [UIImage systemImageNamed:@"arrow.up" withConfiguration:sendSymbol];
    send.preferredSymbolConfigurationForImage = sendSymbol;
    send.contentInsets = NSDirectionalEdgeInsetsMake(10, 10, 10, 10);
    _sendButton.configuration = send;
    _sendButton.accessibilityHint = _receiverName;

    // Telegram-iOS ChatTextInputPanelNode dynamic morph: stretch input pill when empty, pop-in Send button when typing
    BOOL shouldShowSend = hasContent || _loadingPhoto || _preparingPhoto;
    CGFloat targetTrailing = shouldShowSend ? -60.0 : -10.0;
    BOOL stateChanged = (_sendButtonShown != shouldShowSend) || (fabs(_inputTrailingConstraint.constant - targetTrailing) > 0.5);
    _sendButtonShown = shouldShowSend;
    _inputTrailingConstraint.constant = targetTrailing;
    _sendButton.userInteractionEnabled = shouldShowSend;

    void (^applySendTransform)(void) = ^{
        self->_sendButton.alpha = shouldShowSend ? 1.0 : 0.0;
        self->_sendButton.transform = shouldShowSend ? CGAffineTransformIdentity : CGAffineTransformMakeScale(0.18, 0.18);
    };

    if (animated && stateChanged && self.view.window && !UIAccessibilityIsReduceMotionEnabled()) {
        [UIView animateWithDuration:0.28 delay:0 usingSpringWithDamping:0.74 initialSpringVelocity:0.3 options:UIViewAnimationOptionBeginFromCurrentState | UIViewAnimationOptionAllowUserInteraction animations:^{
            applySendTransform();
            [self->_textBarView layoutIfNeeded];
        } completion:nil];
    } else {
        applySendTransform();
    }
}

- (void)viewDidLayoutSubviews {
    [super viewDidLayoutSubviews];
    UIView *keyboardHost = self.navigationController.view ?: self.view;
    if ([self.view isDescendantOfView:keyboardHost] && (_keyboardHost != keyboardHost || !_keyboardBottom.active)) {
        _keyboardBottom.active = NO;
        _keyboardHost = keyboardHost;
        keyboardHost.keyboardLayoutGuide.followsUndockedKeyboard = YES;
        _keyboardBottom = [_textBarView.bottomAnchor constraintEqualToAnchor:keyboardHost.keyboardLayoutGuide.topAnchor];
        _keyboardBottom.priority = 999;
        _keyboardBottom.active = YES;
    }
    [self updateComposerHeight];
    CGFloat width = CGRectGetWidth(_tableView.bounds) - _tableView.safeAreaInsets.left - _tableView.safeAreaInsets.right;
    if (width > 0 && width != _messageLayoutWidth) {
        [self cancelAllFlightAnimations];
        BOOL atBottom = _tableView.contentOffset.y >= [self bottomMessageOffset].y - 80;
        NSIndexPath *anchor = _tableView.indexPathsForVisibleRows.firstObject;
        CGFloat distance = anchor ? _tableView.contentOffset.y - [_tableView rectForRowAtIndexPath:anchor].origin.y : 0;
        _messageLayoutWidth = width;
        [_messageHeights removeAllObjects];
        [_tableView reloadData];
        [_tableView layoutIfNeeded];
        if (atBottom) [_tableView setContentOffset:[self bottomMessageOffset] animated:NO];
        else if (anchor && anchor.row < [_tableView numberOfRowsInSection:0]) {
            CGFloat offset = [_tableView rectForRowAtIndexPath:anchor].origin.y + distance;
            offset = MIN([self bottomMessageOffset].y, MAX(-_tableView.adjustedContentInset.top, offset));
            [_tableView setContentOffset:CGPointMake(0, offset) animated:NO];
        }
    }
    CGFloat height = _tableView.bounds.size.height;
    CGFloat composerInset = _textBarView.bounds.size.height + 8;
    if (height != _lastTableHeight || composerInset != _lastComposerInset) {
        _lastTableHeight = height;
        _lastComposerInset = composerInset;
        _tableView.contentInset = UIEdgeInsetsMake(8, 0, composerInset, 0);
        _tableView.verticalScrollIndicatorInsets = UIEdgeInsetsMake(0, 0, composerInset, 0);
        BOOL inFlight = (_activeFlightOverlaysByRow.count > 0 || _unassignedFlightViews.count > 0);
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
    _recipientButton.accessibilityLabel = NSLocalizedString(@"Choose Recipient", nil);
    _recipientButton.accessibilityValue = receiver;
    [self updateSendButton];
}

- (void)viewWillAppear:(BOOL)animated {
    [super viewWillAppear:animated];
    [_tableView reloadData];
    [self updateVisibleBubbleViewportColors];
}

- (void)viewWillDisappear:(BOOL)animated {
    [super viewWillDisappear:animated];
    [self cancelAllFlightAnimations];
    [_textView resignFirstResponder];
}

- (BOOL)editMenuIsVisible {
    for (UITableViewCell *cell in [_tableView visibleCells]) {
        if ([cell isKindOfClass:[MUMessageBubbleTableViewCell class]] && [(MUMessageBubbleTableViewCell *)cell isEditMenuVisible]) {
            return YES;
        }
    }
    return NO;
}

- (void)dismissVisibleEditMenus {
    for (UITableViewCell *cell in [_tableView visibleCells]) {
        if ([cell isKindOfClass:[MUMessageBubbleTableViewCell class]]) {
            [(MUMessageBubbleTableViewCell *)cell dismissEditMenu];
        }
    }
}

- (void)updateVisibleBubbleViewportColors {
    for (UITableViewCell *cell in _tableView.visibleCells) {
        if ([cell isKindOfClass:MUMessageBubbleTableViewCell.class]) {
            [(MUMessageBubbleTableViewCell *)cell updateViewportGradientInScrollView:_tableView];
        }
    }
}

- (void)scrollViewDidScroll:(UIScrollView *)scrollView {
    if (scrollView == _textView) {
        if (!_textView.scrollEnabled && !CGPointEqualToPoint(_textView.contentOffset, CGPointZero)) {
            _textView.contentOffset = CGPointZero;
        }
        return;
    }
    if (scrollView.isDragging || scrollView.isDecelerating) [self dismissVisibleEditMenus];
    [self updateVisibleBubbleViewportColors];
}

- (void)scrollViewWillBeginDragging:(UIScrollView *)scrollView {
    if (scrollView == _textView) return;
    _followKeyboardChanges = NO;
}

#pragma mark - Clustering & Cell Configuration

- (NSInteger)nearestNonDeletedRowBeforeRow:(NSInteger)row {
    for (NSInteger i = row - 1; i >= 0; i--) {
        if ([_msgdb messageAtIndex:i]) return i;
    }
    return NSNotFound;
}

- (NSInteger)nearestNonDeletedRowAfterRow:(NSInteger)row {
    NSInteger count = [_msgdb count];
    for (NSInteger i = row + 1; i < count; i++) {
        if ([_msgdb messageAtIndex:i]) return i;
    }
    return NSNotFound;
}

- (MUTextMessage *)nearestNonDeletedMessageBeforeRow:(NSInteger)row {
    NSInteger idx = [self nearestNonDeletedRowBeforeRow:row];
    return idx != NSNotFound ? [_msgdb messageAtIndex:idx] : nil;
}

- (MUTextMessage *)nearestNonDeletedMessageAfterRow:(NSInteger)row {
    NSInteger idx = [self nearestNonDeletedRowAfterRow:row];
    return idx != NSNotFound ? [_msgdb messageAtIndex:idx] : nil;
}

- (BOOL)messagesShareCluster:(MUTextMessage *)earlier andLater:(MUTextMessage *)later {
    if (!earlier || !later) return NO;
    if (earlier.isSentBySelf != later.isSentBySelf) return NO;
    if (!earlier.clusterKey.length || ![earlier.clusterKey isEqualToString:later.clusterKey]) return NO;
    if ([earlier.clusterKey isEqualToString:@"in:system"]) return NO;
    if (!earlier.date || !later.date) return NO;
    NSTimeInterval dt = [later.date timeIntervalSinceDate:earlier.date];
    return dt >= 0 && dt <= MUMessageClusterWindowSeconds;
}

- (NSURL *)primaryWebURLForMessage:(MUTextMessage *)txtMsg {
    for (NSString *raw in txtMsg.embeddedLinks) {
        NSURL *u = [NSURL URLWithString:raw];
        NSString *scheme = u.scheme.lowercaseString;
        if ([scheme isEqualToString:@"http"] || [scheme isEqualToString:@"https"]) {
            return u;
        }
    }
    return nil;
}

- (MUMessageCellConfiguration *)cellConfigurationForRow:(NSInteger)row width:(CGFloat)width {
    MUTextMessage *txtMsg = [_msgdb messageAtIndex:row];
    if (!txtMsg) return nil;

    MUTextMessage *prev = [self nearestNonDeletedMessageBeforeRow:row];
    MUTextMessage *next = [self nearestNonDeletedMessageAfterRow:row];

    BOOL showsTimeSep = (!prev || !prev.date || !txtMsg.date || [txtMsg.date timeIntervalSinceDate:prev.date] >= MUMessageTimeSeparatorSeconds);
    BOOL groupedTop = !showsTimeSep && [self messagesShareCluster:prev andLater:txtMsg];
    BOOL nextStartsNewTimeWindow = (next && next.date && txtMsg.date && [next.date timeIntervalSinceDate:txtMsg.date] >= MUMessageTimeSeparatorSeconds);
    BOOL groupedBottom = !nextStartsNewTimeWindow && [self messagesShareCluster:txtMsg andLater:next];

    MUMessageCellConfiguration *cfg = [MUMessageCellConfiguration new];
    cfg.accessibilityHeading = txtMsg.heading;
    cfg.rightSide = txtMsg.isSentBySelf;
    cfg.hasUpperClusterNeighbor = groupedTop;
    cfg.hasLowerClusterNeighbor = groupedBottom;
    cfg.isDirectMessage = txtMsg.isDirectMessage;
    cfg.message = txtMsg.message;
    cfg.replyAuthor = txtMsg.replyAuthor;
    cfg.replyPreview = txtMsg.replyPreview;
    cfg.imageSizes = txtMsg.embeddedImageSizes;
    cfg.images = txtMsg.embeddedImages;
    cfg.primaryLinkURL = [self primaryWebURLForMessage:txtMsg];
    cfg.effectIdentifier = txtMsg.effectIdentifier;
    cfg.invisibleInkRevealed = [_revealedInvisibleInkRows containsIndex:row];
    cfg.timeSeparatorText = showsTimeSep ? MUFormattedTimeSeparator(txtMsg.date) : nil;
    cfg.sideTimestampText = MUFormattedShortTime(txtMsg.date);

    if (!groupedTop) {
        if (txtMsg.isSentBySelf) {
            // Omit repetitive "To <CurrentChannel>" header on normal channel bubbles; only badge DMs or custom targets
            cfg.heading = (txtMsg.isDirectMessage || txtMsg.isCustomDestination) ? txtMsg.heading : nil;
        } else {
            cfg.heading = txtMsg.senderName.length ? txtMsg.senderName : txtMsg.heading;
        }
    }

    if (!txtMsg.isSentBySelf && txtMsg.senderSession > 0 && _model) {
        MLUser *liveUser = [_model userWithSession:txtMsg.senderSession];
        cfg.canDirectMessageSender = (liveUser != nil && liveUser != _model.connectedUser);
        cfg.senderIsSpeaking = (liveUser != nil && liveUser.talkState != MLTalkStatePassive);
    }

    // Only show legacy attachment text footer if non-HTTP links exist without a rich link card
    if (txtMsg.embeddedLinks.count > 0 && !cfg.primaryLinkURL) {
        if (txtMsg.numberOfAttachments > 1) {
            cfg.footer = [NSString stringWithFormat:NSLocalizedString(@"%li attachments", nil), (long)txtMsg.numberOfAttachments];
        } else {
            cfg.footer = NSLocalizedString(@"1 attachment", nil);
        }
    }

    return cfg;
}

#pragma mark - Table view data source

- (NSInteger)numberOfSectionsInTableView:(UITableView *)tableView {
    return 1;
}

- (NSInteger)tableView:(UITableView *)tableView numberOfRowsInSection:(NSInteger)section {
    return [_msgdb count];
}

- (UITableViewCell *)tableView:(UITableView *)tableView cellForRowAtIndexPath:(NSIndexPath *)indexPath {
    static NSString *CellIdentifier = @"MUMessageViewCell";
    MUMessageBubbleTableViewCell *cell = [tableView dequeueReusableCellWithIdentifier:CellIdentifier];
    if (cell == nil) {
        cell = [[MUMessageBubbleTableViewCell alloc] initWithReuseIdentifier:CellIdentifier];
    }

    CGFloat width = CGRectGetWidth(tableView.bounds) - tableView.safeAreaInsets.left - tableView.safeAreaInsets.right;
    MUMessageCellConfiguration *cfg = [self cellConfigurationForRow:indexPath.row width:width];
    [cell applyConfiguration:cfg animateTailMorph:NO];
    [cell setFlightContentHidden:[_hiddenFlightRows containsIndex:indexPath.row]];
    [cell setSelected:NO];
    [cell setDelegate:self];
    [cell updateViewportGradientInScrollView:tableView];
    return cell;
}

- (void)tableView:(UITableView *)tableView prefetchRowsAtIndexPaths:(NSArray<NSIndexPath *> *)paths {
    NSMutableIndexSet *rows = [NSMutableIndexSet indexSet];
    for (NSIndexPath *path in paths) [rows addIndex:path.row];
    [_msgdb prefetchMessagesAtIndexes:rows];
}

- (void)tableView:(UITableView *)tableView cancelPrefetchingForRowsAtIndexPaths:(NSArray<NSIndexPath *> *)paths {
    NSMutableIndexSet *rows = [NSMutableIndexSet indexSet];
    for (NSIndexPath *path in paths) [rows addIndex:path.row];
    [_msgdb cancelPrefetchAtIndexes:rows];
}

- (CGFloat)tableView:(UITableView *)tableView heightForRowAtIndexPath:(NSIndexPath *)indexPath {
    NSNumber *cached = _messageHeights[@(indexPath.row)];
    if (cached) return cached.doubleValue;
    CGFloat width = CGRectGetWidth(tableView.bounds) - tableView.safeAreaInsets.left - tableView.safeAreaInsets.right;
    MUMessageCellConfiguration *cfg = [self cellConfigurationForRow:indexPath.row width:width];
    if (!cfg) return 0.0f;
    CGFloat height = [MUMessageBubbleTableViewCell heightForCellWithConfiguration:cfg width:width traitCollection:tableView.traitCollection];
    _messageHeights[@(indexPath.row)] = @(height);
    return height;
}

#pragma mark - Sending, Flight Animation & Particle Effects

- (NSString *)decoratedHTMLFromBaseHTML:(NSString *)baseHTML effect:(NSString *)effect {
    NSMutableString *result = [NSMutableString string];
    if (_pendingReplyPreview.length > 0) {
        NSString *safeAuthor = MUEscapeHTMLAttribute(_pendingReplyAuthor ?: @"");
        NSString *safeQuote = MUEscapeHTMLAttribute(_pendingReplyPreview);
        if (safeAuthor.length > 0) {
            [result appendFormat:@"<blockquote data-mumble-reply=\"%@\"><i>&gt; %@: %@</i><br/></blockquote>", safeAuthor, safeAuthor, safeQuote];
        } else {
            [result appendFormat:@"<blockquote data-mumble-reply=\"\"><i>&gt; %@</i><br/></blockquote>", safeQuote];
        }
    }
    if (effect.length > 0) {
        [result appendFormat:@"<span data-mumble-effect=\"%@\"></span>", MUEscapeHTMLAttribute(effect)];
    }
    if (baseHTML.length > 0) {
        [result appendString:baseHTML];
    }
    return result;
}

- (void)sendMessage:(id)sender {
    [self sendMessageWithEffect:nil];
}

- (void)sendMessageWithEffect:(NSString *)effectIdentifier {
    if (_sessionReconnecting || _preparingPhoto || _loadingPhoto) return;
    [_textView unmarkText];
    NSString *text = _textView.text ?: @"";
    NSString *trimmed = [text stringByTrimmingCharactersInSet:NSCharacterSet.whitespaceAndNewlineCharacterSet];
    if (!_pendingPhoto && !trimmed.length) return;

    if (self.view.window && !UIAccessibilityIsReduceMotionEnabled()) {
        UIImpactFeedbackGenerator *haptic = [[UIImpactFeedbackGenerator alloc] initWithStyle:UIImpactFeedbackStyleLight];
        [haptic impactOccurred];
    }

    NSString *baseHTML = trimmed.length ? ([MUTextMessageProcessor processedHTMLFromPlainTextMessage:text] ?: @"") : @"";
    NSString *fullHTML = [self decoratedHTMLFromBaseHTML:baseHTML effect:effectIdentifier];

    if (!_pendingPhoto) {
        MUMessagesFlightSnapshot *flight = nil;
        if (self.view.window && !UIAccessibilityIsReduceMotionEnabled() && trimmed.length > 0 && ![effectIdentifier isEqualToString:@"slam"]) {
            [self.view layoutIfNeeded];
            CGRect startCapsuleInView = [_inputContainer convertRect:_inputContainer.bounds toView:self.view];
            CGRect textFrameInCapsule = [_textView convertRect:_textView.bounds toView:_inputContainer];

            // Capture hardware GPU IOSurface layer snapshot (<0.1ms, zero CPU renderInContext stall!)
            BOOL wasPlaceholderHidden = _placeholderLabel.hidden;
            _placeholderLabel.hidden = YES;
            UIView *bridgeSnap = [_textView snapshotViewAfterScreenUpdates:NO];
            UIView *morphSnap = [_textView snapshotViewAfterScreenUpdates:NO];
            _placeholderLabel.hidden = wasPlaceholderHidden;

            UIColor *rawCapsuleBg = _inputContainer.backgroundColor;
            UIColor *capsuleFill = rawCapsuleBg ? [rawCapsuleBg resolvedColorWithTraitCollection:self.traitCollection] : nil;
            if (!capsuleFill || CGColorGetAlpha(capsuleFill.CGColor) < 0.01) {
                capsuleFill = [UIColor.secondarySystemBackgroundColor resolvedColorWithTraitCollection:self.traitCollection];
            }

            flight = [MUMessagesFlightSnapshot new];
            flight.startCapsuleFrameInView = startCapsuleInView;
            flight.textFrameInCapsule = textFrameInCapsule;
            flight.composerContentSnapshot = morphSnap;
            flight.initialFillColor = capsuleFill;
            flight.flightView = [[MUMessageLiveTransitionHostView alloc] initWithCapsuleFrame:startCapsuleInView
                                                                         composerViewSnapshot:bridgeSnap
                                                                           textFrameInCapsule:textFrameInCapsule
                                                                             initialFillColor:capsuleFill];
        }
        [self sendPreparedMessage:[MLTextMessage messageWithHTML:fullHTML] flightSnapshot:flight];
        return;
    }

    if (!_model.allowsHTMLMessages) {
        [self showPhotoError:NSLocalizedString(@"This server does not allow photos.", nil)];
        return;
    }
    NSUInteger limit = _model.maximumImageMessageLength ?: 262144;
    limit = MIN(limit, 262144);
    UIImage *photo = _pendingPhoto;
    NSUInteger generation = ++_photoGeneration;
    BOOL restoreKeyboard = _textView.isFirstResponder;
    _preparingPhoto = YES;
    _textView.editable = NO;
    [self updateSendButton];
    dispatch_async(dispatch_get_global_queue(QOS_CLASS_USER_INITIATED, 0), ^{
        NSString *body = [self HTMLForPhoto:photo text:fullHTML maximumLength:limit];
        dispatch_async(dispatch_get_main_queue(), ^{
            if (generation != self->_photoGeneration) return;
            self->_preparingPhoto = NO;
            self->_textView.editable = YES;
            if (restoreKeyboard && self.view.window) [self->_textView becomeFirstResponder];
            [self updateSendButton];
            if (!body || !self->_model.allowsHTMLMessages || (self->_model.maximumImageMessageLength && [body lengthOfBytesUsingEncoding:NSUTF8StringEncoding] > self->_model.maximumImageMessageLength)) {
                [self showPhotoError:NSLocalizedString(@"This photo and message cannot fit within the server’s image size limit. Try a shorter message or a different photo.", nil)];
                return;
            }
            [self sendPreparedMessage:[MLTextMessage messageWithHTML:body] flightSnapshot:nil];
        });
    });
}

- (void)sendPreparedMessage:(MLTextMessage *)message flightSnapshot:(MUMessagesFlightSnapshot *)flight {
    if (_sessionReconnecting) return;
    NSString *destination = nil;
    BOOL isDM = NO;
    BOOL isCustomDest = NO;
    NSString *clusterKey = nil;

    if (_user) {
        destination = _user.userName;
        isDM = YES;
        clusterKey = [NSString stringWithFormat:@"self:dm:%lu", (unsigned long)_user.session];
        [_model sendTextMessage:message toUser:_user];
    } else if (_channel) {
        destination = _channel.channelName;
        isCustomDest = (_channel != _model.connectedUser.channel);
        clusterKey = [NSString stringWithFormat:@"self:chan:%lu", (unsigned long)_channel.channelId];
        [_model sendTextMessage:message toChannel:_channel];
    } else {
        MLChannel *channel = _model.connectedUser.channel;
        destination = channel.channelName;
        clusterKey = [NSString stringWithFormat:@"self:chan:%lu", (unsigned long)channel.channelId];
        if (channel) [_model sendTextMessage:message toChannel:channel];
    }
    if (!destination.length) return;

    // Mount the live composer transition overlay BEFORE clearing _textView so zero blank frame occurs while SQLite persists asynchronously
    if (flight.flightView) {
        [self.view addSubview:flight.flightView];
        [_unassignedFlightViews addObject:flight.flightView];
    }

    NSString *heading = [NSString stringWithFormat:NSLocalizedString(@"To %@", @"Message recipient title"), destination];
    [self storeMessage:message
               heading:heading
            senderName:nil
         senderSession:0
            clusterKey:clusterKey
       isDirectMessage:isDM
   isCustomDestination:isCustomDest
            sentBySelf:YES
        flightSnapshot:flight];

    _textView.text = nil;
    [self removePhoto:nil];
    [self clearPendingReplyAnimated:NO];
    [self updateComposerHeight];
    [self updateSendButtonAnimated:YES];

    // Synchronize composer inset immediately so appendLastMessage measures the settled final table geometry
    CGFloat settledComposerInset = _composerHeight.constant + 8.0;
    if (fabs(_lastComposerInset - settledComposerInset) > 0.5) {
        _lastComposerInset = settledComposerInset;
        _tableView.contentInset = UIEdgeInsetsMake(8.0, 0.0, settledComposerInset, 0.0);
        _tableView.verticalScrollIndicatorInsets = UIEdgeInsetsMake(0.0, 0.0, settledComposerInset, 0.0);
    }
    if (self.view.window && !UIAccessibilityIsReduceMotionEnabled()) {
        [UIView animateWithDuration:0.26 delay:0 usingSpringWithDamping:0.84 initialSpringVelocity:0 options:UIViewAnimationOptionBeginFromCurrentState | UIViewAnimationOptionAllowUserInteraction animations:^{
            [self->_textBarView layoutIfNeeded];
        } completion:nil];
    }

    if (flight.flightView) {
        _placeholderLabel.alpha = 0.0;
        [UIView animateWithDuration:0.22 delay:0.06 options:UIViewAnimationOptionAllowUserInteraction animations:^{
            self->_placeholderLabel.alpha = 1.0;
        } completion:nil];
    }
    _followKeyboardChanges = YES;
}

- (void)triggerSlamNeighborTremorExcludingIndexPath:(NSIndexPath *)slammedPath {
    if (!self.view.window || UIAccessibilityIsReduceMotionEnabled()) return;
    UIImpactFeedbackGenerator *heavy = [[UIImpactFeedbackGenerator alloc] initWithStyle:UIImpactFeedbackStyleHeavy];
    [heavy impactOccurred];
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(0.16 * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
        [heavy impactOccurred];
        for (UITableViewCell *visible in self->_tableView.visibleCells) {
            NSIndexPath *vp = [self->_tableView indexPathForCell:visible];
            if ([vp isEqual:slammedPath]) continue;
            CAKeyframeAnimation *shake = [CAKeyframeAnimation animationWithKeyPath:@"transform.translation.y"];
            shake.values = @[@0.0, @4.0, @(-2.5), @1.5, @0.0];
            shake.duration = 0.30;
            MUConfigureHighFrameRateAnimation(shake);
            [visible.layer addAnimation:shake forKey:@"slamNeighborTremor"];
        }
    });
}

- (NSDictionary<NSNumber *, NSNumber *> *)settleActiveFlightsCapturingMidAirOrigins {
    if (_activeFlightOverlaysByRow.count == 0) return nil;
    NSMutableDictionary<NSNumber *, NSNumber *> *midAirMinY = [NSMutableDictionary dictionary];
    NSArray<NSNumber *> *activeRows = [_activeFlightOverlaysByRow allKeys];
    [CATransaction begin];
    [CATransaction setDisableActions:YES];
    for (NSNumber *rowNum in activeRows) {
        NSInteger r = rowNum.integerValue;
        MUMessageLiveTransitionHostView *fv = _activeFlightOverlaysByRow[rowNum];
        fv.flightGeneration++;
        CALayer *pres = fv.layer.presentationLayer ?: fv.layer;
        CGFloat currentCellMinY = pres.position.y - fv.settledHalfHeight;
        [fv.layer removeAllAnimations];
        [fv.sourceCell restoreExtractedClusterContainer];
        [fv removeFromSuperview];
        [_activeFlightOverlaysByRow removeObjectForKey:rowNum];
        [_hiddenFlightRows removeIndex:r];

        MUMessageBubbleTableViewCell *cell = [_tableView cellForRowAtIndexPath:[NSIndexPath indexPathForRow:r inSection:0]];
        if (cell) {
            [cell restoreExtractedClusterContainer];
            [cell setFlightContentHidden:NO];
            [cell.contentView.layer removeAllAnimations];
            cell.contentView.transform = CGAffineTransformIdentity;
            midAirMinY[rowNum] = @(currentCellMinY);
        }
    }
    [CATransaction commit];
    return midAirMinY;
}

// Direct 1:1 120Hz port of Telegram-iOS ChatMessageTransitionNode.swift (lines 359-413 & 780-825):
// - Live _slidingClusterContainer extraction (single bubble instance; 120Hz InvisibleInk particles shimmer in flight)
// - Pure GPU 9-slice bubble stretch (zero CAShapeLayer.path CPU tessellation)
// - Decoupled horizontal (0.25s, k=400, d=40) & vertical (0.50s, k=300, d=26) ProMotion springs
// - Exact 4-track center-compensated `textScaleDip` (`scaleDown`, `scaleDownPosition`, `scaleUp`, `scaleUpPosition`)
- (void)animateComposerFlight:(MUMessagesFlightSnapshot *)flight
                       forRow:(NSInteger)targetRow
                   targetCell:(MUMessageBubbleTableViewCell *)targetCell
               endBubbleFrame:(CGRect)endBubbleInView
               displacedCells:(NSArray<UITableViewCell *> *)displacedCells
                       effect:(NSString *)effect {
    MUMessageLiveTransitionHostView *hostView = flight.flightView;
    if (!hostView || !targetCell || CGRectIsEmpty(endBubbleInView) || endBubbleInView.size.width < 12.0) {
        [hostView removeFromSuperview];
        [_hiddenFlightRows removeIndex:targetRow];
        [targetCell setFlightContentHidden:NO];
        if (effect.length && targetCell) [targetCell playBubbleEffect:effect];
        return;
    }

    CGRect cellFrameInView = [targetCell.contentView convertRect:targetCell.contentView.bounds toView:self.view];
    CGRect localBubbleRect = [targetCell textBubbleBackgroundFrameInView:targetCell.contentView];
    CGFloat cellW = MAX(1.0, cellFrameInView.size.width);
    CGFloat cellH = MAX(1.0, cellFrameInView.size.height);

    UIView *extracted = [targetCell extractClusterContainerForFlightTransition];
    hostView.sourceCell = targetCell;
    hostView.settledHalfHeight = cellH * 0.5;
    _activeFlightOverlaysByRow[@(targetRow)] = hostView;
    NSUInteger gen = ++hostView.flightGeneration;

    BOOL isGentle = [effect isEqualToString:@"gentle"];
    // Exact ChatMessageTransitionNodeImpl.AnimationParameters.spring timing (duration = 0.50, textHorizontalDuration = 0.25)
    CFTimeInterval totalDuration = isGentle ? 0.58 : 0.50;
    CFTimeInterval horizDuration = totalDuration * 0.50;

    [CATransaction begin];
    [CATransaction setDisableActions:YES];
    [hostView clearPreSQLiteBridge];
    hostView.layer.anchorPoint = CGPointMake(0.5, 0.5);
    hostView.frame = cellFrameInView;
    extracted.frame = CGRectMake(0.0, 0.0, cellW, cellH);
    [hostView addSubview:extracted];
    [CATransaction commit];

    // 1. 120Hz GPU 9-Slice Capsule-to-Tailed-Bubble Morph + GPU Composer View Cross-Fade
    [targetCell animateExtractedMorphFromCapsuleSize:flight.startCapsuleFrameInView.size
                             composerContentSnapshot:flight.composerContentSnapshot
                                  textFrameInCapsule:flight.textFrameInCapsule
                                    initialFillColor:flight.initialFillColor
                                  horizontalDuration:horizDuration
                                    verticalDuration:totalDuration];

    // 2. Decoupled 120Hz Additive Springs (ChatMessageTransitionNode.swift lines 782-788)
    //    Account for the 6.0pt left tail inset inside _bubbleBackground so visible left edges align to 0.0pt at t=0
    CGFloat fromDX = CGRectGetMinX(flight.startCapsuleFrameInView) - (CGRectGetMinX(endBubbleInView) + 6.0);
    CGFloat fromDY = CGRectGetMaxY(flight.startCapsuleFrameInView) - CGRectGetMaxY(endBubbleInView);

    CASpringAnimation *posX = MUTelegramSpringAnimation(@"position.x", 1.0, 400.0, 40.0, horizDuration);
    posX.additive = YES;
    posX.fromValue = @(fromDX);
    posX.toValue = @(0.0);
    [hostView.layer addAnimation:posX forKey:@"tgFlightAdditiveX"];

    CASpringAnimation *posY = MUTelegramSpringAnimation(@"position.y", 1.0, 300.0, 26.0, totalDuration);
    posY.additive = YES;
    posY.fromValue = @(fromDY);
    posY.toValue = @(0.0);
    [hostView.layer addAnimation:posY forKey:@"tgFlightAdditiveY"];

    // 3. Exact 4-Track Center-Compensated `textScaleDip` (ChatMessageTransitionNode.swift lines 798-825)
    CGPoint scaleAnchor = CGPointMake(CGRectGetMaxX(localBubbleRect), CGRectGetMaxY(localBubbleRect));
    CGPoint scaleCenter = CGPointMake(cellW * 0.5, cellH * 0.5);
    if (isGentle) {
        CGFloat gentleDip = 0.24;
        CGPoint gentleComp = CGPointMake((scaleAnchor.x - scaleCenter.x) * gentleDip,
                                         (scaleAnchor.y - scaleCenter.y) * gentleDip);
        CASpringAnimation *gentleBloom = MUTelegramSpringAnimation(@"transform.scale", 1.0, 240.0, 26.0, totalDuration);
        gentleBloom.additive = YES;
        gentleBloom.fromValue = @(-gentleDip);
        gentleBloom.toValue = @(0.0);
        [hostView.layer addAnimation:gentleBloom forKey:@"tgGentleBloom"];

        CASpringAnimation *gentlePos = MUTelegramSpringAnimation(@"position", 1.0, 240.0, 26.0, totalDuration);
        gentlePos.additive = YES;
        gentlePos.fromValue = [NSValue valueWithCGPoint:gentleComp];
        gentlePos.toValue = [NSValue valueWithCGPoint:CGPointZero];
        [hostView.layer addAnimation:gentlePos forKey:@"tgGentleBloomPos"];
    } else {
        CGFloat scaleDip = 0.10; // 1.0 - ChatMessageTransitionNodeImpl.scaleDipScale (0.9)
        CFTimeInterval scaleDownDuration = totalDuration * 0.30;
        CFTimeInterval scaleUpDuration = totalDuration - scaleDownDuration;
        CGPoint anchorCompensation = CGPointMake((scaleAnchor.x - scaleCenter.x) * scaleDip,
                                                 (scaleAnchor.y - scaleCenter.y) * scaleDip);
        CFTimeInterval layerNow = [hostView.layer convertTime:CACurrentMediaTime() fromLayer:nil];

        CASpringAnimation *scaleDown = MUTelegramSpringAnimation(@"transform.scale", 1.0, 400.0, 40.0, scaleDownDuration);
        scaleDown.additive = YES;
        scaleDown.fromValue = @(0.0);
        scaleDown.toValue = @(-scaleDip);
        scaleDown.fillMode = kCAFillModeForwards;
        scaleDown.removedOnCompletion = NO;
        [hostView.layer addAnimation:scaleDown forKey:@"sendTransitionScaleDown"];

        CASpringAnimation *scaleDownPos = MUTelegramSpringAnimation(@"position", 1.0, 400.0, 40.0, scaleDownDuration);
        scaleDownPos.additive = YES;
        scaleDownPos.fromValue = [NSValue valueWithCGPoint:CGPointZero];
        scaleDownPos.toValue = [NSValue valueWithCGPoint:anchorCompensation];
        scaleDownPos.fillMode = kCAFillModeForwards;
        scaleDownPos.removedOnCompletion = NO;
        [hostView.layer addAnimation:scaleDownPos forKey:@"sendTransitionScaleDownPosition"];

        CASpringAnimation *scaleUp = MUTelegramSpringAnimation(@"transform.scale", 1.0, 400.0, 40.0, scaleUpDuration);
        scaleUp.additive = YES;
        scaleUp.beginTime = layerNow + scaleDownDuration;
        scaleUp.fromValue = @(0.0);
        scaleUp.toValue = @(scaleDip);
        scaleUp.fillMode = kCAFillModeForwards;
        scaleUp.removedOnCompletion = NO;
        [hostView.layer addAnimation:scaleUp forKey:@"sendTransitionScaleUp"];

        CASpringAnimation *scaleUpPos = MUTelegramSpringAnimation(@"position", 1.0, 400.0, 40.0, scaleUpDuration);
        scaleUpPos.additive = YES;
        scaleUpPos.beginTime = layerNow + scaleDownDuration;
        scaleUpPos.fromValue = [NSValue valueWithCGPoint:CGPointZero];
        scaleUpPos.toValue = [NSValue valueWithCGPoint:CGPointMake(-anchorCompensation.x, -anchorCompensation.y)];
        scaleUpPos.fillMode = kCAFillModeForwards;
        scaleUpPos.removedOnCompletion = NO;
        [hostView.layer addAnimation:scaleUpPos forKey:@"sendTransitionScaleUpPosition"];
    }

    // 4. Push existing visible history rows upward with the EXACT SAME 120Hz vertical spring (k=300, d=26, 0.50s)
    for (UITableViewCell *vis in displacedCells) {
        CGFloat pushDY = vis.contentView.transform.ty;
        [CATransaction begin];
        [CATransaction setDisableActions:YES];
        vis.contentView.transform = CGAffineTransformIdentity;
        [CATransaction commit];

        CASpringAnimation *pushY = MUTelegramSpringAnimation(@"transform.translation.y", 1.0, 300.0, 26.0, totalDuration);
        pushY.fromValue = @(pushDY);
        pushY.toValue = @(0.0);
        [vis.contentView.layer addAnimation:pushY forKey:@"tgHistoryPushY"];
    }

    // 5. Return live _slidingClusterContainer to its owning cell on completion (0.0pt seam)
    __weak MUMessagesViewController *weakSelf = self;
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(totalDuration * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
        MUMessagesViewController *strong = weakSelf;
        if (!strong) {
            [hostView.sourceCell restoreExtractedClusterContainer];
            [hostView removeFromSuperview];
            return;
        }
        if (hostView.flightGeneration != gen || strong->_activeFlightOverlaysByRow[@(targetRow)] != hostView) {
            return;
        }
        [CATransaction begin];
        [CATransaction setDisableActions:YES];
        [strong->_hiddenFlightRows removeIndex:targetRow];
        [hostView.layer removeAllAnimations];
        [hostView.sourceCell restoreExtractedClusterContainer];
        MUMessageBubbleTableViewCell *landedCell = [strong->_tableView cellForRowAtIndexPath:[NSIndexPath indexPathForRow:targetRow inSection:0]];
        if (landedCell && landedCell != hostView.sourceCell) {
            [landedCell restoreExtractedClusterContainer];
        }
        [landedCell setFlightContentHidden:NO];
        [hostView removeFromSuperview];
        [strong->_activeFlightOverlaysByRow removeObjectForKey:@(targetRow)];
        [CATransaction commit];
    });
}

- (void)appendLastMessage:(MUTextMessage *)storedMessage sentBySelf:(BOOL)sentBySelf flightSnapshot:(MUMessagesFlightSnapshot *)flight {
    if (flight.flightView) {
        [_unassignedFlightViews removeObject:flight.flightView];
    }

    NSInteger newRow = _msgdb.count - 1;
    if (newRow < 0) {
        [flight.flightView removeFromSuperview];
        return;
    }

    // Invalidate nearest non-deleted previous row height as well in case it now clusters with newRow (retracting its tail & bottom margin)
    NSInteger prevNonDeletedRow = [self nearestNonDeletedRowBeforeRow:newRow];
    if (prevNonDeletedRow != NSNotFound) {
        [_messageHeights removeObjectForKey:@(prevNonDeletedRow)];
    }
    [_messageHeights removeObjectForKey:@(newRow)];

    if (!_tableView || !self.view.window || CGRectIsEmpty(_tableView.bounds)) {
        [flight.flightView removeFromSuperview];
        [_tableView reloadData];
        return;
    }

    BOOL follow = sentBySelf || (!_tableView.isDragging && !_tableView.isDecelerating && ![self editMenuIsVisible] &&
                                 _tableView.contentOffset.y >= [self bottomMessageOffset].y - 80);
    NSIndexPath *indexPath = [NSIndexPath indexPathForRow:newRow inSection:0];
    if ([_tableView numberOfRowsInSection:0] != indexPath.row) {
        [flight.flightView removeFromSuperview];
        [_tableView reloadData];
        if (follow) {
            [_tableView layoutIfNeeded];
            [_tableView setContentOffset:[self bottomMessageOffset] animated:NO];
        }
        [self updateVisibleBubbleViewportColors];
        return;
    }

    BOOL animate = !UIAccessibilityIsReduceMotionEnabled();
    NSString *eff = storedMessage.effectIdentifier;
    BOOL isSlam = [eff isEqualToString:@"slam"];
    BOOL useComposerFlight = (sentBySelf && flight.flightView != nil && animate && !isSlam);
    if (!useComposerFlight && flight.flightView) {
        [flight.flightView removeFromSuperview];
    }

    // Settle any previous in-flight bubble cleanly at its live mid-air Y so rapid-fire sends chain seamlessly
    NSDictionary<NSNumber *, NSNumber *> *settledMidAirY = [self settleActiveFlightsCapturingMidAirOrigins];

    // Record pre-insertion screen Y of visible cells so existing history glides smoothly upward in lockstep
    NSMutableDictionary<NSNumber *, NSNumber *> *oldMinYByRow = [NSMutableDictionary dictionary];
    if (animate) {
        for (UITableViewCell *vis in _tableView.visibleCells) {
            NSIndexPath *vp = [_tableView indexPathForCell:vis];
            if (!vp) continue;
            NSNumber *midAirOverride = settledMidAirY[@(vp.row)];
            if (midAirOverride) {
                oldMinYByRow[@(vp.row)] = midAirOverride;
            } else {
                CALayer *pres = vis.contentView.layer.presentationLayer ?: vis.contentView.layer;
                CGRect rectInView = [pres convertRect:pres.bounds toLayer:self.view.layer];
                oldMinYByRow[@(vp.row)] = @(rectInView.origin.y);
            }
        }
    }

    CGFloat width = CGRectGetWidth(_tableView.bounds) - _tableView.safeAreaInsets.left - _tableView.safeAreaInsets.right;
    NSIndexPath *prevPath = prevNonDeletedRow != NSNotFound ? [NSIndexPath indexPathForRow:prevNonDeletedRow inSection:0] : nil;

    // Hide the target row BEFORE table insertion so UIKit never renders a premature static flash of the bubble
    if (animate && (useComposerFlight || isSlam)) {
        [_hiddenFlightRows addIndex:newRow];
    }

    [UIView performWithoutAnimation:^{
        [self->_tableView beginUpdates];
        [self->_tableView insertRowsAtIndexPaths:@[indexPath] withRowAnimation:UITableViewRowAnimationNone];
        [self->_tableView endUpdates];
        [self->_tableView layoutIfNeeded];
        if (follow && (sentBySelf || (!self->_tableView.isDragging && !self->_tableView.isDecelerating && ![self editMenuIsVisible]))) {
            [self->_tableView setContentOffset:[self bottomMessageOffset] animated:NO];
            [self->_tableView layoutIfNeeded];
        }
        [self updateVisibleBubbleViewportColors];
    }];

    if (prevPath) {
        MUMessageBubbleTableViewCell *prevCellAfter = [_tableView cellForRowAtIndexPath:prevPath];
        if (prevCellAfter) {
            MUMessageCellConfiguration *prevCfg = [self cellConfigurationForRow:prevNonDeletedRow width:width];
            [prevCellAfter applyConfiguration:prevCfg animateTailMorph:animate];
        }
    }

    NSMutableArray<UITableViewCell *> *displacedCells = [NSMutableArray array];
    if (animate) {
        for (UITableViewCell *vis in _tableView.visibleCells) {
            NSIndexPath *vp = [_tableView indexPathForCell:vis];
            NSNumber *oldYNum = vp ? oldMinYByRow[@(vp.row)] : nil;
            if (oldYNum && vp.row < newRow) {
                vis.contentView.transform = CGAffineTransformIdentity;
                CGRect newRectInView = [vis.contentView convertRect:vis.contentView.bounds toView:self.view];
                CGFloat dy = oldYNum.doubleValue - newRectInView.origin.y;
                if (fabs(dy) > 0.5) {
                    vis.contentView.transform = CGAffineTransformMakeTranslation(0.0, dy);
                    [displacedCells addObject:vis];
                }
            }
        }
    }

    MUMessageBubbleTableViewCell *insertedCell = [_tableView cellForRowAtIndexPath:indexPath];

    if (useComposerFlight && insertedCell) {
        CGRect endBubbleInView = [insertedCell textBubbleBackgroundFrameInView:self.view];
        [self animateComposerFlight:flight
                             forRow:newRow
                         targetCell:insertedCell
                     endBubbleFrame:endBubbleInView
                     displacedCells:displacedCells
                             effect:eff];
    } else {
        if ([_hiddenFlightRows containsIndex:newRow]) {
            [_hiddenFlightRows removeIndex:newRow];
            [insertedCell setFlightContentHidden:NO];
        }
        [flight.flightView removeFromSuperview];

        if (animate) {
            if (!isSlam && insertedCell) {
                insertedCell.contentView.transform = CGAffineTransformMakeTranslation(0.0, 18.0);
                insertedCell.contentView.alpha = 0.0;
            }
            UISpringTimingParameters *spring = [[UISpringTimingParameters alloc] initWithDampingRatio:0.86 initialVelocity:CGVectorMake(0.0, 0.15)];
            UIViewPropertyAnimator *pushAnimator = [[UIViewPropertyAnimator alloc] initWithDuration:0.30 timingParameters:spring];
            [pushAnimator addAnimations:^{
                for (UITableViewCell *vis in displacedCells) {
                    vis.contentView.transform = CGAffineTransformIdentity;
                }
                if (!isSlam && insertedCell) {
                    insertedCell.contentView.transform = CGAffineTransformIdentity;
                    insertedCell.contentView.alpha = 1.0;
                }
            }];
            [pushAnimator startAnimation];
        }

        if (eff.length && insertedCell) {
            [insertedCell playBubbleEffect:eff];
        }
    }

    if (isSlam) {
        [self triggerSlamNeighborTremorExcludingIndexPath:indexPath];
    }
}

#pragma mark - Photo Picker & HTML Encoding

- (void)showPhotoPicker:(id)sender {
    if (_loadingPhoto || _preparingPhoto) return;
    if (!_model.allowsHTMLMessages) { [self showPhotoError:NSLocalizedString(@"This server does not allow photos.", nil)]; return; }
    PHPickerConfiguration *configuration = [[PHPickerConfiguration alloc] init];
    configuration.filter = [PHPickerFilter imagesFilter];
    configuration.selectionLimit = 1;
    configuration.preferredAssetRepresentationMode = PHPickerConfigurationAssetRepresentationModeCompatible;
    PHPickerViewController *picker = [[PHPickerViewController alloc] initWithConfiguration:configuration];
    picker.delegate = self;
    [self presentViewController:picker animated:YES completion:nil];
}

- (void)picker:(PHPickerViewController *)picker didFinishPicking:(NSArray<PHPickerResult *> *)results {
    NSItemProvider *provider = results.firstObject.itemProvider;
    [picker dismissViewControllerAnimated:YES completion:^{
        [self->_textView becomeFirstResponder];
        if (provider) [self loadPhotoFromProvider:provider];
    }];
}

- (void)loadPhotoFromProvider:(NSItemProvider *)provider {
    _loadingPhoto = YES;
    NSUInteger generation = ++_photoGeneration;
    [self updateSendButton];
    [provider loadFileRepresentationForTypeIdentifier:UTTypeImage.identifier completionHandler:^(NSURL *url, NSError *error) {
        UIImage *image = nil;
        if (url) {
            CGImageSourceRef source = CGImageSourceCreateWithURL((__bridge CFURLRef)url, NULL);
            if (source) {
                NSDictionary *options = @{(__bridge NSString *)kCGImageSourceCreateThumbnailFromImageAlways:@YES, (__bridge NSString *)kCGImageSourceCreateThumbnailWithTransform:@YES, (__bridge NSString *)kCGImageSourceThumbnailMaxPixelSize:@1024};
                CGImageRef thumbnail = CGImageSourceCreateThumbnailAtIndex(source, 0, (__bridge CFDictionaryRef)options);
                if (thumbnail) { image = [UIImage imageWithCGImage:thumbnail]; CGImageRelease(thumbnail); }
                CFRelease(source);
            }
        }
        dispatch_async(dispatch_get_main_queue(), ^{
            if (generation != self->_photoGeneration) return;
            self->_loadingPhoto = NO;
            if (image) { self->_pendingPhoto = image; self->_photoPreview.image = image; self->_photoPreview.hidden = self->_removePhotoButton.hidden = NO; }
            else [self showPhotoError:NSLocalizedString(@"The photo could not be loaded. Please try again.", nil)];
            [self updateComposerHeight]; [self updateSendButton];
        });
    }];
}

- (void)removePhoto:(id)sender {
    _pendingPhoto = nil; _photoPreview.image = nil;
    _photoPreview.hidden = _removePhotoButton.hidden = YES;
    [self updateComposerHeight]; [self updateSendButton];
}

- (void)showPhotoError:(NSString *)message {
    UIAlertController *alert = [UIAlertController alertControllerWithTitle:NSLocalizedString(@"Photo", nil) message:message preferredStyle:UIAlertControllerStyleAlert];
    [alert addAction:[UIAlertAction actionWithTitle:NSLocalizedString(@"OK", nil) style:UIAlertActionStyleDefault handler:nil]];
    if (!self.presentedViewController) [self presentViewController:alert animated:YES completion:nil];
}

- (NSString *)HTMLForPhoto:(UIImage *)photo text:(NSString *)text maximumLength:(NSUInteger)limit {
    if (photo.size.width <= 0 || photo.size.height <= 0) return nil;
    NSString *prefix = [NSString stringWithFormat:@"%@%@<img src=\"data:image/jpeg;base64,", text, text.length ? @"<br/>" : @""];
    if ([prefix lengthOfBytesUsingEncoding:NSUTF8StringEncoding] + 3 >= limit) return nil;
    for (CGFloat edge = MAX(128, MIN(1024, MAX(photo.size.width, photo.size.height))); edge >= 128; edge *= .75) {
        CGFloat scale = MIN(1, edge / MAX(photo.size.width, photo.size.height));
        UIGraphicsImageRendererFormat *format = [UIGraphicsImageRendererFormat defaultFormat]; format.scale = 1; format.opaque = YES;
        CGSize resizedSize = CGSizeMake(MAX(1, floor(photo.size.width * scale)), MAX(1, floor(photo.size.height * scale)));
        UIGraphicsImageRenderer *renderer = [[UIGraphicsImageRenderer alloc] initWithSize:resizedSize format:format];
        UIImage *resized = [renderer imageWithActions:^(UIGraphicsImageRendererContext *context) { [[UIColor whiteColor] setFill]; CGRect bounds = CGRectMake(0, 0, resizedSize.width, resizedSize.height); UIRectFill(bounds); [photo drawInRect:bounds]; }];
        for (NSNumber *quality in @[@.8, @.6, @.4, @.25]) {
            NSData *jpeg = UIImageJPEGRepresentation(resized, quality.doubleValue);
            if (!jpeg) continue;
            NSString *html = [NSString stringWithFormat:@"%@%@\"/>", prefix, [jpeg base64EncodedStringWithOptions:0]];
            if ([html lengthOfBytesUsingEncoding:NSUTF8StringEncoding] <= limit) return html;
        }
    }
    return nil;
}

- (CGPoint)bottomMessageOffset {
    CGFloat bottom = _tableView.contentSize.height - CGRectGetHeight(_tableView.bounds) + _tableView.adjustedContentInset.bottom;
    return CGPointMake(0, MAX(-_tableView.adjustedContentInset.top, bottom));
}

#pragma mark - Actions & Delegate Callbacks

- (void)showRecipientPicker:(id)sender {
    MUMessageRecipientViewController *recipientViewController = [[MUMessageRecipientViewController alloc] initWithServerModel:_model];
    [recipientViewController setDelegate:self];
    UINavigationController *navCtrl = [[UINavigationController alloc] initWithRootViewController:recipientViewController];
    [self presentViewController:navCtrl animated:YES completion:nil];
}

- (void)messageBubbleTableViewCellRequestedReply:(MUMessageBubbleTableViewCell *)cell {
    NSIndexPath *indexPath = [_tableView indexPathForCell:cell];
    if (!indexPath) return;
    MUTextMessage *txtMsg = [_msgdb messageAtIndex:indexPath.row];
    if (!txtMsg) return;

    NSString *author = txtMsg.isSentBySelf
        ? (_model.connectedUser.userName ?: NSLocalizedString(@"You", nil))
        : (txtMsg.senderName.length ? txtMsg.senderName : txtMsg.heading);
    BOOL concealed = [txtMsg.effectIdentifier isEqualToString:@"invisible_ink"] && ![_revealedInvisibleInkRows containsIndex:indexPath.row];
    NSString *preview = concealed ? NSLocalizedString(@"Invisible Ink", nil) : txtMsg.message;
    if (!preview.length && txtMsg.embeddedImageSizes.count > 0) {
        preview = NSLocalizedString(@"Image", nil);
    }
    [self setPendingReplyWithAuthor:author preview:preview ?: @""];
}

- (void)messageBubbleTableViewCellRequestedDirectMessage:(MUMessageBubbleTableViewCell *)cell {
    NSIndexPath *indexPath = [_tableView indexPathForCell:cell];
    if (!indexPath || !_model) return;
    MUTextMessage *txtMsg = [_msgdb messageAtIndex:indexPath.row];
    if (!txtMsg || txtMsg.senderSession == 0) return;
    MLUser *target = [_model userWithSession:txtMsg.senderSession];
    if (!target || target == _model.connectedUser) return;
    _channel = nil;
    _user = target;
    [self setReceiverName:target.userName];
    if (self.view.window) [_textView becomeFirstResponder];
}

- (void)messageBubbleTableViewCell:(MUMessageBubbleTableViewCell *)cell requestedOpenURL:(NSURL *)url {
    if (!url) return;
    [UIApplication.sharedApplication openURL:url options:@{} completionHandler:nil];
}

- (void)messageBubbleTableViewCellDidRevealInvisibleInk:(MUMessageBubbleTableViewCell *)cell {
    NSIndexPath *indexPath = [_tableView indexPathForCell:cell];
    if (indexPath) {
        [_revealedInvisibleInkRows addIndex:indexPath.row];
    }
}

- (void)messageBubbleTableViewCellRequestedImageViewer:(MUMessageBubbleTableViewCell *)cell {
    NSIndexPath *indexPath = [_tableView indexPathForCell:cell];
    if (!indexPath) return;
    MUTextMessage *txtMsg = [_msgdb messageAtIndex:indexPath.row];
    if (!txtMsg || txtMsg.embeddedImageSizes.count == 0) return;
    [self.view endEditing:YES];
    MUMessagesDatabase *store = _msgdb;
    MUImageLoader loader = ^(void (^completion)(NSArray<UIImage *> *)) {
        [store loadImagesAtIndex:indexPath.row completion:completion];
    };
    MUImageViewController *imgViewController = [[MUImageViewController alloc] initWithImageLoader:loader];
    [self.navigationController pushViewController:imgViewController animated:YES];
}

- (void)messageBubbleTableViewCellRequestedCopy:(MUMessageBubbleTableViewCell *)cell {
    NSIndexPath *indexPath = [_tableView indexPathForCell:cell];
    if (!indexPath) return;
    MUTextMessage *txtMsg = [_msgdb messageAtIndex:indexPath.row];
    if (!txtMsg) return;
    if ([txtMsg.effectIdentifier isEqualToString:@"invisible_ink"] && ![_revealedInvisibleInkRows containsIndex:indexPath.row]) return;
    UIPasteboard *pasteboard = [UIPasteboard generalPasteboard];
    [pasteboard setValue:[txtMsg message] ?: @"" forPasteboardType:UTTypeUTF8PlainText.identifier];
}

- (void)messageBubbleTableViewCellRequestedDeletion:(MUMessageBubbleTableViewCell *)cell {
    NSIndexPath *indexPath = [_tableView indexPathForCell:cell];
    if (!indexPath) return;
    NSInteger row = indexPath.row;
    MUMessageLiveTransitionHostView *fv = _activeFlightOverlaysByRow[@(row)];
    if (fv) {
        fv.flightGeneration++;
        [fv.layer removeAllAnimations];
        [fv.sourceCell restoreExtractedClusterContainer];
        [fv removeFromSuperview];
        [_activeFlightOverlaysByRow removeObjectForKey:@(row)];
    }
    [_hiddenFlightRows removeIndex:row];
    [_revealedInvisibleInkRows removeIndex:row];

    NSInteger prevRow = [self nearestNonDeletedRowBeforeRow:row];
    NSInteger nextRow = [self nearestNonDeletedRowAfterRow:row];

    [_msgdb clearMessageAtIndex:row];
    [_messageHeights removeObjectForKey:@(row)];
    if (prevRow != NSNotFound) [_messageHeights removeObjectForKey:@(prevRow)];
    if (nextRow != NSNotFound) [_messageHeights removeObjectForKey:@(nextRow)];

    NSMutableArray<NSIndexPath *> *toReload = [NSMutableArray arrayWithObject:indexPath];
    if (prevRow != NSNotFound) [toReload addObject:[NSIndexPath indexPathForRow:prevRow inSection:0]];
    if (nextRow != NSNotFound) [toReload addObject:[NSIndexPath indexPathForRow:nextRow inSection:0]];
    [_tableView reloadRowsAtIndexPaths:toReload withRowAnimation:UITableViewRowAnimationFade];
}

- (void)messageBubbleTableViewCellRequestedAttachmentViewer:(MUMessageBubbleTableViewCell *)cell {
    NSIndexPath *indexPath = [_tableView indexPathForCell:cell];
    if (!indexPath) return;
    MUTextMessage *txtMsg = [_msgdb messageAtIndex:indexPath.row];
    if ([txtMsg hasAttachments]) {
        [self.view endEditing:YES];
        [cell setSelected:YES];
        MUMessagesDatabase *store = _msgdb;
        MUImageLoader loader = txtMsg.embeddedImageSizes.count ? ^(void (^completion)(NSArray<UIImage *> *)) { [store loadImagesAtIndex:indexPath.row completion:completion]; } : nil;
        if ([[txtMsg embeddedLinks] count] > 0) {
            MUMessageAttachmentViewController *attachmentViewController = [[MUMessageAttachmentViewController alloc] initWithImages:txtMsg.embeddedImages andLinks:txtMsg.embeddedLinks imageCount:txtMsg.embeddedImageSizes.count imageLoader:loader];
            [self.navigationController pushViewController:attachmentViewController animated:YES];
        } else {
            MUImageViewController *imgViewController = [[MUImageViewController alloc] initWithImageLoader:loader];
            [self.navigationController pushViewController:imgViewController animated:YES];
        }
    }
}

#pragma mark - MUMessageRecipientTableViewControllerDelegate

- (void)messageRecipientViewController:(MUMessageRecipientViewController *)viewCtrlr didSelectChannel:(MLChannel *)channel {
    _channel = channel;
    _user = nil;
    [self setReceiverName:[channel channelName]];
}

- (void)messageRecipientViewController:(MUMessageRecipientViewController *)viewCtrlr didSelectUser:(MLUser *)user {
    _channel = nil;
    _user = user;
    [self setReceiverName:[user userName]];
}

- (void)messageRecipientViewControllerDidSelectCurrentChannel:(MUMessageRecipientViewController *)viewCtrlr {
    _channel = nil;
    _user = nil;
    [self setReceiverName:[[[_model connectedUser] channel] channelName]];
}

#pragma mark - MLServerModel delegate

- (void)resetRecipientAfterReconnect {
    _sessionReconnecting = NO;
    _user = nil; _channel = nil;
    [self setReceiverName:_model.connectedUser.channel.channelName];
    [self updateSendButton];
}

- (void)setConnectionReconnecting:(BOOL)reconnecting {
    _sessionReconnecting = reconnecting;
    [self updateSendButton];
}

- (void)serverModel:(MLServerModel *)model userTalkStateChanged:(MLUser *)user {
    if (!user || !_tableView) return;
    BOOL speaking = (user.talkState != MLTalkStatePassive);
    for (UITableViewCell *rawCell in _tableView.visibleCells) {
        if (![rawCell isKindOfClass:MUMessageBubbleTableViewCell.class]) continue;
        NSIndexPath *ip = [_tableView indexPathForCell:rawCell];
        if (!ip) continue;
        MUTextMessage *msg = [_msgdb messageAtIndex:ip.row];
        if (msg && !msg.isSentBySelf && msg.senderSession == user.session) {
            [(MUMessageBubbleTableViewCell *)rawCell setSenderIsSpeaking:speaking animated:YES];
        }
    }
}

- (void)serverModel:(MLServerModel *)model joinedServerAsUser:(MLUser *)user withWelcomeMessage:(MLTextMessage *)msg {
    if (!_user && !_channel) [self setReceiverName:user.channel.channelName];
    [self storeMessage:msg
               heading:NSLocalizedString(@"Welcome Message", @"Title for welcome message")
            senderName:nil
         senderSession:0
            clusterKey:@"in:system"
       isDirectMessage:NO
   isCustomDestination:NO
            sentBySelf:NO
        flightSnapshot:nil];
}

- (void)serverModel:(MLServerModel *)model userMoved:(MLUser *)user toChannel:(MLChannel *)chan fromChannel:(MLChannel *)prevChan byUser:(MLUser *)mover {
    if (user == [_model connectedUser]) {
        if (_user == nil && _channel == nil) {
            [self setReceiverName:[[[_model connectedUser] channel] channelName]];
        }
    }
}

- (void)serverModel:(MLServerModel *)model userLeft:(MLUser *)user {
    if (user == _user) {
        _user = nil;
        [self setReceiverName:[[[_model connectedUser] channel] channelName]];
    }
}

- (void)serverModel:(MLServerModel *)model channelRenamed:(MLChannel *)channel {
    if (channel == _channel) {
        [self setReceiverName:[channel channelName]];
    } else if (_channel == nil && _user == nil && [[_model connectedUser] channel] == channel) {
        [self setReceiverName:[[[_model connectedUser] channel] channelName]];
    }
}

- (void)serverModel:(MLServerModel *)model channelRemoved:(MLChannel *)channel {
    if (channel == _channel) {
        _channel = nil;
        [self setReceiverName:[[[_model connectedUser] channel] channelName]];
    }
}

- (UNNotificationRequest *)backgroundNotificationRequestForMessage:(MLTextMessage *)msg fromUser:(MLUser *)user {
    NSString *html = msg.HTMLString ?: @"";
    BOOL isInvisibleInk = [html rangeOfString:@"data-mumble-effect=\"invisible_ink\"" options:NSCaseInsensitiveSearch].location != NSNotFound ||
                          [html rangeOfString:@"data-mumble-effect='invisible_ink'" options:NSCaseInsensitiveSearch].location != NSNotFound;
    NSString *msgText = isInvisibleInk
        ? NSLocalizedString(@"Invisible Ink", nil)
        : [[msg plainTextString] stringByTrimmingCharactersInSet:NSCharacterSet.whitespaceAndNewlineCharacterSet];
    NSUInteger numImages = [[msg embeddedImages] count];
    if ([msgText length] == 0) {
        if (numImages == 0) {
            msgText = NSLocalizedString(@"(Empty body)", nil);
        } else if (numImages == 1) {
            msgText = NSLocalizedString(@"(Message with image attachment)", nil);
        } else if (numImages > 1) {
            msgText = NSLocalizedString(@"(Message with image attachments)", nil);
        }
    }

    UNMutableNotificationContent *content = [[UNMutableNotificationContent alloc] init];
    content.body = msgText;
    content.title = user ? [user userName] : NSLocalizedString(@"Server Message", @"A message sent from the server itself");
    content.sound = [UNNotificationSound defaultSound];
    content.threadIdentifier = _model.hostname.length ? _model.hostname : @"mumble";

    NSString *identifier = [NSString stringWithFormat:@"com.rubycore.mumble.TextMessageNotification.%@", NSUUID.UUID.UUIDString];
    return [UNNotificationRequest requestWithIdentifier:identifier content:content trigger:nil];
}

- (void)serverModel:(MLServerModel *)model textMessageReceived:(MLTextMessage *)msg fromUser:(MLUser *)user {
    NSString *heading = NSLocalizedString(@"Server Message", @"A message sent from the server itself");
    NSString *senderName = nil;
    NSUInteger senderSession = 0;
    NSString *clusterKey = @"in:system";
    if (user != nil) {
        heading = [NSString stringWithFormat:NSLocalizedString(@"From %@", @"Message sender title"), [user userName]];
        senderName = user.userName;
        senderSession = user.session;
        clusterKey = [NSString stringWithFormat:@"in:user:%lu:%@", (unsigned long)user.session, user.userName ?: @""];
    }
    [self storeMessage:msg
               heading:heading
            senderName:senderName
         senderSession:senderSession
            clusterKey:clusterKey
       isDirectMessage:NO
   isCustomDestination:NO
            sentBySelf:NO
        flightSnapshot:nil];

    UIApplication *app = [UIApplication sharedApplication];
    if ([app applicationState] == UIApplicationStateBackground) {
        UNNotificationRequest *notificationReq = [self backgroundNotificationRequestForMessage:msg fromUser:user];
        [[UNUserNotificationCenter currentNotificationCenter] addNotificationRequest:notificationReq withCompletionHandler:nil];
        [MUApplicationDelegate incrementApplicationBadgeCount];
    }
}

@end
