#import "MUInterface.h"
// Copyright 2009-2011 The 'Mumble for iOS' Developers. All rights reserved.
// Use of this source code is governed by a BSD-style
// license that can be found in the LICENSE file.

#import "MUAdvancedAudioPreferencesViewController.h"
#import "MUApplicationDelegate.h"
#import "MUAudioQualityPreferencesViewController.h"
#import "MUAudioQuality.h"
#import "MUAudioSidetonePreferencesViewController.h"

#import "MLClient.h"
#import <AVFoundation/AVFoundation.h>

static UISwitch *MUAudioSwitch(void) {
    UISwitch *control = [[UISwitch alloc] initWithFrame:CGRectMake(0, 0, 51, 31)];
    return control;
}

static UISlider *MUAudioSlider(void) {
    return [[UISlider alloc] initWithFrame:CGRectMake(0, 0, 150, 31)];
}

static void *MUMicrophoneModeObservation = &MUMicrophoneModeObservation;

@interface MUAdvancedAudioPreferencesViewController () {
    BOOL _observingMicrophoneModes;
    NSString *_lastInputFooterText;
    NSInteger _coexistenceRowCount;
    NSString *_lastCoexistenceFooterText;
}
@end

@implementation MUAdvancedAudioPreferencesViewController

- (id) init {
    self = [super initWithStyle:UITableViewStyleInsetGrouped];
    if (self) {
        _coexistenceRowCount = [self coexistenceRowCount];
        _lastCoexistenceFooterText = [self audioCoexistenceFooterText];
    }
    return self;
}

- (void) viewWillAppear:(BOOL)animated {
    [super viewWillAppear:animated];
    MUConfigureTable(self.tableView);
    self.navigationItem.largeTitleDisplayMode = UINavigationItemLargeTitleDisplayModeNever;

    self.title = NSLocalizedString(@"Advanced Audio", nil);
    
    self.tableView.backgroundView = nil;
    
    {
        self.tableView.separatorStyle = UITableViewCellSeparatorStyleSingleLine;
    }

    self.tableView.scrollEnabled = YES;

    NSNotificationCenter *center = [NSNotificationCenter defaultCenter];
    [center removeObserver:self name:MLAudioDidRestartNotification object:nil];
    [center removeObserver:self name:MLAudioHardwareEchoCancellationDidChangeNotification object:nil];
    [center removeObserver:self name:UIApplicationDidBecomeActiveNotification object:nil];
    [center removeObserver:self name:AVAudioSessionRouteChangeNotification object:nil];
    [center addObserver:self selector:@selector(audioSubsystemRestarted:) name:MLAudioDidRestartNotification object:nil];
    [center addObserver:self selector:@selector(hardwareEchoCancellationChanged:) name:MLAudioHardwareEchoCancellationDidChangeNotification object:nil];
    [center addObserver:self selector:@selector(microphoneModeEnvironmentChanged:) name:UIApplicationDidBecomeActiveNotification object:nil];
    [center addObserver:self selector:@selector(microphoneModeEnvironmentChanged:) name:AVAudioSessionRouteChangeNotification object:nil];
    if (!_observingMicrophoneModes) {
        [AVCaptureDevice.class addObserver:self forKeyPath:@"preferredMicrophoneMode" options:0 context:MUMicrophoneModeObservation];
        [AVCaptureDevice.class addObserver:self forKeyPath:@"activeMicrophoneMode" options:0 context:MUMicrophoneModeObservation];
        _observingMicrophoneModes = YES;
    }
    
    _coexistenceRowCount = [self coexistenceRowCount];
    _lastCoexistenceFooterText = [self audioCoexistenceFooterText];
    [self.tableView reloadData];
}

- (void) viewWillDisappear:(BOOL)animated {
    [super viewWillDisappear:animated];
    NSNotificationCenter *center = [NSNotificationCenter defaultCenter];
    [center removeObserver:self name:MLAudioDidRestartNotification object:nil];
    [center removeObserver:self name:MLAudioHardwareEchoCancellationDidChangeNotification object:nil];
    [center removeObserver:self name:UIApplicationDidBecomeActiveNotification object:nil];
    [center removeObserver:self name:AVAudioSessionRouteChangeNotification object:nil];
    [self stopObservingMicrophoneModes];
}

- (void)dealloc { [self stopObservingMicrophoneModes]; }

- (void)stopObservingMicrophoneModes {
    if (!_observingMicrophoneModes) return;
    [AVCaptureDevice.class removeObserver:self forKeyPath:@"preferredMicrophoneMode" context:MUMicrophoneModeObservation];
    [AVCaptureDevice.class removeObserver:self forKeyPath:@"activeMicrophoneMode" context:MUMicrophoneModeObservation];
    _observingMicrophoneModes = NO;
}

- (NSString *)microphoneModeName {
    AVCaptureMicrophoneMode mode = [[MLAudio sharedAudio] isRunning] ? AVCaptureDevice.activeMicrophoneMode : AVCaptureDevice.preferredMicrophoneMode;
    switch (mode) {
        case AVCaptureMicrophoneModeVoiceIsolation: return NSLocalizedString(@"Voice Isolation", nil);
        case AVCaptureMicrophoneModeWideSpectrum: return NSLocalizedString(@"Wide Spectrum", nil);
        default: return NSLocalizedString(@"Standard", nil);
    }
}

- (void)refreshMicrophoneMode {
    [self refreshAudioInputFooterIfNeeded];
    [self refreshCoexistenceSectionAnimated:NO];
    if (!self.viewIfLoaded.window || ![NSUserDefaults.standardUserDefaults boolForKey:@"AudioPreprocessor"]) return;
    UITableViewCell *cell = [self.tableView cellForRowAtIndexPath:[NSIndexPath indexPathForRow:1 inSection:1]];
    cell.detailTextLabel.text = [self microphoneModeName];
    [cell setNeedsLayout];
}

- (NSString *)hardwareEchoCancellationStatusText {
    MLAudio *audio = [MLAudio sharedAudio];
    if ([audio isRunning]) {
        return [audio isHardwareEchoCancellationActive]
            ? NSLocalizedString(@"Hardware Echo Cancellation: Active", nil)
            : NSLocalizedString(@"Hardware Echo Cancellation: Inactive (headphones recommended)", nil);
    }
    return [audio isHardwareEchoCancellationAvailable]
        ? NSLocalizedString(@"Hardware Echo Cancellation: Available on built-in speaker", nil)
        : NSLocalizedString(@"Hardware Echo Cancellation: Unavailable on this device (headphones recommended)", nil);
}

- (NSString *)audioInputFooterText {
    NSString *btHint = NSLocalizedString(@"Keep Bluetooth Microphone off to use the iPhone microphone with high-definition Bluetooth audio.", nil);
    if ([[NSUserDefaults standardUserDefaults] boolForKey:@"AudioPreprocessor"]) {
        return [NSString stringWithFormat:@"%@\n%@",
                NSLocalizedString(@"Uses iOS voice-call processing for echo cancellation, noise reduction, and microphone level. Turn on Original Sound for fuller audio quality, or choose a microphone mode before connecting.", nil),
                btHint];
    }
    return [NSString stringWithFormat:@"%@\n%@\n%@",
            [self hardwareEchoCancellationStatusText],
            NSLocalizedString(@"Captures full-bandwidth audio from the iPhone microphone array without call filtering, using hardware echo cancellation on supported devices. Turn off in noisy environments or if echo occurs.", nil),
            btHint];
}

- (void)refreshAudioInputFooterIfNeeded {
    if (!self.viewIfLoaded.window) return;
    NSString *updated = [self audioInputFooterText];
    if (![_lastInputFooterText isEqualToString:updated]) {
        _lastInputFooterText = updated;
        [self.tableView reloadSections:[NSIndexSet indexSetWithIndex:1] withRowAnimation:UITableViewRowAnimationNone];
    }
}

- (void)hardwareEchoCancellationChanged:(NSNotification *)notification {
    if (NSThread.isMainThread) [self refreshAudioInputFooterIfNeeded];
    else {
        __weak MUAdvancedAudioPreferencesViewController *weakSelf = self;
        dispatch_async(dispatch_get_main_queue(), ^{ [weakSelf refreshAudioInputFooterIfNeeded]; });
    }
}

- (void)microphoneModeEnvironmentChanged:(NSNotification *)notification {
    if (NSThread.isMainThread) [self refreshMicrophoneMode];
    else {
        __weak MUAdvancedAudioPreferencesViewController *weakSelf = self;
        dispatch_async(dispatch_get_main_queue(), ^{ [weakSelf refreshMicrophoneMode]; });
    }
}

- (void)observeValueForKeyPath:(NSString *)keyPath ofObject:(id)object change:(NSDictionary *)change context:(void *)context {
    if (context != MUMicrophoneModeObservation) {
        [super observeValueForKeyPath:keyPath ofObject:object change:change context:context];
        return;
    }
    __weak MUAdvancedAudioPreferencesViewController *weakSelf = self;
    dispatch_async(dispatch_get_main_queue(), ^{ [weakSelf refreshMicrophoneMode]; });
}

#pragma mark - Table view data source

- (NSInteger) numberOfSectionsInTableView:(UITableView *)tableView {
    return 5;
}

- (NSInteger) tableView:(UITableView *)tableView numberOfRowsInSection:(NSInteger)section {
    if (section == 0) {
        return 1;
    } else if (section == 1) {
        return 3;
    } else if (section == 2) {
        return 2;
    } else if (section == 3) {
        return 1;
    } else if (section == 4) {
        return _coexistenceRowCount;
    }
    return 0;
}

- (UITableViewCell *) tableView:(UITableView *)tableView cellForRowAtIndexPath:(NSIndexPath *)indexPath {
    static NSString *CellIdentifier = @"MUAdvancedAudioPreferencesCell";
    UITableViewCell *cell = [tableView dequeueReusableCellWithIdentifier:CellIdentifier];
    if (cell == nil) {
        cell = [[UITableViewCell alloc] initWithStyle:UITableViewCellStyleValue1 reuseIdentifier:CellIdentifier];
        MUConfigureStandardCell(cell);
    }
    
    cell.detailTextLabel.text = nil;
    cell.accessoryView = nil;
    cell.accessoryType = UITableViewCellAccessoryNone;
    
    NSUserDefaults *defaults = [NSUserDefaults standardUserDefaults];

    if ([indexPath section] == 0) {
        if ([indexPath row] == 0) {
            cell.textLabel.text = NSLocalizedString(@"Quality", nil);
            cell.detailTextLabel.textColor = UIColor.secondaryLabelColor;
            cell.accessoryType = UITableViewCellAccessoryDisclosureIndicator;
            NSString *kind = MUSelectedQualityKind();
            if ([kind isEqualToString:@"custom"]) {
                MUAudioQuality quality = MUQualityForKind(kind);
                cell.detailTextLabel.text = [NSString stringWithFormat:NSLocalizedString(@"Custom: %d kbit/s target, %d ms", nil), quality.bitrate / 1000, quality.frames * 10];
            } else {
                cell.detailTextLabel.text = MUQualityTitle(kind);
            }
            cell.selectionStyle = UITableViewCellSelectionStyleDefault;
        }
    } else if ([indexPath section] == 1) {
        if ([indexPath row] == 0) {
            cell.textLabel.text = NSLocalizedString(@"Original Sound", nil);
            cell.selectionStyle = UITableViewCellSelectionStyleNone;
            UISwitch *originalSoundSwitch = MUAudioSwitch();
            originalSoundSwitch.on = ![defaults boolForKey:@"AudioPreprocessor"];
            [originalSoundSwitch addTarget:self action:@selector(originalSoundChanged:) forControlEvents:UIControlEventValueChanged];
            cell.accessoryView = originalSoundSwitch;
        } else if ([indexPath row] == 1) {
            if ([defaults boolForKey:@"AudioPreprocessor"]) {
                cell.textLabel.text = NSLocalizedString(@"Microphone Mode", nil);
                cell.detailTextLabel.text = [self microphoneModeName];
                cell.accessoryType=UITableViewCellAccessoryDisclosureIndicator;
                cell.selectionStyle=UITableViewCellSelectionStyleDefault;
            } else {
                cell.textLabel.text = NSLocalizedString(@"Mic Boost", nil);
                cell.selectionStyle = UITableViewCellSelectionStyleNone;
                UISlider *slider = MUAudioSlider();
                [slider setMaximumValue:2.0f];
                [slider setMinimumValue:0.0f];
                float boost = [defaults floatForKey:@"AudioMicBoost"];
                if (boost > 1.0f) {
                    [slider setMinimumTrackTintColor:UIColor.systemRedColor];
                } else {
                    [slider setMinimumTrackTintColor:UIColor.systemGreenColor];
                }
                [slider setValue:boost];
                [slider addTarget:self action:@selector(micBoostChanged:) forControlEvents:UIControlEventValueChanged];
                cell.accessoryView = slider;
            }
        } else if ([indexPath row] == 2) {
            cell.textLabel.text = NSLocalizedString(@"Bluetooth Microphone", nil);
            cell.selectionStyle = UITableViewCellSelectionStyleNone;
            UISwitch *btSwitch = MUAudioSwitch();
            btSwitch.on = [defaults boolForKey:@"AudioBluetoothHFP"];
            btSwitch.enabled = YES;
            [btSwitch addTarget:self action:@selector(bluetoothMicrophoneChanged:) forControlEvents:UIControlEventValueChanged];
            cell.accessoryView = btSwitch;
        }
    } else if ([indexPath section] == 2) {
        if ([indexPath row] == 0) {
            cell.textLabel.text = NSLocalizedString(@"Sidetone", nil);
            cell.detailTextLabel.textColor = UIColor.secondaryLabelColor;
            cell.accessoryType = UITableViewCellAccessoryDisclosureIndicator;
            if ([defaults boolForKey:@"AudioSidetone"]) {
                cell.detailTextLabel.text = NSLocalizedString(@"On", nil);
            } else {
                cell.detailTextLabel.text = NSLocalizedString(@"Off", nil);
            }
            cell.selectionStyle = UITableViewCellSelectionStyleDefault;
        } else if ([indexPath row] == 1) {
            cell.textLabel.text = NSLocalizedString(@"Speakerphone Mode", nil);
            cell.selectionStyle = UITableViewCellSelectionStyleNone;
            UISwitch *speakerPhoneSwitch = MUAudioSwitch();
            speakerPhoneSwitch.on = [defaults boolForKey:@"AudioSpeakerPhoneMode"];
            speakerPhoneSwitch.enabled = YES;
            [speakerPhoneSwitch addTarget:self action:@selector(speakerPhoneModeChanged:) forControlEvents:UIControlEventValueChanged];
            cell.accessoryView = speakerPhoneSwitch;
        }
    } else if ([indexPath section] == 3) {
        if ([indexPath row] == 0) {
            cell.textLabel.text = NSLocalizedString(@"Low-Delay Encoding", nil);
            cell.selectionStyle = UITableViewCellSelectionStyleNone;
            UISwitch *celtSwitch = MUAudioSwitch();
            celtSwitch.on = [defaults boolForKey:@"AudioOpusLowDelay"];
            celtSwitch.enabled = YES;
            [celtSwitch addTarget:self action:@selector(opusCodecForceCELTModeChanged:) forControlEvents:UIControlEventValueChanged];
            cell.accessoryView = celtSwitch;
        }
    } else if ([indexPath section] == 4) {
        if ([indexPath row] == 0) {
            cell.textLabel.text = NSLocalizedString(@"Mix with Other Audio", nil);
            cell.selectionStyle = UITableViewCellSelectionStyleNone;
            UISwitch *mixingSwitch = MUAudioSwitch();
            mixingSwitch.on = [self coexistenceMixingEnabled];
            mixingSwitch.accessibilityLabel = NSLocalizedString(@"Mix with Other Audio", nil);
            [mixingSwitch addTarget:self action:@selector(mixingChanged:) forControlEvents:UIControlEventValueChanged];
            cell.accessoryView = mixingSwitch;
        } else if ([indexPath row] == 1) {
            cell.textLabel.text = NSLocalizedString(@"Automatic Voice Ducking", nil);
            cell.selectionStyle = UITableViewCellSelectionStyleNone;
            UISwitch *duckingSwitch = MUAudioSwitch();
            duckingSwitch.on = [defaults boolForKey:@"AudioAutoDucking"];
            duckingSwitch.accessibilityLabel = NSLocalizedString(@"Automatic Voice Ducking", nil);
            [duckingSwitch addTarget:self action:@selector(automaticDuckingChanged:) forControlEvents:UIControlEventValueChanged];
            cell.accessoryView = duckingSwitch;
        } else if ([indexPath row] == 2) {
            cell.textLabel.text = NSLocalizedString(@"Ducking Intensity", nil);
            cell.selectionStyle = UITableViewCellSelectionStyleNone;
            UIButton *menuButton = [UIButton buttonWithType:UIButtonTypeSystem];
            UIButtonConfiguration *configuration = [UIButtonConfiguration plainButtonConfiguration];
            configuration.title = [self duckingIntensityTitle];
            configuration.image = [UIImage systemImageNamed:@"chevron.up.chevron.down"];
            configuration.imagePlacement = NSDirectionalRectEdgeTrailing;
            configuration.imagePadding = 4;
            configuration.contentInsets = NSDirectionalEdgeInsetsMake(8, 8, 8, 0);
            menuButton.configuration = configuration;
            menuButton.showsMenuAsPrimaryAction = YES;
            menuButton.menu = [self duckingIntensityMenu];
            menuButton.accessibilityLabel = NSLocalizedString(@"Ducking Intensity", nil);
            menuButton.accessibilityValue = [self duckingIntensityTitle];
            [menuButton sizeToFit];
            CGRect menuFrame = menuButton.frame;
            menuFrame.size.width = MAX(menuFrame.size.width, 44);
            menuFrame.size.height = MAX(menuFrame.size.height, 44);
            menuButton.frame = menuFrame;
            cell.accessoryView = menuButton;
        }
    }
    
    return cell;
}

- (NSString *) tableView:(UITableView *)tableView titleForHeaderInSection:(NSInteger)section {
    if (section == 0) {
        return NSLocalizedString(@"Transmission Quality", nil);
    } else if (section == 1) {
        return NSLocalizedString(@"Audio Input", nil);
    } else if (section == 2) {
        return NSLocalizedString(@"Audio Output", nil);
    } else if (section == 3) {
        return NSLocalizedString(@"Opus Codec", nil);
    } else if (section == 4) {
        return NSLocalizedString(@"Audio Coexistence", nil);
    }
    return nil;
}

- (NSString *) tableView:(UITableView *)tableView titleForFooterInSection:(NSInteger)section {
    if (section == 1) {
        NSString *footer = [self audioInputFooterText];
        _lastInputFooterText = footer;
        return footer;
    }
    if (section == 3) {
        return NSLocalizedString(@"Leave off for speech. Low-delay encoding trades voice optimization for a shorter codec delay.", nil);
    }
    if (section == 4) {
        NSString *footer = [self audioCoexistenceFooterText];
        _lastCoexistenceFooterText = footer;
        return footer;
    }
    return nil;
}

#pragma mark - Table view delegate

- (void) tableView:(UITableView *)tableView didSelectRowAtIndexPath:(NSIndexPath *)indexPath {
    if ([indexPath section] == 0 && [indexPath row] == 0) {
        MUAudioQualityPreferencesViewController *audioQual = [[MUAudioQualityPreferencesViewController alloc] init];
        [self.navigationController pushViewController:audioQual animated:YES];
    } else if (indexPath.section==1 && indexPath.row==1 && [[NSUserDefaults standardUserDefaults] boolForKey:@"AudioPreprocessor"]) {
        [tableView deselectRowAtIndexPath:indexPath animated:YES];
        [AVCaptureDevice showSystemUserInterface:AVCaptureSystemUserInterfaceMicrophoneModes];
    } else if ([indexPath section] == 2 && [indexPath row] == 0) {
        MUAudioSidetonePreferencesViewController *sidetonePrefs = [[MUAudioSidetonePreferencesViewController alloc] init];
        [self.navigationController pushViewController:sidetonePrefs animated:YES];
    }
}

#pragma mark - Actions

- (void) originalSoundChanged:(UISwitch *)sender {
    [[NSUserDefaults standardUserDefaults] setBool:!sender.on forKey:@"AudioPreprocessor"];
    [(MUApplicationDelegate *)UIApplication.sharedApplication.delegate reloadPreferences];
    [self.tableView reloadSections:[NSIndexSet indexSetWithIndex:1] withRowAnimation:UITableViewRowAnimationNone];
    [self refreshCoexistenceSectionAnimated:YES];
}

- (void) bluetoothMicrophoneChanged:(UISwitch *)sender {
    [[NSUserDefaults standardUserDefaults] setBool:sender.on forKey:@"AudioBluetoothHFP"];
    [(MUApplicationDelegate *)UIApplication.sharedApplication.delegate reloadPreferences];
    [self refreshCoexistenceSectionAnimated:YES];
}

- (void) mixingChanged:(UISwitch *)sender {
    [[NSUserDefaults standardUserDefaults] setBool:sender.on forKey:@"AudioMixing"];
    [(MUApplicationDelegate *)UIApplication.sharedApplication.delegate reloadPreferences];
    [self refreshCoexistenceSectionAnimated:YES];
}

- (void) automaticDuckingChanged:(UISwitch *)sender {
    [[NSUserDefaults standardUserDefaults] setBool:sender.on forKey:@"AudioAutoDucking"];
    [(MUApplicationDelegate *)UIApplication.sharedApplication.delegate reloadPreferences];
    [self refreshCoexistenceSectionAnimated:YES];
}

- (void) micBoostChanged:(UISlider *)sender {
    [[NSUserDefaults standardUserDefaults] setFloat:sender.value forKey:@"AudioMicBoost"];
    if (sender.value > 1.0f) {
        [sender setMinimumTrackTintColor:UIColor.systemRedColor];
    } else {
        [sender setMinimumTrackTintColor:UIColor.systemGreenColor];
    }
    [(MUApplicationDelegate *)UIApplication.sharedApplication.delegate reloadPreferences];
}

- (void) speakerPhoneModeChanged:(UISwitch *)sender {
    [[NSUserDefaults standardUserDefaults] setBool:sender.on forKey:@"AudioSpeakerPhoneMode"];
    [(MUApplicationDelegate *)UIApplication.sharedApplication.delegate reloadPreferences];
}

- (void) opusCodecForceCELTModeChanged:(UISwitch *)sender {
    [[NSUserDefaults standardUserDefaults] setBool:sender.on forKey:@"AudioOpusLowDelay"];
    [(MUApplicationDelegate *)UIApplication.sharedApplication.delegate reloadPreferences];
}

- (void) audioSubsystemRestarted:(NSNotification *)notification {
    [self refreshMicrophoneMode];
}

- (BOOL)coexistenceMixingEnabled {
    NSUserDefaults *defaults = [NSUserDefaults standardUserDefaults];
    id value = [defaults objectForKey:@"AudioMixing"];
    return value ? [defaults boolForKey:@"AudioMixing"] : YES;
}

- (BOOL)coexistenceVoiceProcessingAvailable {
    NSUserDefaults *defaults = [NSUserDefaults standardUserDefaults];
    if (![defaults boolForKey:@"AudioPreprocessor"]) return NO;
    return ![MLAudio usesBluetoothA2DPBypassForPreferredHFP:[defaults boolForKey:@"AudioBluetoothHFP"]];
}

- (NSInteger)coexistenceRowCount {
    if (![self coexistenceMixingEnabled] || ![self coexistenceVoiceProcessingAvailable]) return 1;
    return [[NSUserDefaults standardUserDefaults] boolForKey:@"AudioAutoDucking"] ? 3 : 2;
}

- (NSString *)duckingIntensityValue {
    NSString *value = [[NSUserDefaults standardUserDefaults] stringForKey:@"AudioDuckingIntensity"];
    if ([value isEqualToString:@"low"]) return @"low";
    if ([value isEqualToString:@"high"]) return @"high";
    return @"medium";
}

- (NSString *)duckingIntensityTitle {
    NSString *value = [self duckingIntensityValue];
    if ([value isEqualToString:@"low"]) return NSLocalizedString(@"Low", nil);
    if ([value isEqualToString:@"high"]) return NSLocalizedString(@"High", nil);
    return NSLocalizedString(@"Medium", nil);
}

- (NSString *)audioCoexistenceFooterText {
    NSUserDefaults *defaults = [NSUserDefaults standardUserDefaults];
    if (![self coexistenceMixingEnabled]) {
        return NSLocalizedString(@"Mix with Other Audio is off. Audio from other apps may pause while Mumble uses the microphone.", nil);
    }
    if (![defaults boolForKey:@"AudioPreprocessor"]) {
        return NSLocalizedString(@"Other audio can play alongside Mumble. Automatic voice ducking requires voice processing, so it is unavailable with Original Sound.", nil);
    }
    if ([MLAudio usesBluetoothA2DPBypassForPreferredHFP:[defaults boolForKey:@"AudioBluetoothHFP"]]) {
        return NSLocalizedString(@"Other audio can play alongside Mumble. Automatic voice ducking is unavailable while Bluetooth headphones use Hi-Fi audio with the iPhone microphone.", nil);
    }
    if (![defaults boolForKey:@"AudioAutoDucking"]) {
        return NSLocalizedString(@"Other audio can play alongside Mumble. Automatic voice ducking is off; the system may still attenuate other audio at a minimum level.", nil);
    }
    return [NSString stringWithFormat:NSLocalizedString(@"Other audio can play alongside Mumble. Automatic voice ducking lowers other audio while people speak (%@).", nil), [self duckingIntensityTitle]];
}

- (void)refreshCoexistenceSectionAnimated:(BOOL)animated {
    NSInteger newCount = [self coexistenceRowCount];
    NSString *footer = [self audioCoexistenceFooterText];
    BOOL changed = newCount != _coexistenceRowCount || ![_lastCoexistenceFooterText isEqualToString:footer];
    _coexistenceRowCount = newCount;
    _lastCoexistenceFooterText = footer;
    if (!changed || !self.viewIfLoaded.window) return;
    [self.tableView reloadSections:[NSIndexSet indexSetWithIndex:4] withRowAnimation:animated ? UITableViewRowAnimationAutomatic : UITableViewRowAnimationNone];
}

- (UIMenu *)duckingIntensityMenu {
    __weak MUAdvancedAudioPreferencesViewController *weakSelf = self;
    NSString *selected = [self duckingIntensityValue];
    NSArray<NSString *> *values = @[@"low", @"medium", @"high"];
    NSArray<NSString *> *titles = @[NSLocalizedString(@"Low", nil), NSLocalizedString(@"Medium", nil), NSLocalizedString(@"High", nil)];
    NSMutableArray<UIMenuElement *> *actions = [NSMutableArray arrayWithCapacity:values.count];
    for (NSUInteger index = 0; index < values.count; ++index) {
        NSString *value = values[index];
        UIAction *action = [UIAction actionWithTitle:titles[index] image:nil identifier:value handler:^(UIAction *selectedAction) {
            (void)selectedAction;
            [weakSelf duckingIntensitySelected:value];
        }];
        action.state = [selected isEqualToString:value] ? UIMenuElementStateOn : UIMenuElementStateOff;
        [actions addObject:action];
    }
    return [UIMenu menuWithTitle:NSLocalizedString(@"Ducking Intensity", nil) image:nil identifier:nil options:UIMenuOptionsSingleSelection children:actions];
}

- (void)duckingIntensitySelected:(NSString *)intensity {
    if ([[self duckingIntensityValue] isEqualToString:intensity]) return;
    [[NSUserDefaults standardUserDefaults] setObject:intensity forKey:@"AudioDuckingIntensity"];
    [(MUApplicationDelegate *)UIApplication.sharedApplication.delegate reloadPreferences];
    [self refreshCoexistenceSectionAnimated:YES];
}

@end
