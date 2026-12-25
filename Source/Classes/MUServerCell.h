// Use of this source code is governed by the BSD-style license in LICENSE.
#import "MLClient.h"
@class MUFavouriteServer;
@interface MUServerCell : UITableViewCell <MLServerPingerDelegate>
+ (NSString *) reuseIdentifier;
- (void) populateFromDisplayName:(NSString *)displayName hostName:(NSString *)hostName port:(NSString *)port;
- (void) populateFromFavouriteServer:(MUFavouriteServer *)favServ;
- (void) setShowsVerifiedCertificate:(BOOL)verified;
@end
