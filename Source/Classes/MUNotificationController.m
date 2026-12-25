#import "MUNotificationController.h"

@interface MUServerNotice : NSObject
@property(nonatomic, copy) NSString *text;
@property(nonatomic, weak) UIViewController *presenter;
@end
@implementation MUServerNotice @end

@implementation MUNotificationController {
    NSMutableArray<MUServerNotice *> *_notificationQueue;
    __weak UIAlertController *_activeAlert;
    BOOL _running, _retryScheduled;
}
+ (MUNotificationController *)sharedController {
    static MUNotificationController *c; static dispatch_once_t o; dispatch_once(&o, ^{ c = [self new]; }); return c;
}
- (id)init {
    if ((self = [super init])) { _notificationQueue = [NSMutableArray array]; [NSNotificationCenter.defaultCenter addObserver:self selector:@selector(becameActive:) name:UISceneDidActivateNotification object:nil]; }
    return self;
}
- (void)dealloc { [NSNotificationCenter.defaultCenter removeObserver:self]; }
- (BOOL)hasLiveActiveAlert { UIAlertController *a = _activeAlert; return a && (a.presentingViewController != nil || a.isBeingPresented); }
- (void)becameActive:(NSNotification *)n { if (_running && ![self hasLiveActiveAlert]) _running = NO; if (!_running) [self showNext]; }

- (void)addNotification:(NSString *)text fromViewController:(UIViewController *)presenter {
    if (!NSThread.isMainThread) { dispatch_async(dispatch_get_main_queue(), ^{ [self addNotification:text fromViewController:presenter]; }); return; }
    if (_running && ![self hasLiveActiveAlert]) _running = NO;
    if (text.length && presenter && _notificationQueue.count < 10) {
        MUServerNotice *n = [MUServerNotice new]; n.text = text; n.presenter = presenter; [_notificationQueue addObject:n];
    }
    if (!_running) [self showNext];
}

- (void)showNext {
    if (_running && [self hasLiveActiveAlert]) return;
    _running = NO;
    while (_notificationQueue.count && !_notificationQueue.firstObject.presenter) [_notificationQueue removeObjectAtIndex:0];
    if (!_notificationQueue.count) return;
    UIViewController *p = _notificationQueue.firstObject.presenter;
    UIWindowScene *sc = p.viewIfLoaded.window.windowScene;
    if (!sc || sc.activationState != UISceneActivationStateForegroundActive) return;
    while (p.presentedViewController) p = p.presentedViewController;
    if ([p isKindOfClass:UIAlertController.class] || p.isBeingPresented || p.isBeingDismissed || p.transitionCoordinator) {
        if (!_retryScheduled) { _retryScheduled = YES; dispatch_after(dispatch_time(DISPATCH_TIME_NOW, NSEC_PER_SEC / 2), dispatch_get_main_queue(), ^{ self->_retryScheduled = NO; [self showNext]; }); }
        return;
    }
    _running = YES;
    UIAlertController *a = [UIAlertController alertControllerWithTitle:NSLocalizedString(@"Server Notice", nil) message:_notificationQueue.firstObject.text preferredStyle:UIAlertControllerStyleAlert];
    _activeAlert = a; [_notificationQueue removeObjectAtIndex:0];
    [a addAction:[UIAlertAction actionWithTitle:NSLocalizedString(@"OK", nil) style:UIAlertActionStyleCancel handler:^(UIAlertAction *x) {
        self->_activeAlert = nil; self->_running = NO; dispatch_async(dispatch_get_main_queue(), ^{ [self showNext]; });
    }]];
    [p presentViewController:a animated:YES completion:nil];
}
@end
