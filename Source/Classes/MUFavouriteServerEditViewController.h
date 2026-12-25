// Use of this source code is governed by the BSD-style license in LICENSE.
#import "MUFavouriteServer.h"
@interface MUFavouriteServerEditViewController : UITableViewController 
- (id) initInEditMode:(BOOL)editMode withContentOfFavouriteServer:(MUFavouriteServer *)favServ;
- (id) init;
- (instancetype)initForQuickConnect;
#pragma mark Accessors
- (MUFavouriteServer *) copyFavouriteFromContent;
#pragma mark Target and action handlers
- (void) setTarget:(id)target;
- (id) target;
- (void) setDoneAction:(SEL)action;
- (SEL) doneAction;
@end
