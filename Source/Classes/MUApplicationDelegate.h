// Use of this source code is governed by the BSD-style license in LICENSE.
FOUNDATION_EXPORT NSNotificationName const MUAudioTransmissionModeDidChangeNotification;
@interface MUApplicationDelegate : NSObject <UIApplicationDelegate>
+ (void) setApplicationBadgeCount:(NSInteger)count;
+ (void) incrementApplicationBadgeCount;
- (void) reloadPreferences;
- (void)setAudioTransmitMethod:(NSString *)method;
- (void)requestNotificationAuthorizationIfNeeded;
- (void) installUserInterfaceInWindow:(UIWindow *)window;
- (BOOL) openMumbleURL:(NSURL *)url;
- (void) sceneWillResignActive;
- (void) sceneDidBecomeActive;
@end
