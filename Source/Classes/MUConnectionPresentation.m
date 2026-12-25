#import "MUConnectionPresentation.h"
#import "MUInterface.h"

static void MURunAfterTransition(UIViewController *vc, dispatch_block_t block) {
    if (vc.transitionCoordinator) [vc.transitionCoordinator animateAlongsideTransition:nil completion:^(id<UIViewControllerTransitionCoordinatorContext> c) { dispatch_async(dispatch_get_main_queue(), block); }];
    else block();
}

@implementation MUConnectionPresentation {
    NSUInteger _generation;
    __weak UIViewController *_presentedController;
}
- (void)invalidate { NSAssert(NSThread.isMainThread, @"Presentation runs on main"); ++_generation; [self dismissController:_presentedController completion:nil]; _presentedController = nil; }
- (void)presentAlert:(UIAlertController *)a whileCurrent:(BOOL (^)(void))c { [self presentViewController:a whileCurrent:c]; }
- (void)presentViewController:(UIViewController *)vc whileCurrent:(BOOL (^)(void))c { [self presentController:vc whileCurrent:c generation:_generation]; }
- (void)presentController:(UIViewController *)alert whileCurrent:(BOOL (^)(void))current generation:(NSUInteger)gen {
    NSAssert(NSThread.isMainThread, @"Presentation runs on main");
    UIViewController *presenter = self.presenter, *presented = presenter.presentedViewController;
    if (gen != _generation || !alert || !current() || !presenter.viewIfLoaded.window || presented == alert) return;
    if (!presented) {
        _presentedController = alert;
        if ([alert isKindOfClass:UIAlertController.class] && ((UIAlertController *)alert).textFields.count) MUPresentTextFieldAlert(presenter, (UIAlertController *)alert);
        else [presenter presentViewController:alert animated:YES completion:nil];
        return;
    }
    __weak MUConnectionPresentation *ws = self;
    MURunAfterTransition(presented, ^{
        MUConnectionPresentation *o = ws; if (!o || gen != o->_generation || !current()) return;
        if (!presented.presentingViewController) { [o presentController:alert whileCurrent:current generation:gen]; return; }
        [presented dismissViewControllerAnimated:YES completion:^{ [ws presentController:alert whileCurrent:current generation:gen]; }];
    });
}
- (void)dismissAlert:(UIAlertController *)a completion:(dispatch_block_t)c { [self dismissController:a completion:c]; }
- (void)dismissController:(UIViewController *)alert completion:(dispatch_block_t)completion {
    NSAssert(NSThread.isMainThread, @"Presentation runs on main");
    NSUInteger gen = _generation; __weak MUConnectionPresentation *ws = self;
    dispatch_block_t finish = ^{ MUConnectionPresentation *o = ws; if (o && gen == o->_generation && completion) completion(); };
    if (!alert.presentingViewController) { finish(); return; }
    MURunAfterTransition(alert, ^{
        MUConnectionPresentation *o = ws; if (!o || gen != o->_generation) return;
        if (alert.presentingViewController) [alert dismissViewControllerAnimated:YES completion:finish]; else finish();
    });
}
@end
