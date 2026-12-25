// Use of this source code is governed by the BSD-style license in LICENSE.
#import "MLClient.h"
@interface MUServerRootViewController : UINavigationController
- (id) initWithConnection:(MLConnection *)conn andServerModel:(MLServerModel *)model;
@property(nonatomic,copy) void (^disconnectHandler)(NSString *title,NSString *message);
@end
