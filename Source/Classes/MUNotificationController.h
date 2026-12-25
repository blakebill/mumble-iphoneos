// Use of this source code is governed by the BSD-style license in LICENSE.
@import Foundation;
@class UIViewController;
@interface MUNotificationController : NSObject
+ (MUNotificationController *) sharedController;
- (void)addNotification:(NSString *)text fromViewController:(UIViewController *)presenter;
@end
