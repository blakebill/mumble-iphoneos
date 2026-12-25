// Use of this source code is governed by the BSD-style license in LICENSE.
@interface MUCountryServerListController : UIViewController 
- (id) initWithName:(NSString *)country serverList:(NSArray *)servers;
- (void) presentAddAsFavouriteDialogForServer:(NSDictionary *)serverItem;
@end
