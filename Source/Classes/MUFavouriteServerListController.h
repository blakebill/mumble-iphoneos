// Use of this source code is governed by the BSD-style license in LICENSE.
#import "MUFavouriteServer.h"
@interface MUFavouriteServerListController : UITableViewController
- (id) init;
- (void) presentNewFavouriteDialog;
- (void) presentEditDialogForFavourite:(MUFavouriteServer *)favServ;
@end
