#import "MUApplicationDelegate.h"
#import "MUWelcomeScreenPhone.h"
#import "MUInterface.h"
#import "MUAppMenuViewController.h"
#import "MUOnboardingViewController.h"
#import "MUDatabase.h"
#import "MUCredentialStore.h"
#import "MUPublicServerList.h"
#import "MUConnectionController.h"
#import "MUNotificationController.h"
#import "MLClient.h"
#import <UserNotifications/UserNotifications.h>

static NSInteger MUApplicationBadgeCount = 0;
NSNotificationName const MUAudioTransmissionModeDidChangeNotification = @"MUAudioTransmissionModeDidChangeNotification";

@interface MUApplicationDelegate () <UIApplicationDelegate, UITabBarControllerDelegate, UINavigationControllerDelegate> {
    UIWindow *_window;
    UINavigationController *_navigationController, *_settingsNavigationController, *_onboardingNavigationController;
    UITabBarController *_tabBarController;
    MUPublicServerListFetcher *_publistFetcher;
    BOOL _connectionActive, _notificationAuthorizationRequested, _didCheckLegacyMigration;
    NSURL *_pendingMumbleURL;
    __weak UIAlertController *_switchServerAlert;
}
@end

@implementation MUApplicationDelegate
+ (void)setApplicationBadgeCount:(NSInteger)count { MUApplicationBadgeCount = MAX(0, count); [UNUserNotificationCenter.currentNotificationCenter setBadgeCount:MUApplicationBadgeCount withCompletionHandler:nil]; }
+ (void)incrementApplicationBadgeCount { [self setApplicationBadgeCount:MUApplicationBadgeCount + 1]; }

- (BOOL)application:(UIApplication *)application didFinishLaunchingWithOptions:(NSDictionary *)launchOptions {
    [NSNotificationCenter.defaultCenter addObserver:self selector:@selector(connectionStateChanged:) name:MUConnectionStateDidChangeNotification object:nil];
    [NSNotificationCenter.defaultCenter addObserver:self selector:@selector(credentialStorageFailed:) name:MUCredentialStorageDidFailNotification object:nil];
    [MUNotificationController sharedController]; [MUConnectionController sharedController];
    NSString *ver = [NSBundle.mainBundle objectForInfoDictionaryKey:@"CFBundleShortVersionString"], *bld = [NSBundle.mainBundle objectForInfoDictionaryKey:@"CFBundleVersion"];
    NSString *os = UIDevice.currentDevice.userInterfaceIdiom == UIUserInterfaceIdiomPad ? @"iPadOS" : @"iOS";
    MLVersion *v = [MLVersion sharedVersion];
    [v setOverrideReleaseString:bld.length ? [NSString stringWithFormat:@"Mumble for %@ %@ (%@)", os, ver, bld] : [NSString stringWithFormat:@"Mumble for %@ %@", os, ver]];
    [v setOverrideOSName:os]; [v setOverrideOSVersion:UIDevice.currentDevice.systemVersion];
    [NSUserDefaults.standardUserDefaults registerDefaults:@{
        @"AudioOutputVolume": @1.0f, @"AudioVADAbove": @0.6f, @"AudioVADBelow": @0.3f, @"AudioVADHoldTime": @0.35f,
        @"AudioVADKind": @"amplitude", @"AudioTransmitMethod": @"vad", @"AudioPreprocessor": @YES, @"AudioMicBoost": @1.0f,
        @"AudioQualityKind": @"balanced", @"AudioSidetone": @NO, @"AudioSidetoneVolume": @0.2f, @"AudioSpeakerPhoneMode": @YES,
        @"AudioOpusLowDelay": @NO, @"AudioBluetoothHFP": @NO, @"NetworkForceTCP": @NO, @"DefaultUserName": @"MumbleUser"
    }];
    return YES;
}
- (UINavigationController *)makeTabNav:(UIViewController *)root title:(NSString *)title icon:(NSString *)ic {
    UINavigationController *nav = [[UINavigationController alloc] initWithRootViewController:root]; nav.navigationBar.prefersLargeTitles = YES;
    nav.tabBarItem = [[UITabBarItem alloc] initWithTitle:title image:[UIImage systemImageNamed:ic] selectedImage:[UIImage systemImageNamed:[ic stringByAppendingString:@".fill"]]];
    return nav;
}
- (void)installUserInterfaceInWindow:(UIWindow *)window {
    _window = window;
    _navigationController = [self makeTabNav:[MUWelcomeScreenPhone new] title:NSLocalizedString(@"Home", nil) icon:@"house"];
    _settingsNavigationController = [self makeTabNav:[MUAppMenuViewController new] title:NSLocalizedString(@"Settings", nil) icon:@"gearshape"];
    _settingsNavigationController.delegate = self;
    _tabBarController = [UITabBarController new]; _tabBarController.delegate = self;
    _tabBarController.viewControllers = @[_navigationController, _settingsNavigationController];
    NSString *dbPath = [NSSearchPathForDirectoriesInDomains(NSLibraryDirectory, NSUserDomainMask, YES).firstObject stringByAppendingPathComponent:@"mumble.sqlite"];
    if ([MUOnboardingViewController shouldPresentForDefaults:NSUserDefaults.standardUserDefaults hasExistingInstallation:[NSFileManager.defaultManager fileExistsAtPath:dbPath]]) {
        __weak MUApplicationDelegate *ws = self;
        MUOnboardingViewController *setup = [[MUOnboardingViewController alloc] initWithCompletion:^{
            MUApplicationDelegate *d = ws; if (!d) return;
            d->_window.rootViewController = d->_tabBarController; d->_onboardingNavigationController = nil; [d reloadPreferences];
            NSURL *pending = d->_pendingMumbleURL; d->_pendingMumbleURL = nil; if (pending) [d openMumbleURL:pending];
        }];
        _onboardingNavigationController = [[UINavigationController alloc] initWithRootViewController:setup];
        _window.rootViewController = _onboardingNavigationController;
    } else _window.rootViewController = _tabBarController;
    [_window makeKeyAndVisible];
    dispatch_async(dispatch_get_global_queue(QOS_CLASS_UTILITY, 0), ^{
        [MUDatabase initializeDatabase];
        dispatch_async(dispatch_get_main_queue(), ^{ if (!self->_publistFetcher) { self->_publistFetcher = [MUPublicServerListFetcher new]; [self->_publistFetcher attemptUpdate]; } });
    });
}
- (void)navigationController:(UINavigationController *)nav willShowViewController:(UIViewController *)vc animated:(BOOL)animated {
    if (nav != _settingsNavigationController) return;
    BOOL isRoot = vc == nav.viewControllers.firstObject;
    if (isRoot) MUApplyRootLargeTitle(vc); else vc.navigationItem.largeTitleDisplayMode = UINavigationItemLargeTitleDisplayModeNever;
#if __IPHONE_OS_VERSION_MAX_ALLOWED >= 270000
    if (@available(iOS 27.0, *)) {
        UIBarMinimization *m = vc.navigationItem.navigationBarMinimization;
        m.minimizationBehavior = isRoot ? UIBarMinimizationBehaviorAutomatic : UIBarMinimizationBehaviorNever;
        vc.navigationItem.navigationBarMinimization = m;
    }
#endif
}
- (void)tabBarController:(UITabBarController *)tb didSelectViewController:(UIViewController *)vc { if (vc == _navigationController) [self reloadPreferences]; }

- (BOOL)openMumbleURL:(NSURL *)url {
    NSURLComponents *c = [NSURLComponents componentsWithURL:url resolvingAgainstBaseURL:NO];
    if (!c || [c.scheme caseInsensitiveCompare:@"mumble"] != NSOrderedSame) return NO;
    NSString *host = MUTrimmedHost(c.host, NO);
    if (!host.length || (c.port && (c.port.integerValue <= 0 || c.port.integerValue > UINT16_MAX))) return NO;
    NSUInteger portVal = c.port ? c.port.unsignedIntegerValue : 64738;
    NSMutableArray<NSString *> *chanPath = [NSMutableArray array];
    for (NSString *seg in [c.percentEncodedPath componentsSeparatedByString:@"/"]) {
        NSString *dec = seg.length ? (seg.stringByRemovingPercentEncoding ?: seg) : nil; if (dec.length) [chanPath addObject:dec];
    }
    NSString *display = nil;
    for (NSURLQueryItem *q in c.queryItems) if ([q.name caseInsensitiveCompare:@"title"] == NSOrderedSame && q.value.length) { display = q.value; break; }
    NSString *user = c.user.length ? c.user : [NSUserDefaults.standardUserDefaults stringForKey:@"DefaultUserName"];
    if (_onboardingNavigationController) { _pendingMumbleURL = url; return YES; }
    MUConnectionController *cc = MUConnectionController.sharedController;
    void (^connect)(void) = ^{
        if (cc.hasActiveSession || cc.hasPendingConnection) [cc disconnectFromServer];
        self->_tabBarController.selectedViewController = self->_navigationController; [self reloadPreferences];
        [cc connectToHostname:host port:portVal withUsername:user andPassword:c.password displayName:display channelPath:chanPath withParentViewController:self->_navigationController.topViewController ?: self->_navigationController];
    };
    if (cc.hasActiveSession || cc.hasPendingConnection) {
        UIViewController *p = _window.rootViewController;
        while (p.presentedViewController && !p.presentedViewController.isBeingDismissed) p = p.presentedViewController;
        if (!p) return NO;
        NSString *label = display.length ? display : (portVal == 64738 ? host : [NSString stringWithFormat:@"%@:%lu", host, (unsigned long)portVal]);
        UIAlertController *a = [UIAlertController alertControllerWithTitle:NSLocalizedString(@"Switch Server?", nil) message:[NSString stringWithFormat:NSLocalizedString(@"Disconnect from the current server and connect to %@?", nil), label] preferredStyle:UIAlertControllerStyleAlert];
        [a addAction:[UIAlertAction actionWithTitle:NSLocalizedString(@"Cancel", nil) style:UIAlertActionStyleCancel handler:nil]];
        [a addAction:[UIAlertAction actionWithTitle:NSLocalizedString(@"Connect", nil) style:UIAlertActionStyleDestructive handler:^(UIAlertAction *x) { connect(); }]];
        UIAlertController *prev = _switchServerAlert; _switchServerAlert = a;
        if (prev && prev == p && prev.presentingViewController) { UIViewController *h = prev.presentingViewController; [prev dismissViewControllerAnimated:NO completion:^{ [h presentViewController:a animated:YES completion:nil]; }]; }
        else [p presentViewController:a animated:YES completion:nil];
        return YES;
    }
    connect(); return YES;
}

- (void)setupAudio {
    NSUserDefaults *d = NSUserDefaults.standardUserDefaults; MLAudioSettings s = {0};
    NSString *m = [d stringForKey:@"AudioTransmitMethod"], *q = [d stringForKey:@"AudioQualityKind"];
    s.transmitType = [m isEqualToString:@"continuous"] ? MLTransmitTypeContinuous : [m isEqualToString:@"ptt"] ? MLTransmitTypeToggle : MLTransmitTypeVAD;
    s.vadKind = [[d stringForKey:@"AudioVADKind"] isEqualToString:@"snr"] ? MLVADKindSignalToNoise : MLVADKindAmplitude;
    s.vadMin = [d floatForKey:@"AudioVADBelow"]; s.vadMax = [d floatForKey:@"AudioVADAbove"];
    s.vadHoldTime = [d objectForKey:@"AudioVADHoldTime"] ? [d floatForKey:@"AudioVADHoldTime"] : 0.35f;
    s.quality = [q isEqualToString:@"low"] ? 24000 : [q isEqualToString:@"high"] ? 96000 : 48000; s.audioPerPacket = [q isEqualToString:@"low"] ? 4 : 2;
    s.volume = [d floatForKey:@"AudioOutputVolume"]; s.micBoost = [d floatForKey:@"AudioMicBoost"];
    s.enablePreprocessor = s.enableEchoCancellation = [d boolForKey:@"AudioPreprocessor"];
    s.enableSideTone = [d boolForKey:@"AudioSidetone"]; s.sidetoneVolume = [d floatForKey:@"AudioSidetoneVolume"];
    s.preferReceiverOverSpeaker = ![d boolForKey:@"AudioSpeakerPhoneMode"];
    s.opusForceCELTMode = [d boolForKey:@"AudioOpusLowDelay"]; s.preferBluetoothHFP = [d boolForKey:@"AudioBluetoothHFP"];
    [MLAudio.sharedAudio updateAudioSettings:&s];
}
- (void)reloadPreferences { [self setupAudio]; [MUConnectionController.sharedController setForceTCP:[NSUserDefaults.standardUserDefaults boolForKey:@"NetworkForceTCP"]]; }
- (void)setAudioTransmitMethod:(NSString *)method {
    NSUInteger idx = [@[@"vad", @"ptt", @"continuous"] indexOfObject:method]; NSUserDefaults *d = NSUserDefaults.standardUserDefaults;
    if (idx == NSNotFound || [[d stringForKey:@"AudioTransmitMethod"] isEqualToString:method]) return;
    [d setObject:method forKey:@"AudioTransmitMethod"]; MLAudio *a = MLAudio.sharedAudio; [a setForceTransmit:NO];
    MLAudioSettings s; [a readAudioSettings:&s];
    s.transmitType = idx == 0 ? MLTransmitTypeVAD : idx == 1 ? MLTransmitTypeToggle : MLTransmitTypeContinuous;
    [a updateAudioSettings:&s]; [NSNotificationCenter.defaultCenter postNotificationName:MUAudioTransmissionModeDidChangeNotification object:self];
}
- (void)requestNotificationAuthorizationIfNeeded {
    NSAssert(NSThread.isMainThread, @"Notification authorization runs on the main thread");
    if (_notificationAuthorizationRequested) return; _notificationAuthorizationRequested = YES;
    UNUserNotificationCenter *nc = UNUserNotificationCenter.currentNotificationCenter;
    [nc getNotificationSettingsWithCompletionHandler:^(UNNotificationSettings *s) {
        if (s.authorizationStatus == UNAuthorizationStatusNotDetermined) [nc requestAuthorizationWithOptions:(UNAuthorizationOptionAlert | UNAuthorizationOptionBadge | UNAuthorizationOptionSound) completionHandler:^(BOOL g, NSError *e) {}];
    }];
}
- (void)credentialStorageFailed:(NSNotification *)n {
    if (_window.rootViewController) [MUNotificationController.sharedController addNotification:NSLocalizedString(@"The credentials could not be saved securely. Please try again.", nil) fromViewController:_window.rootViewController];
}
- (void)connectionStateChanged:(NSNotification *)n {
    if (n.object != MUConnectionController.sharedController) return;
    BOOL active = [(MUConnectionController *)n.object hasActiveSession]; if (active == _connectionActive) return; _connectionActive = active;
    if (active) { [self requestNotificationAuthorizationIfNeeded]; [self reloadPreferences]; [MLAudio.sharedAudio start]; [MLAudio.sharedAudio resumeIfNeeded]; } else [MLAudio.sharedAudio stop];
}
- (void)sceneWillResignActive { if (!_connectionActive) [MLAudio.sharedAudio stop]; }
- (void)sceneDidBecomeActive {
    if (!_didCheckLegacyMigration) { _didCheckLegacyMigration = YES; dispatch_async(dispatch_get_global_queue(QOS_CLASS_UTILITY, 0), ^{ [MUDatabase migrateLegacyCredentials]; }); }
    MLAudio *a = MLAudio.sharedAudio; if (_connectionActive && !a.isRunning) { [self reloadPreferences]; [a start]; } [a resumeIfNeeded];
}
@end
