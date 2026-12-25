// Use of this source code is governed by the BSD-style license in LICENSE.
#import "MLClient.h"
@class MUMessageRecipientViewController;
@protocol MUMessageRecipientViewControllerDelegate
- (void) messageRecipientViewControllerDidSelectCurrentChannel:(MUMessageRecipientViewController *)viewCtrlr;
- (void) messageRecipientViewController:(MUMessageRecipientViewController *)viewCtrlr didSelectUser:(MLUser *)user;
- (void) messageRecipientViewController:(MUMessageRecipientViewController *)viewCtrlr didSelectChannel:(MLChannel *)channel;
@end
@interface MUMessageRecipientViewController : UITableViewController <MLServerModelDelegate>
- (id) initWithServerModel:(MLServerModel *)serverModel;
- (id<MUMessageRecipientViewControllerDelegate>) delegate;
- (void) setDelegate:(id<MUMessageRecipientViewControllerDelegate>)delegate;
@end
