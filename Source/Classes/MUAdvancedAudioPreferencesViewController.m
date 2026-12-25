#import "MUInterface.h"
#import "MUAdvancedAudioPreferencesViewController.h"
#import "MUApplicationDelegate.h"
#import "MUAudioQualityPreferencesViewController.h"
#import "MUAudioSidetonePreferencesViewController.h"
#import "MLClient.h"
#import <AVFoundation/AVFoundation.h>

static void *MUMicrophoneModeObservation = &MUMicrophoneModeObservation;

@implementation MUAdvancedAudioPreferencesViewController { BOOL _observingMicrophoneModes; NSString *_lastInputFooterText; }
- (id)init { return [super initWithStyle:UITableViewStyleInsetGrouped]; }
- (void)viewWillAppear:(BOOL)animated {
    [super viewWillAppear:animated]; MUConfigureDetailTable(self, NSLocalizedString(@"Advanced Audio", nil));
    NSNotificationCenter *nc = NSNotificationCenter.defaultCenter; [nc removeObserver:self];
    [nc addObserver:self selector:@selector(audioSubsystemRestarted:) name:MLAudioDidRestartNotification object:nil];
    [nc addObserver:self selector:@selector(hardwareEchoCancellationChanged:) name:MLAudioHardwareEchoCancellationDidChangeNotification object:nil];
    for (NSNotificationName n in @[UIApplicationDidBecomeActiveNotification, AVAudioSessionRouteChangeNotification]) [nc addObserver:self selector:@selector(microphoneModeEnvironmentChanged:) name:n object:nil];
    if (!_observingMicrophoneModes) { for (NSString *kp in @[@"preferredMicrophoneMode", @"activeMicrophoneMode"]) [AVCaptureDevice.class addObserver:self forKeyPath:kp options:0 context:MUMicrophoneModeObservation]; _observingMicrophoneModes = YES; }
    [self.tableView reloadData];
}
- (void)viewWillDisappear:(BOOL)animated { [super viewWillDisappear:animated]; [NSNotificationCenter.defaultCenter removeObserver:self]; [self stopObservingMicrophoneModes]; }
- (void)dealloc { [self stopObservingMicrophoneModes]; }
- (void)stopObservingMicrophoneModes {
    if (!_observingMicrophoneModes) return;
    for (NSString *kp in @[@"preferredMicrophoneMode", @"activeMicrophoneMode"]) [AVCaptureDevice.class removeObserver:self forKeyPath:kp context:MUMicrophoneModeObservation];
    _observingMicrophoneModes = NO;
}
- (NSString *)microphoneModeName {
    AVCaptureMicrophoneMode m = MLAudio.sharedAudio.isRunning ? AVCaptureDevice.activeMicrophoneMode : AVCaptureDevice.preferredMicrophoneMode;
    return m == AVCaptureMicrophoneModeVoiceIsolation ? NSLocalizedString(@"Voice Isolation", nil) : m == AVCaptureMicrophoneModeWideSpectrum ? NSLocalizedString(@"Wide Spectrum", nil) : NSLocalizedString(@"Standard", nil);
}
- (void)refreshMicrophoneMode {
    [self refreshAudioInputFooterIfNeeded];
    if (!self.viewIfLoaded.window || ![NSUserDefaults.standardUserDefaults boolForKey:@"AudioPreprocessor"]) return;
    UITableViewCell *c = [self.tableView cellForRowAtIndexPath:[NSIndexPath indexPathForRow:1 inSection:1]]; c.detailTextLabel.text = [self microphoneModeName]; [c setNeedsLayout];
}
- (NSString *)hardwareEchoCancellationStatusText {
    MLAudio *a = MLAudio.sharedAudio;
    if (a.isRunning) return a.isHardwareEchoCancellationActive ? NSLocalizedString(@"Hardware Echo Cancellation: Active", nil) : NSLocalizedString(@"Hardware Echo Cancellation: Inactive (headphones recommended)", nil);
    return a.isHardwareEchoCancellationAvailable ? NSLocalizedString(@"Hardware Echo Cancellation: Available on built-in speaker", nil) : NSLocalizedString(@"Hardware Echo Cancellation: Unavailable on this device (headphones recommended)", nil);
}
- (NSString *)audioInputFooterText {
    NSString *bt = NSLocalizedString(@"Keep Bluetooth Microphone off to use the iPhone microphone with high-definition Bluetooth audio.", nil);
    if ([NSUserDefaults.standardUserDefaults boolForKey:@"AudioPreprocessor"]) return [NSString stringWithFormat:@"%@\n%@", NSLocalizedString(@"Uses iOS voice-call processing for echo cancellation, noise reduction, and microphone level. Turn on Original Sound for fuller audio quality, or choose a microphone mode before connecting.", nil), bt];
    return [NSString stringWithFormat:@"%@\n%@\n%@", [self hardwareEchoCancellationStatusText], NSLocalizedString(@"Captures full-bandwidth audio from the iPhone microphone array without call filtering, using hardware echo cancellation on supported devices. Turn off in noisy environments or if echo occurs.", nil), bt];
}
- (void)refreshAudioInputFooterIfNeeded {
    if (!self.viewIfLoaded.window) return;
    NSString *u = [self audioInputFooterText];
    if (![_lastInputFooterText isEqualToString:u]) { _lastInputFooterText = u; [self.tableView reloadSections:[NSIndexSet indexSetWithIndex:1] withRowAnimation:UITableViewRowAnimationNone]; }
}
- (void)hardwareEchoCancellationChanged:(NSNotification *)n { dispatch_async(dispatch_get_main_queue(), ^{ [self refreshAudioInputFooterIfNeeded]; }); }
- (void)microphoneModeEnvironmentChanged:(NSNotification *)n { dispatch_async(dispatch_get_main_queue(), ^{ [self refreshMicrophoneMode]; }); }
- (void)audioSubsystemRestarted:(NSNotification *)n { [self refreshMicrophoneMode]; }
- (void)observeValueForKeyPath:(NSString *)kp ofObject:(id)obj change:(NSDictionary *)chg context:(void *)ctx {
    if (ctx != MUMicrophoneModeObservation) { [super observeValueForKeyPath:kp ofObject:obj change:chg context:ctx]; return; }
    __weak MUAdvancedAudioPreferencesViewController *ws = self; dispatch_async(dispatch_get_main_queue(), ^{ [ws refreshMicrophoneMode]; });
}
- (NSInteger)numberOfSectionsInTableView:(UITableView *)tv { return 4; }
- (NSInteger)tableView:(UITableView *)tv numberOfRowsInSection:(NSInteger)s { static const NSInteger k[] = {1, 3, 2, 1}; return (s >= 0 && s < 4) ? k[s] : 0; }
- (UITableViewCell *)tableView:(UITableView *)tv cellForRowAtIndexPath:(NSIndexPath *)ip {
    UITableViewCell *cell = MUDequeueStandardCell(tv, @"MUAdvancedAudioPreferencesCell", UITableViewCellStyleValue1);
    cell.detailTextLabel.textColor = UIColor.secondaryLabelColor; cell.selectionStyle = UITableViewCellSelectionStyleNone;
    NSUserDefaults *d = NSUserDefaults.standardUserDefaults;
    void (^nav)(NSString *, NSString *) = ^(NSString *t, NSString *dt) { cell.textLabel.text = t; cell.detailTextLabel.text = dt; cell.accessoryType = UITableViewCellAccessoryDisclosureIndicator; cell.selectionStyle = UITableViewCellSelectionStyleDefault; };
    if (ip.section == 0) { NSString *q = [d stringForKey:@"AudioQualityKind"]; nav(NSLocalizedString(@"Quality", nil), [q isEqualToString:@"low"] ? NSLocalizedString(@"Low", nil) : [q isEqualToString:@"high"] ? NSLocalizedString(@"High", nil) : NSLocalizedString(@"Balanced", nil)); }
    else if (ip.section == 1 && ip.row == 0) { cell.textLabel.text = NSLocalizedString(@"Original Sound", nil); cell.accessoryView = MUMakeSwitchAccessory(![d boolForKey:@"AudioPreprocessor"], self, @selector(originalSoundChanged:)); }
    else if (ip.section == 1 && ip.row == 1) {
        if ([d boolForKey:@"AudioPreprocessor"]) nav(NSLocalizedString(@"Microphone Mode", nil), [self microphoneModeName]);
        else {
            cell.textLabel.text = NSLocalizedString(@"Mic Boost", nil);
            UISlider *s = [[UISlider alloc] initWithFrame:CGRectMake(0, 0, 150, 31)]; s.minimumValue = 0; s.maximumValue = 2;
            float b = [d floatForKey:@"AudioMicBoost"]; s.value = b; s.minimumTrackTintColor = b > 1.0f ? UIColor.systemRedColor : UIColor.systemGreenColor;
            [s addTarget:self action:@selector(micBoostChanged:) forControlEvents:UIControlEventValueChanged]; cell.accessoryView = s;
        }
    } else if (ip.section == 1) { cell.textLabel.text = NSLocalizedString(@"Bluetooth Microphone", nil); cell.accessoryView = MUMakeSwitchAccessory([d boolForKey:@"AudioBluetoothHFP"], self, @selector(bluetoothMicrophoneChanged:)); }
    else if (ip.section == 2 && ip.row == 0) nav(NSLocalizedString(@"Sidetone", nil), [d boolForKey:@"AudioSidetone"] ? NSLocalizedString(@"On", nil) : NSLocalizedString(@"Off", nil));
    else if (ip.section == 2) { cell.textLabel.text = NSLocalizedString(@"Speakerphone Mode", nil); cell.accessoryView = MUMakeSwitchAccessory([d boolForKey:@"AudioSpeakerPhoneMode"], self, @selector(speakerPhoneModeChanged:)); }
    else if (ip.section == 3) { cell.textLabel.text = NSLocalizedString(@"Low-Delay Encoding", nil); cell.accessoryView = MUMakeSwitchAccessory([d boolForKey:@"AudioOpusLowDelay"], self, @selector(opusCodecForceCELTModeChanged:)); }
    return cell;
}
- (NSString *)tableView:(UITableView *)tv titleForHeaderInSection:(NSInteger)s {
    NSArray *h = @[NSLocalizedString(@"Transmission Quality", nil), NSLocalizedString(@"Audio Input", nil), NSLocalizedString(@"Audio Output", nil), NSLocalizedString(@"Opus Codec", nil)];
    return (s >= 0 && s < (NSInteger)h.count) ? h[s] : nil;
}
- (NSString *)tableView:(UITableView *)tv titleForFooterInSection:(NSInteger)s { return s == 1 ? (_lastInputFooterText = [self audioInputFooterText]) : s == 3 ? NSLocalizedString(@"Leave off for speech. Low-delay encoding trades voice optimization for a shorter codec delay.", nil) : nil; }
- (void)tableView:(UITableView *)tv didSelectRowAtIndexPath:(NSIndexPath *)ip {
    if (ip.section == 0 && ip.row == 0) [self.navigationController pushViewController:[MUAudioQualityPreferencesViewController new] animated:YES];
    else if (ip.section == 1 && ip.row == 1 && [NSUserDefaults.standardUserDefaults boolForKey:@"AudioPreprocessor"]) { [tv deselectRowAtIndexPath:ip animated:YES]; [AVCaptureDevice showSystemUserInterface:AVCaptureSystemUserInterfaceMicrophoneModes]; }
    else if (ip.section == 2 && ip.row == 0) [self.navigationController pushViewController:[MUAudioSidetonePreferencesViewController new] animated:YES];
}
- (void)saveBool:(BOOL)v forKey:(NSString *)k { [NSUserDefaults.standardUserDefaults setBool:v forKey:k]; [(MUApplicationDelegate *)UIApplication.sharedApplication.delegate reloadPreferences]; }
- (void)originalSoundChanged:(UISwitch *)s { [self saveBool:!s.on forKey:@"AudioPreprocessor"]; [self.tableView reloadSections:[NSIndexSet indexSetWithIndex:1] withRowAnimation:UITableViewRowAnimationNone]; }
- (void)bluetoothMicrophoneChanged:(UISwitch *)s { [self saveBool:s.on forKey:@"AudioBluetoothHFP"]; }
- (void)speakerPhoneModeChanged:(UISwitch *)s { [self saveBool:s.on forKey:@"AudioSpeakerPhoneMode"]; }
- (void)opusCodecForceCELTModeChanged:(UISwitch *)s { [self saveBool:s.on forKey:@"AudioOpusLowDelay"]; }
- (void)micBoostChanged:(UISlider *)s { [NSUserDefaults.standardUserDefaults setFloat:s.value forKey:@"AudioMicBoost"]; s.minimumTrackTintColor = s.value > 1.0f ? UIColor.systemRedColor : UIColor.systemGreenColor; [(MUApplicationDelegate *)UIApplication.sharedApplication.delegate reloadPreferences]; }
@end
