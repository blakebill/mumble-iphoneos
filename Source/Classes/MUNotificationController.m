// Use of this source code is governed by the BSD-style license in LICENSE.
#import "MUNotificationController.h"

@interface MUServerNotice : NSObject
@property(nonatomic, copy) NSString *text;
@property(nonatomic, weak) UIViewController *presenter;
@end
@implementation MUServerNotice
@end

@implementation MUNotificationController {
    NSMutableArray<MUServerNotice *> *_notificationQueue;
    __weak UIAlertController *_activeAlert;
    BOOL _running;
    BOOL _retryScheduled;
}
+ (MUNotificationController *)sharedController {
    static MUNotificationController *controller; static dispatch_once_t once;
    dispatch_once(&once, ^{ controller = [self new]; }); return controller;
}
- (id)init {
    if ((self = [super init])) {
        _notificationQueue = [NSMutableArray array];
        [NSNotificationCenter.defaultCenter addObserver:self selector:@selector(becameActive:) name:UISceneDidActivateNotification object:nil];
    }
    return self;
}
- (void)dealloc { [NSNotificationCenter.defaultCenter removeObserver:self]; }
- (BOOL)hasLiveActiveAlert {
    UIAlertController *alert = _activeAlert;
    return alert && (alert.presentingViewController != nil || alert.isBeingPresented);
}
- (void)becameActive:(NSNotification *)notification {
    if (_running && ![self hasLiveActiveAlert]) _running = NO;
    if (!_running) [self showNext];
}
- (void)addNotification:(NSString *)text fromViewController:(UIViewController *)presenter {
    if (!NSThread.isMainThread) { dispatch_async(dispatch_get_main_queue(), ^{ [self addNotification:text fromViewController:presenter]; }); return; }
    if (_running && ![self hasLiveActiveAlert]) _running = NO;
    if (text.length && presenter && _notificationQueue.count < 10) {
        MUServerNotice *notice = [MUServerNotice new];
        notice.text = text; notice.presenter = presenter;
        [_notificationQueue addObject:notice];
    }
    if (!_running) [self showNext];
}
- (void)showNext {
    if (_running && [self hasLiveActiveAlert]) return;
    _running = NO;
    while (_notificationQueue.count && !_notificationQueue.firstObject.presenter) [_notificationQueue removeObjectAtIndex:0];
    if (!_notificationQueue.count) return;
    UIViewController *presenter = _notificationQueue.firstObject.presenter;
    UIWindowScene *scene = presenter.viewIfLoaded.window.windowScene;
    if (!scene || scene.activationState != UISceneActivationStateForegroundActive) return;
    while (presenter.presentedViewController) presenter = presenter.presentedViewController;
    if ([presenter isKindOfClass:UIAlertController.class] || presenter.isBeingPresented || presenter.isBeingDismissed || presenter.transitionCoordinator) {
        if (!_retryScheduled) {
            _retryScheduled = YES;
            dispatch_after(dispatch_time(DISPATCH_TIME_NOW, NSEC_PER_SEC / 2), dispatch_get_main_queue(), ^{
                self->_retryScheduled = NO;
                [self showNext];
            });
        }
        return;
    }
    _running = YES;
    UIAlertController *alert = [UIAlertController alertControllerWithTitle:NSLocalizedString(@"Server Notice", nil) message:_notificationQueue.firstObject.text preferredStyle:UIAlertControllerStyleAlert];
    _activeAlert = alert;
    [_notificationQueue removeObjectAtIndex:0];
    [alert addAction:[UIAlertAction actionWithTitle:NSLocalizedString(@"OK", nil) style:UIAlertActionStyleCancel handler:^(UIAlertAction *action) {
        self->_activeAlert = nil;
        self->_running = NO;
        dispatch_async(dispatch_get_main_queue(), ^{ [self showNext]; });
    }]];
    [presenter presentViewController:alert animated:YES completion:nil];
}
@end
