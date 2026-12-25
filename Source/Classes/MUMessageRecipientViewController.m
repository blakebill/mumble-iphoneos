// Use of this source code is governed by the BSD-style license in LICENSE.
#import "MUMessageRecipientViewController.h"
#import "MUUserStateAcessoryView.h"
#import "MUImage.h"
#import "MUInterface.h"
#import "MUServerTableViewCell.h"
@implementation MUMessageRecipientViewController {
    MLServerModel *_serverModel; NSMutableArray *_modelItems; NSMutableDictionary *_userIndexMap;
    __weak id<MUMessageRecipientViewControllerDelegate> _delegate; BOOL _refreshScheduled;
}
- (id)initWithServerModel:(MLServerModel *)model { if ((self = [super initWithStyle:UITableViewStylePlain])) { _serverModel = model; [_serverModel addDelegate:self]; } return self; }
- (void)dealloc { [_serverModel removeDelegate:self]; }
- (id<MUMessageRecipientViewControllerDelegate>)delegate { return _delegate; }
- (void)setDelegate:(id<MUMessageRecipientViewControllerDelegate>)delegate { _delegate = delegate; }
- (void)rebuildModelArrayFromChannel:(MLChannel *)channel { _modelItems = [NSMutableArray array]; _userIndexMap = [NSMutableDictionary dictionary]; if (channel) [self addChannelTreeToModel:channel indentLevel:0]; }
- (void)addChannelTreeToModel:(MLChannel *)channel indentLevel:(NSInteger)indent {
    [_modelItems addObject:@[@(indent), channel]];
    for (MLUser *u in channel.users) { _userIndexMap[@(u.session)] = @(_modelItems.count); [_modelItems addObject:@[@(indent + 1), u]]; }
    for (MLChannel *ch in channel.channels) [self addChannelTreeToModel:ch indentLevel:indent + 1];
}
- (NSInteger)indexForUser:(MLUser *)user { NSNumber *i = user ? _userIndexMap[@(user.session)] : nil; return i ? 1 + i.integerValue : NSNotFound; }
- (void)reloadUser:(MLUser *)user {
    if (!self.viewIfLoaded.window) return;
    NSInteger row = [self indexForUser:user]; if (row == NSNotFound) return;
    UITableViewCell *cell = [self.tableView cellForRowAtIndexPath:[NSIndexPath indexPathForRow:row inSection:0]];
    if (!cell || ![cell.contentConfiguration isKindOfClass:UIListContentConfiguration.class]) return;
    cell.accessoryView = [MUUserStateAcessoryView viewForUser:user];
    UIListContentConfiguration *c = [(UIListContentConfiguration *)cell.contentConfiguration copy];
    c.image = [MUImage userTalkSymbolForState:user.talkState]; c.imageProperties.tintColor = [MUImage userTalkColorForState:user.talkState];
    cell.contentConfiguration = c;
}
- (void)scheduleRefresh {
    if (!self.viewIfLoaded.window || _refreshScheduled) return;
    _refreshScheduled = YES; __weak MUMessageRecipientViewController *weakSelf = self;
    dispatch_async(dispatch_get_main_queue(), ^{ MUMessageRecipientViewController *c = weakSelf; if (!c || !c->_refreshScheduled) return; c->_refreshScheduled = NO; if (!c.viewIfLoaded.window) return; [c rebuildModelArrayFromChannel:c->_serverModel.rootChannel]; [c.tableView reloadData]; });
}
- (void)viewWillAppear:(BOOL)animated {
    [super viewWillAppear:animated]; _refreshScheduled = NO;
    MUConfigureDetailTable(self, NSLocalizedString(@"Message Recipient", nil)); self.tableView.estimatedRowHeight = 48;
    self.navigationItem.leftBarButtonItem = [[UIBarButtonItem alloc] initWithBarButtonSystemItem:UIBarButtonSystemItemCancel target:self action:@selector(cancelClicked:)];
    [self rebuildModelArrayFromChannel:_serverModel.rootChannel]; [self.tableView reloadData];
}
- (void)viewWillDisappear:(BOOL)animated { [super viewWillDisappear:animated]; _refreshScheduled = NO; }
- (void)cancelClicked:(id)sender { [self dismissViewControllerAnimated:YES completion:nil]; }
- (NSInteger)numberOfSectionsInTableView:(UITableView *)tv { return 1; }
- (NSInteger)tableView:(UITableView *)tv numberOfRowsInSection:(NSInteger)s { return 1 + _modelItems.count; }
- (CGFloat)tableView:(UITableView *)tv heightForRowAtIndexPath:(NSIndexPath *)p { return UITableViewAutomaticDimension; }
- (void)tableView:(UITableView *)tv willDisplayCell:(UITableViewCell *)c forRowAtIndexPath:(NSIndexPath *)p { c.backgroundColor = UIColor.systemBackgroundColor; }
- (UITableViewCell *)tableView:(UITableView *)tv cellForRowAtIndexPath:(NSIndexPath *)path {
    MUServerTableViewCell *cell = [tv dequeueReusableCellWithIdentifier:@"MUMessageRecipientCell"] ?: [[MUServerTableViewCell alloc] initWithReuseIdentifier:@"MUMessageRecipientCell"];
    UIListContentConfiguration *c = [UIListContentConfiguration cellConfiguration];
    NSInteger indent = 0; BOOL bold = !path.row; cell.channelRow = YES; cell.accessoryView = nil; c.imageProperties.tintColor = UIColor.secondaryLabelColor;
    if (!path.row) { c.text = NSLocalizedString(@"Current Channel", nil); c.image = [MUImage channelSymbolForCurrentChannel:YES]; }
    else {
        NSArray *item = _modelItems[path.row - 1]; indent = [item[0] integerValue]; id obj = item[1];
        if ([obj isKindOfClass:MLChannel.class]) { MLChannel *ch = obj; c.text = ch.channelName; bold = ch == _serverModel.connectedUser.channel; c.image = [MUImage channelSymbolForCurrentChannel:bold]; }
        else { MLUser *u = obj; c.text = u.userName; c.image = [MUImage userTalkSymbolForState:u.talkState]; c.imageProperties.tintColor = [MUImage userTalkColorForState:u.talkState]; bold = u == _serverModel.connectedUser; cell.channelRow = NO; cell.accessoryView = [MUUserStateAcessoryView viewForUser:u]; }
    }
    c.textProperties.font = [UIFont preferredFontForTextStyle:bold ? UIFontTextStyleHeadline : UIFontTextStyleBody compatibleWithTraitCollection:self.traitCollection];
    c.textProperties.numberOfLines = 0; c.imageProperties.maximumSize = c.imageProperties.reservedLayoutSize = CGSizeMake(40, 24);
    c.directionalLayoutMargins = NSDirectionalEdgeInsetsMake(10, 16 + indent * 14, 10, 16); c.imageToTextPadding = 8;
    cell.contentConfiguration = c; cell.selectionStyle = UITableViewCellSelectionStyleDefault; return cell;
}
- (void)tableView:(UITableView *)tv didSelectRowAtIndexPath:(NSIndexPath *)path {
    if (!path.row) [_delegate messageRecipientViewControllerDidSelectCurrentChannel:self];
    else if ((NSUInteger)(path.row - 1) < _modelItems.count) { id o = _modelItems[(NSUInteger)(path.row - 1)][1]; if ([o isKindOfClass:MLChannel.class]) [_delegate messageRecipientViewController:self didSelectChannel:o]; else if ([o isKindOfClass:MLUser.class]) [_delegate messageRecipientViewController:self didSelectUser:o]; }
    [tv deselectRowAtIndexPath:path animated:YES]; [self dismissViewControllerAnimated:YES completion:nil];
}
- (void)serverModel:(MLServerModel *)m joinedServerAsUser:(MLUser *)u { [self scheduleRefresh]; }
- (void)serverModel:(MLServerModel *)m userJoined:(MLUser *)u { [self scheduleRefresh]; }
- (void)serverModel:(MLServerModel *)m userLeft:(MLUser *)u { [self scheduleRefresh]; }
- (void)serverModel:(MLServerModel *)m userRenamed:(MLUser *)u { [self scheduleRefresh]; }
- (void)serverModel:(MLServerModel *)m channelAdded:(MLChannel *)c { [self scheduleRefresh]; }
- (void)serverModel:(MLServerModel *)m channelRemoved:(MLChannel *)c { [self scheduleRefresh]; }
- (void)serverModel:(MLServerModel *)m channelMoved:(MLChannel *)c { [self scheduleRefresh]; }
- (void)serverModel:(MLServerModel *)m channelRenamed:(MLChannel *)c { [self scheduleRefresh]; }
- (void)serverModel:(MLServerModel *)m channelPositionChanged:(MLChannel *)c { [self scheduleRefresh]; }
- (void)serverModel:(MLServerModel *)m userMoved:(MLUser *)u toChannel:(MLChannel *)c fromChannel:(MLChannel *)p byUser:(MLUser *)a { [self scheduleRefresh]; }
- (void)serverModel:(MLServerModel *)m userTalkStateChanged:(MLUser *)u { [self reloadUser:u]; }
- (void)serverModel:(MLServerModel *)m userSelfMuteDeafenStateChanged:(MLUser *)u { [self reloadUser:u]; }
- (void)serverModel:(MLServerModel *)m userMuteStateChanged:(MLUser *)u { [self reloadUser:u]; }
@end
