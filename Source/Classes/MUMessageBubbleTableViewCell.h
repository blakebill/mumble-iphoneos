// Use of this source code is governed by the BSD-style license in LICENSE.
#import <UIKit/UIKit.h>
@class MUMessageBubbleTableViewCell;
@interface MUMessageCellConfiguration : NSObject
@property(nonatomic,copy) NSString *heading, *accessibilityHeading, *timeSeparatorText, *sideTimestampText, *message, *replyAuthor, *replyPreview, *footer, *effectIdentifier;
@property(nonatomic,copy) NSArray<NSValue *> *imageSizes;
@property(nonatomic,copy) NSArray<UIImage *> *images;
@property(nonatomic,strong) NSURL *primaryLinkURL;
@property(nonatomic) BOOL senderIsSpeaking, isDirectMessage, canDirectMessageSender, rightSide, hasUpperClusterNeighbor, hasLowerClusterNeighbor, invisibleInkRevealed;
@property(nonatomic) uint64_t cacheToken;
@property(nonatomic,strong) id precomputedLayout;
@end
@protocol MUMessageBubbleTableViewCellDelegate <NSObject>
- (void)messageBubbleTableViewCellRequestedAttachmentViewer:(MUMessageBubbleTableViewCell *)cell;
- (void)messageBubbleTableViewCellRequestedDeletion:(MUMessageBubbleTableViewCell *)cell;
- (void)messageBubbleTableViewCellRequestedCopy:(MUMessageBubbleTableViewCell *)cell;
@optional
- (void)messageBubbleTableViewCellRequestedReply:(MUMessageBubbleTableViewCell *)cell;
- (void)messageBubbleTableViewCellRequestedDirectMessage:(MUMessageBubbleTableViewCell *)cell;
- (void)messageBubbleTableViewCellRequestedImageViewer:(MUMessageBubbleTableViewCell *)cell;
- (void)messageBubbleTableViewCell:(MUMessageBubbleTableViewCell *)cell requestedOpenURL:(NSURL *)url;
- (void)messageBubbleTableViewCellDidRevealInvisibleInk:(MUMessageBubbleTableViewCell *)cell;
@end
@interface MUMessageBubbleTableViewCell : UITableViewCell
@property(nonatomic,weak) id<MUMessageBubbleTableViewCellDelegate> delegate;
@property(nonatomic,getter=isFlightContentHidden) BOOL flightContentHidden;
+ (CGFloat)heightForCellWithConfiguration:(MUMessageCellConfiguration *)config width:(CGFloat)width traitCollection:(UITraitCollection *)traits;
+ (UIColor *)outgoingBubbleColorAtViewportProgress:(CGFloat)progress traitCollection:(UITraitCollection *)traits;
- (id)initWithReuseIdentifier:(NSString *)reuseIdentifier;
- (void)applyConfiguration:(MUMessageCellConfiguration *)config animateTailMorph:(BOOL)animateTail;
- (void)setSelected:(BOOL)selected;
- (void)setSenderIsSpeaking:(BOOL)speaking animated:(BOOL)animated;
- (void)updateViewportGradientInScrollView:(UIScrollView *)scrollView;
- (BOOL)isInvisibleInkRevealed;
- (void)revealInvisibleInkAtPoint:(CGPoint)pointInCell animated:(BOOL)animated;
- (void)playBubbleEffect:(NSString *)effectIdentifier;
- (BOOL)isEditMenuVisible;
- (CGRect)textBubbleBackgroundFrameInView:(UIView *)targetView;
- (BOOL)isJumboEmojiBubble;
- (UIView *)extractClusterContainerForFlightTransition;
- (void)restoreExtractedClusterContainer;
- (void)animateExtractedMorphFromCapsuleSize:(CGSize)capsuleSize composerContentSnapshot:(UIView *)composerContentSnapshot textFrameInCapsule:(CGRect)textFrameInCapsule initialFillColor:(UIColor *)initialFillColor horizontalDuration:(CFTimeInterval)horizontalDuration verticalDuration:(CFTimeInterval)verticalDuration;
- (void)dismissEditMenu;
@end
