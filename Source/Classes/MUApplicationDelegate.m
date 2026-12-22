// Copyright 2009-2010 The 'Mumble for iOS' Developers. All rights reserved.
// Use of this source code is governed by a BSD-style
// license that can be found in the LICENSE file.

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
#import "MUAudioQuality.h"
#import <UserNotifications/UserNotifications.h>

static NSInteger MUApplicationBadgeCount = 0;
NSNotificationName const MUAudioTransmissionModeDidChangeNotification = @"MUAudioTransmissionModeDidChangeNotification";

@interface MUApplicationDelegate () <UIApplicationDelegate, UITabBarControllerDelegate, UINavigationControllerDelegate> {
    UIWindow                  *_window;
    UINavigationController    *_navigationController;
    UINavigationController    *_settingsNavigationController;
    UITabBarController        *_tabBarController;
    MUPublicServerListFetcher *_publistFetcher;
    BOOL                      _connectionActive;
    BOOL                      _notificationAuthorizationRequested;
    UINavigationController    *_onboardingNavigationController;
    NSURL                     *_pendingMumbleURL;
    __weak UIAlertController  *_switchServerAlert;
}
- (void) setupAudio;
@end

@implementation MUApplicationDelegate

+ (void) setApplicationBadgeCount:(NSInteger)count {
    if (count < 0) {
        count = 0;
    }
    MUApplicationBadgeCount = count;
    [[UNUserNotificationCenter currentNotificationCenter] setBadgeCount:count withCompletionHandler:nil];
}

+ (void) incrementApplicationBadgeCount {
    [self setApplicationBadgeCount:MUApplicationBadgeCount + 1];
}

- (BOOL) application:(UIApplication *)application didFinishLaunchingWithOptions:(NSDictionary *)launchOptions {
    (void)application;
    (void)launchOptions;
    [NSNotificationCenter.defaultCenter addObserver:self selector:@selector(connectionStateChanged:) name:MUConnectionStateDidChangeNotification object:nil];
    [NSNotificationCenter.defaultCenter addObserver:self selector:@selector(credentialStorageFailed:) name:MUCredentialStorageDidFailNotification object:nil];
    
    [MUNotificationController sharedController];
    [MUConnectionController sharedController];
    
    // Set libmumble release, platform name and OS version
    NSString *shortVersion = [[NSBundle mainBundle] objectForInfoDictionaryKey:@"CFBundleShortVersionString"];
    NSString *buildVersion = [[NSBundle mainBundle] objectForInfoDictionaryKey:@"CFBundleVersion"];
    NSString *osName = UIDevice.currentDevice.userInterfaceIdiom == UIUserInterfaceIdiomPad ? @"iPadOS" : @"iOS";
    NSString *osVersion = UIDevice.currentDevice.systemVersion;
    NSString *releaseString = buildVersion.length
        ? [NSString stringWithFormat:@"Mumble for %@ %@ (%@)", osName, shortVersion, buildVersion]
        : [NSString stringWithFormat:@"Mumble for %@ %@", osName, shortVersion];
    MLVersion *version = [MLVersion sharedVersion];
    [version setOverrideReleaseString:releaseString];
    [version setOverrideOSName:osName];
    [version setOverrideOSVersion:osVersion];
    
    // Enable Opus unconditionally

    // Register default settings
    [[NSUserDefaults standardUserDefaults] registerDefaults:[NSDictionary dictionaryWithObjectsAndKeys:
                                                                // Audio
                                                                [NSNumber numberWithFloat:1.0f],   @"AudioOutputVolume",
                                                                [NSNumber numberWithFloat:0.6f],   @"AudioVADAbove",
                                                                [NSNumber numberWithFloat:0.3f],   @"AudioVADBelow",
                                                                [NSNumber numberWithFloat:0.35f],  @"AudioVADHoldTime",
                                                                @"amplitude",                      @"AudioVADKind",
                                                                @"vad",                            @"AudioTransmitMethod",
                                                                [NSNumber numberWithBool:YES],     @"AudioPreprocessor",
                                                                [NSNumber numberWithFloat:1.0f],   @"AudioMicBoost",
                                                                @"balanced",                       @"AudioQualityKind",
                                                                @48000,                            @"AudioQualityCustomBitrate",
                                                                @2,                                @"AudioQualityCustomAudioPerPacket",
                                                                [NSNumber numberWithBool:NO],      @"AudioSidetone",
                                                                [NSNumber numberWithFloat:0.2f],   @"AudioSidetoneVolume",
                                                                [NSNumber numberWithBool:YES],     @"AudioSpeakerPhoneMode",
                                                                [NSNumber numberWithBool:NO],      @"AudioOpusLowDelay",
                                                                [NSNumber numberWithBool:NO],      @"AudioBluetoothHFP",
                                                                [NSNumber numberWithBool:YES],     @"AudioMixing",
                                                                [NSNumber numberWithBool:NO],      @"AudioAutoDucking",
                                                                @"medium",                         @"AudioDuckingIntensity",
                                                                // Network
                                                                [NSNumber numberWithBool:NO],      @"NetworkForceTCP",
                                                                @"MumbleUser",                     @"DefaultUserName",
                                                        nil]];

    
    
    return YES;
}
    
- (void) installUserInterfaceInWindow:(UIWindow *)window {
    _window = window;

    UIViewController *welcomeScreen = [MUWelcomeScreenPhone new];
    _navigationController = [[UINavigationController alloc] initWithRootViewController:welcomeScreen];
    _navigationController.navigationBar.prefersLargeTitles = YES;
    _navigationController.tabBarItem = [[UITabBarItem alloc] initWithTitle:NSLocalizedString(@"Home", nil)
        image:[UIImage systemImageNamed:@"house"] selectedImage:[UIImage systemImageNamed:@"house.fill"]];

    _settingsNavigationController = [[UINavigationController alloc] initWithRootViewController:[MUAppMenuViewController new]];
    _settingsNavigationController.delegate = self;
    _settingsNavigationController.navigationBar.prefersLargeTitles = YES;
    _settingsNavigationController.tabBarItem = [[UITabBarItem alloc] initWithTitle:NSLocalizedString(@"Settings", nil)
        image:[UIImage systemImageNamed:@"gearshape"] selectedImage:[UIImage systemImageNamed:@"gearshape.fill"]];

    _tabBarController = [UITabBarController new];
    _tabBarController.delegate = self;
    _tabBarController.viewControllers = @[_navigationController, _settingsNavigationController];
    NSString *databasePath = [NSSearchPathForDirectoriesInDomains(NSLibraryDirectory, NSUserDomainMask, YES).firstObject stringByAppendingPathComponent:@"mumble.sqlite"];
    BOOL needsSetup = [MUOnboardingViewController shouldPresentForDefaults:NSUserDefaults.standardUserDefaults hasExistingInstallation:[NSFileManager.defaultManager fileExistsAtPath:databasePath]];
    if (needsSetup) {
        __weak MUApplicationDelegate *weakSelf = self;
        MUOnboardingViewController *setup = [[MUOnboardingViewController alloc] initWithCompletion:^{
            MUApplicationDelegate *delegate = weakSelf;
            if (!delegate) return;
            delegate->_window.rootViewController = delegate->_tabBarController;
            delegate->_onboardingNavigationController = nil;
            [delegate reloadPreferences];
            NSURL *pendingURL = delegate->_pendingMumbleURL;
            delegate->_pendingMumbleURL = nil;
            if (pendingURL) [delegate openMumbleURL:pendingURL];
        }];
        _onboardingNavigationController = [[UINavigationController alloc] initWithRootViewController:setup];
        _window.rootViewController = _onboardingNavigationController;
    } else {
        _window.rootViewController = _tabBarController;
    }
    [_window makeKeyAndVisible];

    // Database, badge and the public-server refresh are not needed to draw
    // the first screen. Doing them here keeps them off the launch path.
    dispatch_async(dispatch_get_global_queue(QOS_CLASS_UTILITY, 0), ^{
        [MUDatabase initializeDatabase];
        dispatch_async(dispatch_get_main_queue(), ^{
            if (self->_publistFetcher == nil) {
                self->_publistFetcher = [[MUPublicServerListFetcher alloc] init];
                [self->_publistFetcher attemptUpdate];
            }
        });
    });
}

- (void)navigationController:(UINavigationController *)navigationController willShowViewController:(UIViewController *)viewController animated:(BOOL)animated {
    if (navigationController != _settingsNavigationController) return;
    BOOL isRoot = viewController == navigationController.viewControllers.firstObject;
    if (isRoot) MUApplyRootLargeTitle(viewController);
    else viewController.navigationItem.largeTitleDisplayMode = UINavigationItemLargeTitleDisplayModeNever;
#if __IPHONE_OS_VERSION_MAX_ALLOWED >= 270000
    if (@available(iOS 27.0, *)) {
        UIBarMinimization *minimization = viewController.navigationItem.navigationBarMinimization;
        minimization.minimizationBehavior = isRoot ? UIBarMinimizationBehaviorAutomatic : UIBarMinimizationBehaviorNever;
        viewController.navigationItem.navigationBarMinimization = minimization;
    }
#endif
}

- (void)tabBarController:(UITabBarController *)tabBarController didSelectViewController:(UIViewController *)viewController {
    // A tab switch can leave a settings detail page whose root is already offscreen.
    if (viewController == _navigationController) [self reloadPreferences];
}

- (BOOL) openMumbleURL:(NSURL *)url {
    NSURLComponents *components = [NSURLComponents componentsWithURL:url resolvingAgainstBaseURL:NO];
    if (!components || [components.scheme caseInsensitiveCompare:@"mumble"] != NSOrderedSame) {
        return NO;
    }
    NSString *hostname = [components.host stringByTrimmingCharactersInSet:NSCharacterSet.whitespaceAndNewlineCharacterSet];
    if ([hostname hasPrefix:@"["] && [hostname hasSuffix:@"]"] && hostname.length > 2) {
        hostname = [hostname substringWithRange:NSMakeRange(1, hostname.length - 2)];
    }
    if (!hostname.length) {
        return NO;
    }
    NSNumber *port = components.port;
    if (port && (port.integerValue <= 0 || port.integerValue > UINT16_MAX)) {
        return NO;
    }
    NSUInteger portValue = port ? port.unsignedIntegerValue : 64738;
    NSMutableArray<NSString *> *channelPath = [NSMutableArray array];
    for (NSString *rawSegment in [components.percentEncodedPath componentsSeparatedByString:@"/"]) {
        if (!rawSegment.length) continue;
        NSString *decoded = rawSegment.stringByRemovingPercentEncoding ?: rawSegment;
        if (decoded.length) [channelPath addObject:decoded];
    }
    NSString *displayName = nil;
    for (NSURLQueryItem *item in components.queryItems) {
        if ([item.name caseInsensitiveCompare:@"title"] == NSOrderedSame && item.value.length) {
            displayName = item.value;
            break;
        }
    }
    NSString *username = components.user.length ? components.user : [NSUserDefaults.standardUserDefaults stringForKey:@"DefaultUserName"];
    NSString *password = components.password;
    if (_onboardingNavigationController) {
        _pendingMumbleURL = url;
        return YES;
    }
    MUConnectionController *connController = [MUConnectionController sharedController];
    void (^connect)(void) = ^{
        if (connController.hasActiveSession || connController.hasPendingConnection) {
            [connController disconnectFromServer];
        }
        self->_tabBarController.selectedViewController = self->_navigationController;
        [self reloadPreferences];
        UIViewController *parent = self->_navigationController.topViewController ?: self->_navigationController;
        [connController connectToHostname:hostname
                                     port:portValue
                             withUsername:username
                              andPassword:password
                              displayName:displayName
                              channelPath:channelPath
                 withParentViewController:parent];
    };
    if (connController.hasActiveSession || connController.hasPendingConnection) {
        UIViewController *presenter = _window.rootViewController;
        while (presenter.presentedViewController && !presenter.presentedViewController.isBeingDismissed) {
            presenter = presenter.presentedViewController;
        }
        if (!presenter) return NO;
        NSString *targetLabel = displayName.length ? displayName : (portValue == 64738 ? hostname : [NSString stringWithFormat:@"%@:%lu", hostname, (unsigned long)portValue]);
        UIAlertController *alert = [UIAlertController alertControllerWithTitle:NSLocalizedString(@"Switch Server?", nil)
                                                                       message:[NSString stringWithFormat:NSLocalizedString(@"Disconnect from the current server and connect to %@?", nil), targetLabel]
                                                                preferredStyle:UIAlertControllerStyleAlert];
        [alert addAction:[UIAlertAction actionWithTitle:NSLocalizedString(@"Cancel", nil) style:UIAlertActionStyleCancel handler:nil]];
        [alert addAction:[UIAlertAction actionWithTitle:NSLocalizedString(@"Connect", nil) style:UIAlertActionStyleDestructive handler:^(UIAlertAction *action) {
            connect();
        }]];
        UIAlertController *existingSwitchAlert = _switchServerAlert;
        _switchServerAlert = alert;
        if (existingSwitchAlert && existingSwitchAlert == presenter && existingSwitchAlert.presentingViewController) {
            UIViewController *host = existingSwitchAlert.presentingViewController;
            [existingSwitchAlert dismissViewControllerAnimated:NO completion:^{
                [host presentViewController:alert animated:YES completion:nil];
            }];
        } else {
            [presenter presentViewController:alert animated:YES completion:nil];
        }
        return YES;
    }
    connect();
    return YES;
}

- (void) setupAudio {
    // Set up a good set of default audio settings.
    NSUserDefaults *defaults = [NSUserDefaults standardUserDefaults];
    MLAudioSettings settings = {0};

    if ([[defaults stringForKey:@"AudioTransmitMethod"] isEqualToString:@"vad"])
        settings.transmitType = MLTransmitTypeVAD;
    else if ([[defaults stringForKey:@"AudioTransmitMethod"] isEqualToString:@"continuous"])
        settings.transmitType = MLTransmitTypeContinuous;
    else if ([[defaults stringForKey:@"AudioTransmitMethod"] isEqualToString:@"ptt"])
        settings.transmitType = MLTransmitTypeToggle;
    else
        settings.transmitType = MLTransmitTypeVAD;
    
    settings.vadKind = MLVADKindAmplitude;
    if ([[defaults stringForKey:@"AudioVADKind"] isEqualToString:@"snr"]) {
        settings.vadKind = MLVADKindSignalToNoise;
    } else if ([[defaults stringForKey:@"AudioVADKind"] isEqualToString:@"amplitude"]) {
        settings.vadKind = MLVADKindAmplitude;
    }
    
    settings.vadMin = [defaults floatForKey:@"AudioVADBelow"];
    settings.vadMax = [defaults floatForKey:@"AudioVADAbove"];
    settings.vadHoldTime = [defaults objectForKey:@"AudioVADHoldTime"] ? [defaults floatForKey:@"AudioVADHoldTime"] : 0.35f;
    
    MUAudioQuality quality = MUQualityForKind(MUSelectedQualityKind());
    settings.quality = quality.bitrate;
    settings.audioPerPacket = quality.frames;
    
    settings.volume = [defaults floatForKey:@"AudioOutputVolume"];
    settings.micBoost = [defaults floatForKey:@"AudioMicBoost"];
    settings.enablePreprocessor = [defaults boolForKey:@"AudioPreprocessor"];
    settings.enableEchoCancellation = settings.enablePreprocessor;

    settings.enableSideTone = [defaults boolForKey:@"AudioSidetone"];
    settings.sidetoneVolume = [defaults floatForKey:@"AudioSidetoneVolume"];
    
    if ([defaults boolForKey:@"AudioSpeakerPhoneMode"]) {
        settings.preferReceiverOverSpeaker = NO;
    } else {
        settings.preferReceiverOverSpeaker = YES;
    }
    
    settings.opusForceCELTMode = [defaults boolForKey:@"AudioOpusLowDelay"];
    settings.preferBluetoothHFP = [defaults boolForKey:@"AudioBluetoothHFP"];
    id mixingValue = [defaults objectForKey:@"AudioMixing"];
    BOOL mixWithOthers = mixingValue ? [defaults boolForKey:@"AudioMixing"] : YES;
    settings.mixingPolicy = mixWithOthers ? MLAudioMixingPolicyEnabled : MLAudioMixingPolicyDisabled;
    if ([defaults boolForKey:@"AudioAutoDucking"]) {
        NSString *intensity = [defaults stringForKey:@"AudioDuckingIntensity"];
        if ([intensity isEqualToString:@"low"]) {
            settings.voiceDuckingPolicy = MLAudioVoiceDuckingPolicyLow;
        } else if ([intensity isEqualToString:@"high"]) {
            settings.voiceDuckingPolicy = MLAudioVoiceDuckingPolicyHigh;
        } else {
            settings.voiceDuckingPolicy = MLAudioVoiceDuckingPolicyMedium;
        }
    } else {
        settings.voiceDuckingPolicy = MLAudioVoiceDuckingPolicyOff;
    }
    
    MLAudio *audio = [MLAudio sharedAudio];
    [audio updateAudioSettings:&settings];

}

// Reload application preferences...
- (void) reloadPreferences {
    [self setupAudio];
    [[MUConnectionController sharedController] setForceTCP:[NSUserDefaults.standardUserDefaults boolForKey:@"NetworkForceTCP"]];
}

- (void)setAudioTransmitMethod:(NSString *)method {
    NSArray<NSString *> *methods = @[@"vad", @"ptt", @"continuous"];
    NSUInteger index = [methods indexOfObject:method];
    if (index == NSNotFound) return;
    NSUserDefaults *defaults = NSUserDefaults.standardUserDefaults;
    if ([[defaults stringForKey:@"AudioTransmitMethod"] isEqualToString:method]) return;
    [defaults setObject:method forKey:@"AudioTransmitMethod"];
    MLAudio *audio = MLAudio.sharedAudio;
    [audio setForceTransmit:NO];
    MLAudioSettings settings;
    [audio readAudioSettings:&settings];
    settings.transmitType = index == 0 ? MLTransmitTypeVAD : index == 1 ? MLTransmitTypeToggle : MLTransmitTypeContinuous;
    // Transmission is evaluated for every audio packet; switching it does not
    // require rebuilding the microphone or interrupting server playback.
    [audio updateAudioSettings:&settings];
    [NSNotificationCenter.defaultCenter postNotificationName:MUAudioTransmissionModeDidChangeNotification object:self];
}


- (void)requestNotificationAuthorizationIfNeeded {
    NSAssert(NSThread.isMainThread, @"Notification authorization runs on the main thread");
    if (_notificationAuthorizationRequested) return;
    _notificationAuthorizationRequested = YES;
    UNUserNotificationCenter *center = [UNUserNotificationCenter currentNotificationCenter];
    [center getNotificationSettingsWithCompletionHandler:^(UNNotificationSettings *settings) {
        if (settings.authorizationStatus == UNAuthorizationStatusNotDetermined) {
            [center requestAuthorizationWithOptions:(UNAuthorizationOptionAlert | UNAuthorizationOptionBadge | UNAuthorizationOptionSound) completionHandler:^(BOOL granted, NSError *error) {
                (void)granted;
                (void)error;
            }];
        }
    }];
}

- (void)credentialStorageFailed:(NSNotification *)notification {
    if(_window.rootViewController)[MUNotificationController.sharedController addNotification:NSLocalizedString(@"The credentials could not be saved securely. Please try again.", nil) fromViewController:_window.rootViewController];
}

- (void)connectionStateChanged:(NSNotification *)notification {
    if (notification.object != MUConnectionController.sharedController) return;
    BOOL active=[(MUConnectionController *)notification.object hasActiveSession];
    if(active==_connectionActive)return;
    _connectionActive=active;
    if(active){[self requestNotificationAuthorizationIfNeeded];[self reloadPreferences];[MLAudio.sharedAudio start];[MLAudio.sharedAudio resumeIfNeeded];}
    else [MLAudio.sharedAudio stop];
}

- (void) sceneWillResignActive {
    // If we have any active connections, don't stop MLAudio. This is
    // for 'clicking-the-home-button' invocations of this method.
    //
    // In case we've been backgrounded by a phone call, MLAudio will
    // already have shut itself down.
    if (!_connectionActive) {
        NSLog(@"MumbleApplicationDelegate: Not connected to a server. Stopping MLAudio.");
        [[MLAudio sharedAudio] stop];
        
    }
}

- (void) sceneDidBecomeActive {
    dispatch_async(dispatch_get_global_queue(QOS_CLASS_UTILITY,0),^{[MUDatabase migrateLegacyCredentials];});
    // It is possible that we will become active after a phone call has ended.
    // In the case of phone calls, MLAudio will automatically stop itself, to
    // allow the phone call to go through. However, once we're back inside the
    // application, we have to start ourselves again.
    //
    // For regular backgrounding, we usually don't turn off the audio system, and
    // we won't have to start it again. Don't start it just because the app
    // became active; that pulls up the microphone before the user connects.
    if (_connectionActive) {
        MLAudio *audio = MLAudio.sharedAudio;
        if (!audio.isRunning) {
            NSLog(@"MumbleApplicationDelegate: MLAudio not running. Starting it.");
            [self reloadPreferences];
            [audio start];
        }
        // Engine.isRunning does not prove the microphone tap is delivering PCM.
        [audio resumeIfNeeded];
        
    } else {
        // A visible calibration meter also owns a foreground capture preview.
        [MLAudio.sharedAudio resumeIfNeeded];
    }
}

@end
