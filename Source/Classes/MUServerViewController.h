// Use of this source code is governed by the BSD-style license in LICENSE.
#import "MLClient.h"
@interface MUServerViewController : UITableViewController <MLServerModelDelegate>
- (id)initWithServerModel:(MLServerModel *)serverModel;
@property(nonatomic,weak) UIView *voiceControlsHostView;
@property(nonatomic,copy) void (^directMessageHandler)(MLUser *user);
@property(nonatomic) BOOL showsPaneTitle, voiceControlsAtSide, voiceControlsInToolbar;
@property(nonatomic,readonly) NSArray<UIBarButtonItem *> *voiceControlBarItems;
@property(nonatomic,readonly,getter=isSpeakerShowingRoutePicker) BOOL speakerShowingRoutePicker;
- (void)layoutVoiceControls;
- (void)refreshVoiceControls;
- (void)beginPushToTalk;
- (void)cancelPushToTalk;
- (void)toggleMicrophone:(id)sender;
- (void)toggleSpeaker:(id)sender;
- (void)setSpeakerShowingRoutePicker:(BOOL)showing animated:(BOOL)animated;
- (BOOL)presentAudioRoutePicker;
- (CGFloat)voiceControlsContentHeight;
@end
