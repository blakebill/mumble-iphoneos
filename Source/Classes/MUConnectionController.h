// Use of this source code is governed by the BSD-style license in LICENSE.
#import <Foundation/Foundation.h>
FOUNDATION_EXPORT NSNotificationName const MUConnectionStateDidChangeNotification;
@class MUFavouriteServer, UIView, UIViewController;
typedef NS_ENUM(NSUInteger,MUConnectionState) {
    MUConnectionStateIdle, MUConnectionStateConnecting, MUConnectionStateAuthenticating,
    MUConnectionStateAwaitingCertificate, MUConnectionStateAwaitingCredentials,
    MUConnectionStateConnected, MUConnectionStateReconnecting, MUConnectionStateDisconnecting
};
@interface MUConnectionController : NSObject
// Main-thread owned. Notifications coalesce to the latest state. Capture demand
// follows hasActiveSession, including recovery; isConnected means joined now.
@property(nonatomic,readonly) MUConnectionState state;
@property(nonatomic,readonly) BOOL hasActiveSession, hasPendingConnection;
+ (MUConnectionController *) sharedController;
+ (void)presentServerActionsWithName:(NSString *)name hostname:(NSString *)hostname port:(NSUInteger)port fromViewController:(UIViewController *)parent sourceView:(UIView *)sourceView onAddFavourite:(dispatch_block_t)onAddFavourite;
- (void) connectToHostname:(NSString *)hostName port:(NSUInteger)port withUsername:(NSString *)userName andPassword:(NSString *)password withParentViewController:(UIViewController *)parentViewController;
- (void)connectToHostname:(NSString *)hostName port:(NSUInteger)port withUsername:(NSString *)userName andPassword:(NSString *)password displayName:(NSString *)displayName channelPath:(NSArray<NSString *> *)channelPath withParentViewController:(UIViewController *)parentViewController;
- (void)connectToFavouriteServer:(MUFavouriteServer *)server withParentViewController:(UIViewController *)parentViewController;
- (void)setForceTCP:(BOOL)forceTCP;
- (BOOL) isConnected;
- (void) disconnectFromServer;
@end
