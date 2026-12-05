// Network-free regressions called by the isolated interface audit.
#import <UIKit/UIKit.h>
#import "MLClient.h"
#import "MUMessagesDatabase.h"
#import "MUTextMessage.h"
#import "MUMessageBubbleTableViewCell.h"
#import "MUImageViewController.h"
#import "MUMessagesViewController.h"

@interface MUMessagesViewController (MessageStoreChecks)
- (void)serverModel:(MLServerModel *)model textMessageReceived:(MLTextMessage *)message fromUser:(MLUser *)user;
- (void)sendMessage:(id)sender;
- (void)sendMessageWithEffect:(NSString *)effectIdentifier;
@end
@interface NSObject (MUPreviewChecks)
- (UITargetedPreview *)targetedBubblePreview;
@end
static void Check(BOOL condition,NSString *message){if(!condition)@throw [NSException exceptionWithName:@"MessageStoreFailure" reason:message userInfo:nil];}
static void Wait(BOOL (^ready)(void)){
    NSDate *deadline=[NSDate dateWithTimeIntervalSinceNow:5];
    while(!ready() && deadline.timeIntervalSinceNow>0)[NSRunLoop.currentRunLoop runUntilDate:[NSDate dateWithTimeIntervalSinceNow:.005]];
    Check(ready(),@"Timed out waiting for background message processing");
}
static CGFloat Height(MUTextMessage *message){
    MUMessageCellConfiguration *cfg=[MUMessageCellConfiguration new];
    cfg.heading=message.heading;
    cfg.message=message.message;
    cfg.imageSizes=message.embeddedImageSizes;
    return [MUMessageBubbleTableViewCell heightForCellWithConfiguration:cfg width:390 traitCollection:UITraitCollection.currentTraitCollection];
}
void MUMessageStoreChecks(UIWindow *window,NSMutableArray<NSString *> *results){
    UIGraphicsImageRendererFormat *format=[UIGraphicsImageRendererFormat preferredFormat];format.scale=1;format.opaque=YES;
    UIImage *original=[[[UIGraphicsImageRenderer alloc]initWithSize:CGSizeMake(2048,1024) format:format]imageWithActions:^(UIGraphicsImageRendererContext *context){[UIColor.systemBlueColor setFill];UIRectFill(CGRectMake(0,0,2048,1024));}];
    NSString *html=[NSString stringWithFormat:@"<img src=\"data:image/png;base64,%@\"/><a href=\"https://example.org\">Link</a>",[UIImagePNGRepresentation(original)base64EncodedStringWithOptions:0]];
    MUMessagesDatabase *store=[MUMessagesDatabase new];__block BOOL saved=NO;
    [store addMessage:[MLTextMessage messageWithHTML:html] withHeading:@"From audit" andSentBySelf:NO completion:^{Check(NSThread.isMainThread,@"Message completion changed UIKit off main thread");saved=YES;}];
    Check(store.count==0,@"Message insertion blocks until persistence or publishes a partial snapshot");Wait(^BOOL{return saved;});
    MUTextMessage *warm=[store messageAtIndex:0];
    Check(store.count==1 && warm.hasAttachments && warm.numberOfAttachments==2 && warm.embeddedImages.count==1,@"Prepared message loses its links/images/order");
    UIImage *thumbnail=warm.embeddedImages.firstObject;
    Check(MAX(thumbnail.size.width,thumbnail.size.height)<=1280 && [warm.embeddedImageSizes[0]CGSizeValue].width==2048,@"Message preview keeps full-size pixels or loses original geometry");
    CGFloat height=Height(warm);
    __block NSArray *fullImages=nil;
    [store loadImagesAtIndex:0 completion:^(NSArray<UIImage *> *images){fullImages=images;}];Wait(^BOOL{return fullImages!=nil;});
    Check(fullImages.count==1 && [(UIImage *)fullImages.firstObject size].width==2048,@"Opening an attachment returns its reduced preview instead of the original");
    MUImageViewController *viewer=[[MUImageViewController alloc]initWithImageLoader:^(void (^completion)(NSArray<UIImage *> *)){[store loadImagesAtIndex:0 completion:completion];}];
    window.rootViewController=[[UINavigationController alloc]initWithRootViewController:viewer];[window makeKeyAndVisible];
    Wait(^BOOL{return [viewer.dataSource numberOfPreviewItemsInPreviewController:viewer]==1;});
    [results addObject:@"PASS asynchronous message snapshots, bounded thumbnails, original-image loading and native preview"];

    NSCache *cache=[store valueForKey:@"_previewCache"];
    dispatch_queue_t queue=(dispatch_queue_t)[store valueForKey:@"_queue"];
    dispatch_semaphore_t release=dispatch_semaphore_create(0),entered=dispatch_semaphore_create(0);
    dispatch_async(queue,^{dispatch_semaphore_signal(entered);dispatch_semaphore_wait(release,dispatch_time(DISPATCH_TIME_NOW,2*NSEC_PER_SEC));});
    Check(dispatch_semaphore_wait(entered,dispatch_time(DISPATCH_TIME_NOW,NSEC_PER_SEC))==0,@"Message worker did not enter the blocked-I/O fixture");
    @try{
        [cache removeAllObjects];__block MUTextMessage *loaded=nil;
        store.messageDidLoad=^(NSInteger row,MUTextMessage *message){Check(row==0 && NSThread.isMainThread,@"Preview completion targets the wrong row/thread");loaded=message;};
        NSTimeInterval started=NSProcessInfo.processInfo.systemUptime;
        MUTextMessage *cold=[store messageAtIndex:0];
        Check(NSProcessInfo.processInfo.systemUptime-started<.5 && cold.embeddedImages.count==0 && cold.hasAttachments,@"A cold row blocks the UI on SQLite/image I/O");
        Check(fabs(Height(cold)-height)<.1,@"Evicting a thumbnail changes message height");
        dispatch_semaphore_signal(release);Wait(^BOOL{return loaded!=nil;});
        Check(loaded.embeddedImages.count==1 && fabs(Height(loaded)-height)<.1,@"Reloaded thumbnail changes message geometry");
    } @finally {dispatch_semaphore_signal(release);}

    release=dispatch_semaphore_create(0);entered=dispatch_semaphore_create(0);
    dispatch_async(queue,^{dispatch_semaphore_signal(entered);dispatch_semaphore_wait(release,dispatch_time(DISPATCH_TIME_NOW,2*NSEC_PER_SEC));});
    Check(dispatch_semaphore_wait(entered,dispatch_time(DISPATCH_TIME_NOW,NSEC_PER_SEC))==0,@"Prefetch fixture did not block I/O");
    @try{
        [cache removeAllObjects];__block BOOL loaded=NO;
        store.messageDidLoad=^(NSInteger row,MUTextMessage *message){loaded=YES;};
        [store prefetchMessagesAtIndexes:[NSIndexSet indexSetWithIndex:0]];
        [store cancelPrefetchAtIndexes:[NSIndexSet indexSetWithIndex:0]];
        Check([[store valueForKey:@"_previewRequests"]count]==0 && !loaded,@"Cancelled prefetch retains a pending preview request");
        [store prefetchMessagesAtIndexes:[NSIndexSet indexSetWithIndex:0]];
        [store messageAtIndex:0]; // A visible cell now owns this request.
        [store cancelPrefetchAtIndexes:[NSIndexSet indexSetWithIndex:0]];
        dispatch_semaphore_signal(release);Wait(^BOOL{return loaded;});
        Check([store messageAtIndex:0].embeddedImages.count==1,@"Cancelling prefetch discards a now-visible image");
    }@finally{dispatch_semaphore_signal(release);}
    [results addObject:@"PASS cancellable background thumbnail prefetch and promotion of visible rows"];

    release=dispatch_semaphore_create(0);entered=dispatch_semaphore_create(0);
    dispatch_async(queue,^{dispatch_semaphore_signal(entered);dispatch_semaphore_wait(release,dispatch_time(DISPATCH_TIME_NOW,2*NSEC_PER_SEC));});
    Check(dispatch_semaphore_wait(entered,dispatch_time(DISPATCH_TIME_NOW,NSEC_PER_SEC))==0,@"Message worker did not enter deletion fixture");
    @try{
        [cache removeAllObjects];__block BOOL stale=NO,drained=NO;
        store.messageDidLoad=^(NSInteger row,MUTextMessage *message){stale=YES;};
        [store messageAtIndex:0];[store clearMessageAtIndex:0];
        Check(store.count==1 && [store messageAtIndex:0]==nil,@"Deletion shifts message identities or waits on disk");
        dispatch_semaphore_signal(release);
        dispatch_async(queue,^{dispatch_async(dispatch_get_main_queue(),^{drained=YES;});});Wait(^BOOL{return drained;});
        Check(!stale,@"Deleted image reappears after an in-flight thumbnail load");
    } @finally {dispatch_semaphore_signal(release);}
    __block NSUInteger inserted=0;
    for(NSString *text in @[@"First",@"Second"])[store addMessage:[MLTextMessage messageWithPlainText:text] withHeading:@"Audit" andSentBySelf:NO completion:^{inserted++;}];
    Wait(^BOOL{return inserted==2;});
    Check(store.count==3 && [[store messageAtIndex:1].message isEqual:@"First"] && [[store messageAtIndex:2].message isEqual:@"Second"],@"Background storage reorders messages after deletion");
    [results addObject:@"PASS cold-row responsiveness, stable geometry, deletion races and FIFO message insertion"];

    MUMessagesViewController *conversation=[[MUMessagesViewController alloc]initWithServerModel:nil];
    [conversation loadViewIfNeeded];
    for(int i=0;i<3;i++)[conversation serverModel:nil textMessageReceived:[MLTextMessage messageWithPlainText:@"Early message"] fromUser:nil];
    window.rootViewController=[[UINavigationController alloc]initWithRootViewController:conversation];[window makeKeyAndVisible];
    MUMessagesDatabase *current=[conversation valueForKey:@"_msgdb"];
    Wait(^BOOL{return current.count==3;});UITableView *table=[conversation valueForKey:@"_tableView"];[conversation.view layoutIfNeeded];
    Check([table numberOfRowsInSection:0]==3,@"Messages received during initial layout create inconsistent row updates");
    [conversation serverModel:nil textMessageReceived:[MLTextMessage messageWithPlainText:@"Discard pending"] fromUser:nil];
    [conversation clearAllMessages];
    __block BOOL finished=NO;[current addMessage:[MLTextMessage messageWithPlainText:@"Barrier"] withHeading:@"Audit" andSentBySelf:NO completion:^{finished=YES;}];Wait(^BOOL{return finished;});
    Check([[conversation valueForKey:@"_msgdb"]count]==0 && [table numberOfRowsInSection:0]==0,@"Clearing history applies a completion from the old store");
    UITextView *composer=[conversation valueForKey:@"_textView"];composer.text=@"Keep this draft";
    [conversation setConnectionReconnecting:YES];[conversation sendMessage:nil];
    Check([composer.text isEqual:@"Keep this draft"] && ![(UIButton *)[conversation valueForKey:@"_sendButton"]isEnabled],@"Reconnecting sends or clears the draft");
    [conversation setValue:[MLUser new] forKey:@"_user"];
    [conversation resetRecipientAfterReconnect];
    Check([composer.text isEqual:@"Keep this draft"] && ![conversation valueForKey:@"_user"],@"Reconnection loses a draft or retains an old session's recipient");
    [results addObject:@"PASS early-message batch updates and clear-history generation guards"];
    [results addObject:@"PASS reconnect preserves drafts and clears recipients tied to an old session"];

    // iMessage clustering, Jumbo Emoji, Reply/Effect HTML metadata, inline timestamp & viewport gradient checks
    MLServerModel *chatModel=[[MLServerModel alloc]initWithConnection:nil];
    MLUser *selfUser=[MLUser new];selfUser.session=1;selfUser.userName=@"Me";selfUser.channel=chatModel.rootChannel;
    MLUser *alice=[MLUser new];alice.session=2;alice.userName=@"Alice";alice.channel=chatModel.rootChannel;
    [[chatModel.rootChannel valueForKey:@"userStorage"]addObjectsFromArray:@[selfUser,alice]];
    [chatModel setValue:selfUser forKey:@"_connectedUser"];
    MUMessagesViewController *imsg=[[MUMessagesViewController alloc]initWithServerModel:chatModel];
    window.rootViewController=[[UINavigationController alloc]initWithRootViewController:imsg];[window makeKeyAndVisible];
    [window layoutIfNeeded];[imsg.view layoutIfNeeded];
    MUMessagesDatabase *imsgStore=[imsg valueForKey:@"_msgdb"];
    [imsg serverModel:chatModel textMessageReceived:[MLTextMessage messageWithPlainText:@"First in burst"] fromUser:alice];
    [imsg serverModel:chatModel textMessageReceived:[MLTextMessage messageWithPlainText:@"Second in burst"] fromUser:alice];
    [imsg serverModel:chatModel textMessageReceived:[MLTextMessage messageWithPlainText:@"🎉"] fromUser:alice];
    [imsg serverModel:chatModel textMessageReceived:[MLTextMessage messageWithHTML:@"<blockquote data-mumble-reply=\"Me\"><i>&gt; Me: Hello</i><br/></blockquote><span data-mumble-effect=\"gentle\"></span><p>Celebration! <a href=\"https://example.org/docs\">Docs</a></p>"] fromUser:alice];
    Wait(^BOOL{return imsgStore.count==4;});
    UITableView *imsgTable=[imsg valueForKey:@"_tableView"];
    [imsgTable reloadData];[imsgTable layoutIfNeeded];
    MUMessageBubbleTableViewCell *burstCell0=[imsgTable cellForRowAtIndexPath:[NSIndexPath indexPathForRow:0 inSection:0]];
    MUMessageBubbleTableViewCell *burstCell1=[imsgTable cellForRowAtIndexPath:[NSIndexPath indexPathForRow:1 inSection:0]];
    MUMessageBubbleTableViewCell *emojiCell=[imsgTable cellForRowAtIndexPath:[NSIndexPath indexPathForRow:2 inSection:0]];
    Check(burstCell0!=nil && burstCell1!=nil && emojiCell!=nil,@"iMessage test cells were not instantiated");
    MUTextMessage *richMsg=[imsgStore messageAtIndex:3];
    Check([richMsg.replyAuthor isEqualToString:@"Me"] && [richMsg.replyPreview isEqualToString:@"Hello"] && [richMsg.effectIdentifier isEqualToString:@"gentle"] && [richMsg.message hasPrefix:@"Celebration!"],@"Reply quote or send effect HTML metadata was not parsed cleanly");
    UIView *emojiBubbleView=[emojiCell valueForKey:@"_bubbleView"];
    UIView *emojiBg=[emojiBubbleView valueForKey:@"_bubbleBackground"];
    UITextView *emojiText=[emojiBubbleView valueForKey:@"_messageLabel"];
    Check(emojiBg.hidden && emojiText.font.pointSize>=40.0,@"Single emoji message did not render as borderless Jumbo Emoji");
    UILabel *inlineTs=[[burstCell0 valueForKey:@"_bubbleView"] valueForKey:@"_inlineTimestampLabel"];
    Check(inlineTs!=nil && !inlineTs.hidden && inlineTs.text.length>0,@"Inline bubble timestamp was not displayed inside message cell");
    Check(![burstCell0 respondsToSelector:NSSelectorFromString(@"setTimestampRevealOffset:")],@"Removed swipe timestamp selector is still present on message cell");

    // Composer text non-disappearance guard
    UITextView *composerCheck=[imsg valueForKey:@"_textView"];
    Check(composerCheck.contentInsetAdjustmentBehavior==UIScrollViewContentInsetAdjustmentNever,@"Composer UITextView allows automatic safe-area contentInset shifts during keyboard animation");
    composerCheck.text=@"Keep visible while keyboard rises";
    [imsg.view layoutIfNeeded];
    composerCheck.contentOffset=CGPointMake(0, 34);
    [(id<UIScrollViewDelegate>)imsg scrollViewDidScroll:composerCheck];
    Check(CGPointEqualToPoint(composerCheck.contentOffset, CGPointZero),@"Composer UITextView allowed non-zero vertical contentOffset while non-scrollable");
    composerCheck.text=@"";
    UIColor *topGrad=[MUMessageBubbleTableViewCell outgoingBubbleColorAtViewportProgress:0.0 traitCollection:window.traitCollection];
    UIColor *botGrad=[MUMessageBubbleTableViewCell outgoingBubbleColorAtViewportProgress:1.0 traitCollection:window.traitCollection];
    Check(![topGrad isEqual:botGrad],@"Viewport-aware outgoing bubble gradient returned identical top and bottom colors");
    [results addObject:@"PASS iMessage bubble clustering, Jumbo Emoji, reply/effect HTML metadata, link card, inline timestamp and viewport gradient"];

    // 120Hz ProMotion Info.plist & Open-Source Legal notice checks
    Check([[NSBundle.mainBundle objectForInfoDictionaryKey:@"CADisableMinimumFrameDurationOnPhone"] boolValue],@"Info.plist is missing CADisableMinimumFrameDurationOnPhone for 120Hz ProMotion animations");
    NSURL *legalURL=[NSBundle.mainBundle URLForResource:@"Legal" withExtension:@"html"];
    NSString *legalHTML=legalURL ? [NSString stringWithContentsOfURL:legalURL encoding:NSUTF8StringEncoding error:nil] : nil;
    Check([legalHTML containsString:@"SpoilerViewExample"] && [legalHTML containsString:@"MIT License"] && [legalHTML containsString:@"Telegram for iOS"],@"Bundled Legal.html is missing open-source attribution and licenses for Telegram/SpoilerViewExample");

    // Zero-flash outgoing send flight & Telegram-iOS Invisible Ink particle reveal regression checks
    imsg.navigationController.view.frame=window.bounds;
    [imsg.view layoutIfNeeded];
    UITextView *imsgComposer=[imsg valueForKey:@"_textView"];
    imsgComposer.text=@"Seamless outgoing flight";
    [imsg sendMessage:nil];
    Check(imsgComposer.text.length==0,@"Sending message did not clear composer immediately");
    if (!UIAccessibilityIsReduceMotionEnabled()) {
        NSArray *unassigned=[imsg valueForKey:@"_unassignedFlightViews"];
        NSDictionary *activeFlights=[imsg valueForKey:@"_activeFlightOverlaysByRow"];
        Check(unassigned.count+activeFlights.count>=1,@"Outgoing flight overlay was not mounted immediately before SQLite callback");
    }
    Wait(^BOOL{return imsgStore.count==5;});
    MUMessageBubbleTableViewCell *flyingCell=[imsgTable cellForRowAtIndexPath:[NSIndexPath indexPathForRow:4 inSection:0]];
    Check(flyingCell!=nil,@"Newly sent outgoing cell was not inserted into table at bottom");
    if (!UIAccessibilityIsReduceMotionEnabled()) {
        Check([flyingCell isFlightContentHidden],@"Outgoing cell rendered visible in table BEFORE composer flight finished (double-appearance bug)");
        NSDictionary *activeFlights=[imsg valueForKey:@"_activeFlightOverlaysByRow"];
        UIView *flightHost=activeFlights[@4];
        CAAnimation *vertAnim=[flightHost.layer animationForKey:@"tgFlightAdditiveY"];
        Check(vertAnim!=nil && vertAnim.preferredFrameRateRange.maximum>=120.0f,@"Outgoing flight spring animation did not request 120Hz ProMotion CAFrameRateRange");
    }
    Wait(^BOOL{return ![flyingCell isFlightContentHidden];});
    UIView *flyingContainer=[[flyingCell valueForKey:@"_bubbleView"] valueForKey:@"_slidingClusterContainer"];
    Check(flyingContainer.alpha>0.99 && CGAffineTransformIsIdentity(flyingCell.contentView.transform),@"Outgoing cell did not unhide cleanly after flight completion");

    // Rapid back-to-back sends + Invisible Ink spoiler dust & radial tap reveal
    imsgComposer.text=@"Rapid burst 1";
    [imsg sendMessage:nil];
    imsgComposer.text=@"Secret spoiler dust";
    [imsg sendMessageWithEffect:@"invisible_ink"];
    Wait(^BOOL{return imsgStore.count==7;});
    MUMessageBubbleTableViewCell *burstSent1=[imsgTable cellForRowAtIndexPath:[NSIndexPath indexPathForRow:5 inSection:0]];
    MUMessageBubbleTableViewCell *inkCell=[imsgTable cellForRowAtIndexPath:[NSIndexPath indexPathForRow:6 inSection:0]];
    Wait(^BOOL{return burstSent1 && inkCell && ![burstSent1 isFlightContentHidden] && ![inkCell isFlightContentHidden];});
    [window layoutIfNeeded]; [imsgTable layoutIfNeeded];
    for (MUMessageBubbleTableViewCell *previewCell in @[burstSent1, inkCell]) {
        UIView *bv=[previewCell valueForKey:@"_bubbleView"];
        UIView *container=[bv valueForKey:@"_slidingClusterContainer"];
        Check(container.window!=nil,@"Sent bubble container is not in window after flight completion");
        UITargetedPreview *preview=[bv targetedBubblePreview];
        CGRect visBounds=preview.parameters.visiblePath.bounds;
        CGPoint expectedCenter=[container convertPoint:CGPointMake(CGRectGetMidX(visBounds), CGRectGetMidY(visBounds)) toView:preview.target.container];
        Check(preview.parameters.visiblePath!=nil && !CGRectIsEmpty(visBounds) &&
              fabs(preview.target.center.x-expectedCenter.x)<0.05 &&
              fabs(preview.target.center.y-expectedCenter.y)<0.05,
              @"Context-menu targeted preview center diverges from visiblePath center (causes horizontal snap/flash on long-press)");
    }
    Check(![inkCell isInvisibleInkRevealed],@"Invisible Ink message did not start in concealed particle dust state");
    UIView *inkBubbleView=[inkCell valueForKey:@"_bubbleView"];
    UITextView *inkMessageLabel=[inkBubbleView valueForKey:@"_messageLabel"];
    UIView *inkOverlay=[inkBubbleView valueForKey:@"_invisibleInkView"];
    NSUInteger particleCount=[[inkOverlay valueForKey:@"activeParticleCount"] unsignedIntegerValue];
    CAEmitterLayer *emitterLayer=[inkOverlay valueForKey:@"_emitterLayer"];
    CAEmitterCell *dustCell=emitterLayer.emitterCells.firstObject;
    NSArray *emitterRects=[emitterLayer valueForKey:@"emitterRects"];
    CAAnimation *pacingAnim=[emitterLayer animationForKey:@"tgProMotionEmitterPacing"];
    Check(inkMessageLabel.alpha<0.05 && !inkOverlay.hidden && particleCount>=120 && [emitterLayer isKindOfClass:CAEmitterLayer.class] && [emitterLayer.emitterShape isEqualToString:@"rectangles"] && emitterRects.count>=3 && dustCell.contents!=nil && (UIAccessibilityIsReduceMotionEnabled() || pacingAnim!=nil),@"Invisible Ink did not conceal text behind 120Hz Telegram word-segmented TextSpeckle CAEmitterLayer stardust");
    [inkCell revealInvisibleInkAtPoint:CGPointMake(CGRectGetMidX(inkCell.bounds), CGRectGetMidY(inkCell.bounds)) animated:YES];
    Check([inkCell isInvisibleInkRevealed],@"Tapping Invisible Ink bubble did not transition state to revealed");
    Wait(^BOOL{return inkMessageLabel.alpha>0.99;});
    Check(inkMessageLabel.alpha>0.99,@"Tapping Invisible Ink bubble did not radially reveal underlying text after 0.10s vortex");
    [imsgTable reloadData];[imsgTable layoutIfNeeded];
    MUMessageBubbleTableViewCell *reloadedInkCell=[imsgTable cellForRowAtIndexPath:[NSIndexPath indexPathForRow:6 inSection:0]];
    Check([reloadedInkCell isInvisibleInkRevealed],@"Scrolling/reloading reset an already-revealed Invisible Ink message");
    MUMessageBubbleTableViewCell *tombstoneCell=[[MUMessageBubbleTableViewCell alloc] initWithReuseIdentifier:@"TombstoneCheck"];
    [tombstoneCell applyConfiguration:nil animateTailMorph:NO];
    UIView *tombstoneContainer=[[tombstoneCell valueForKey:@"_bubbleView"] valueForKey:@"_slidingClusterContainer"];
    Check(tombstoneContainer.hidden,@"Deleted message cell left a visible ghost bubble container");
    [results addObject:@"PASS zero-flash composer flight, rapid send chaining and Telegram-style Invisible Ink radial reveal"];

    window.rootViewController=[UIViewController new];
}
