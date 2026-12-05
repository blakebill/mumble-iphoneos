// Copyright 2009-2012 The 'Mumble for iOS' Developers. All rights reserved.
// Use of this source code is governed by a BSD-style
// license that can be found in the LICENSE file.

#import <UIKit/UIKit.h>

@class MUMessageBubbleTableViewCell;

@interface MUMessageCellConfiguration : NSObject
@property(nonatomic,copy) NSString *heading;
@property(nonatomic,copy) NSString *accessibilityHeading;
@property(nonatomic) BOOL senderIsSpeaking;
@property(nonatomic) BOOL isDirectMessage;
@property(nonatomic) BOOL canDirectMessageSender;
@property(nonatomic,copy) NSString *timeSeparatorText;
@property(nonatomic,copy) NSString *sideTimestampText;
@property(nonatomic,copy) NSString *message;
@property(nonatomic,copy) NSString *replyAuthor;
@property(nonatomic,copy) NSString *replyPreview;
@property(nonatomic,copy) NSArray<NSValue *> *imageSizes;
@property(nonatomic,copy) NSArray<UIImage *> *images;
@property(nonatomic,strong) NSURL *primaryLinkURL;
@property(nonatomic,copy) NSString *footer;
@property(nonatomic) BOOL rightSide;
@property(nonatomic) BOOL hasUpperClusterNeighbor;
@property(nonatomic) BOOL hasLowerClusterNeighbor;
@property(nonatomic) BOOL invisibleInkRevealed;
@property(nonatomic,copy) NSString *effectIdentifier;
@end

@protocol MUMessageBubbleTableViewCellDelegate <NSObject>
- (void) messageBubbleTableViewCellRequestedAttachmentViewer:(MUMessageBubbleTableViewCell *)cell;
- (void) messageBubbleTableViewCellRequestedDeletion:(MUMessageBubbleTableViewCell *)cell;
- (void) messageBubbleTableViewCellRequestedCopy:(MUMessageBubbleTableViewCell *)cell;
@optional
- (void) messageBubbleTableViewCellRequestedReply:(MUMessageBubbleTableViewCell *)cell;
- (void) messageBubbleTableViewCellRequestedDirectMessage:(MUMessageBubbleTableViewCell *)cell;
- (void) messageBubbleTableViewCellRequestedImageViewer:(MUMessageBubbleTableViewCell *)cell;
- (void) messageBubbleTableViewCell:(MUMessageBubbleTableViewCell *)cell requestedOpenURL:(NSURL *)url;
- (void) messageBubbleTableViewCellDidRevealInvisibleInk:(MUMessageBubbleTableViewCell *)cell;
@end

@interface MUMessageBubbleTableViewCell : UITableViewCell
+ (CGFloat) heightForCellWithConfiguration:(MUMessageCellConfiguration *)config width:(CGFloat)width traitCollection:(UITraitCollection *)traits;
+ (UIColor *) outgoingBubbleColorAtViewportProgress:(CGFloat)progress traitCollection:(UITraitCollection *)traits;

- (id) initWithReuseIdentifier:(NSString *)reuseIdentifier;
- (void) applyConfiguration:(MUMessageCellConfiguration *)config animateTailMorph:(BOOL)animateTail;
- (void) setSelected:(BOOL)selected;
- (void) setSenderIsSpeaking:(BOOL)speaking animated:(BOOL)animated;
- (void) updateViewportGradientInScrollView:(UIScrollView *)scrollView;
- (void) setFlightContentHidden:(BOOL)hidden;
- (BOOL) isFlightContentHidden;
- (BOOL) isInvisibleInkRevealed;
- (void) revealInvisibleInkAtPoint:(CGPoint)pointInCell animated:(BOOL)animated;
- (void) playBubbleEffect:(NSString *)effectIdentifier;
- (BOOL) isEditMenuVisible;
- (CGRect) textBubbleBackgroundFrameInView:(UIView *)targetView;
- (BOOL) isJumboEmojiBubble;
- (UIView *) extractClusterContainerForFlightTransition;
- (void) restoreExtractedClusterContainer;
- (void) animateExtractedMorphFromCapsuleSize:(CGSize)capsuleSize
                      composerContentSnapshot:(UIView *)composerContentSnapshot
                           textFrameInCapsule:(CGRect)textFrameInCapsule
                             initialFillColor:(UIColor *)initialFillColor
                           horizontalDuration:(CFTimeInterval)horizontalDuration
                             verticalDuration:(CFTimeInterval)verticalDuration;
- (void) dismissEditMenu;

- (id<MUMessageBubbleTableViewCellDelegate>) delegate;
- (void) setDelegate:(id<MUMessageBubbleTableViewCellDelegate>)delegate;
@end
