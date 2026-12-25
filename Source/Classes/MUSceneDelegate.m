#import "MUSceneDelegate.h"
#import "MUApplicationDelegate.h"
static MUApplicationDelegate *MUApp(void) { return (MUApplicationDelegate *)UIApplication.sharedApplication.delegate; }
@implementation MUSceneDelegate
- (void)scene:(UIScene *)scene willConnectToSession:(UISceneSession *)session options:(UISceneConnectionOptions *)opts {
    if (![scene isKindOfClass:UIWindowScene.class]) return;
    self.window = [[UIWindow alloc] initWithWindowScene:(UIWindowScene *)scene];
    [MUApp() installUserInterfaceInWindow:self.window];
    [self scene:scene openURLContexts:opts.URLContexts];
}
- (void)sceneDidDisconnect:(UIScene *)scene { self.window = nil; }
- (void)sceneWillResignActive:(UIScene *)scene { [MUApp() sceneWillResignActive]; }
- (void)sceneDidBecomeActive:(UIScene *)scene { [MUApp() sceneDidBecomeActive]; }
- (void)scene:(UIScene *)scene openURLContexts:(NSSet<UIOpenURLContext *> *)contexts { for (UIOpenURLContext *c in contexts) [MUApp() openMumbleURL:c.URL]; }
@end
