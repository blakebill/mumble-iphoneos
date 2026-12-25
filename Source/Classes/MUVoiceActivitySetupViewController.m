#import "MUInterface.h"
#import "MUVoiceActivitySetupViewController.h"
#import "MUApplicationDelegate.h"
#import "MUConnectionController.h"
#import "MUAudioBarViewCell.h"
#import "MLClient.h"

@implementation MUVoiceActivitySetupViewController
- (id)init { return [super initWithStyle:UITableViewStyleInsetGrouped]; }
- (NSInteger)logicalSection:(NSInteger)s { return [NSUserDefaults.standardUserDefaults boolForKey:@"AudioPreprocessor"] ? s : s + 1; }
- (void)viewWillAppear:(BOOL)animated {
    [super viewWillAppear:animated]; MUConfigureDetailTable(self, NSLocalizedString(@"Voice Activity", nil)); self.tableView.estimatedRowHeight = 72;
    [(MUApplicationDelegate *)UIApplication.sharedApplication.delegate reloadPreferences]; if (!MLAudio.sharedAudio.isRunning) [MLAudio.sharedAudio start];
}
- (void)viewWillDisappear:(BOOL)animated { [super viewWillDisappear:animated]; if (!MUConnectionController.sharedController.hasActiveSession) [MLAudio.sharedAudio stop]; }
- (NSInteger)numberOfSectionsInTableView:(UITableView *)tv { return [NSUserDefaults.standardUserDefaults boolForKey:@"AudioPreprocessor"] ? 3 : 2; }
- (NSInteger)tableView:(UITableView *)tv numberOfRowsInSection:(NSInteger)s { NSInteger l = [self logicalSection:s]; return l == 0 ? 2 : l == 1 ? 1 : l == 2 ? 4 : 0; }
- (UITableViewCell *)tableView:(UITableView *)tv cellForRowAtIndexPath:(NSIndexPath *)ip {
    NSUserDefaults *d = NSUserDefaults.standardUserDefaults; NSInteger sec = [self logicalSection:ip.section];
    if (sec == 1) { MUAudioBarViewCell *c = [[MUAudioBarViewCell alloc] initWithStyle:UITableViewCellStyleDefault reuseIdentifier:@"AudioBarCell"]; MUConfigureStandardCell(c); c.selectionStyle = UITableViewCellSelectionStyleNone; return c; }
    if (sec == 2 && ip.row < 3) {
        UITableViewCell *c;
        if (ip.row < 2) {
            BOOL below = ip.row == 0; UISlider *sl = nil;
            c = MUMakeSliderCell(below ? NSLocalizedString(@"Silence Below", nil) : NSLocalizedString(@"Speech Above", nil), 0, 1, [d floatForKey:below ? @"AudioVADBelow" : @"AudioVADAbove"], YES, &sl, self, below ? @selector(vadBelowChanged:) : @selector(vadAboveChanged:));
            sl.tag = below ? 2100 : 2101;
        } else {
            float hold = [d objectForKey:@"AudioVADHoldTime"] ? [d floatForKey:@"AudioVADHoldTime"] : 0.35f;
            c = MUMakeValueSliderCell(NSLocalizedString(@"Hold Time", nil), [NSString stringWithFormat:NSLocalizedString(@"%d ms", nil), (int)lrintf(hold * 1000.0f)], 2001, 0, 1.5f, hold, YES, nil, self, @selector(vadHoldTimeChanged:));
        }
        c.contentView.directionalLayoutMargins = NSDirectionalEdgeInsetsMake(12, 20, 12, 20); return c;
    }
    UITableViewCell *cell = MUDequeueStandardCell(tv, @"Cell", UITableViewCellStyleDefault); cell.textLabel.textColor = UIColor.labelColor;
    if (sec == 0) {
        BOOL amp = ip.row == 0;
        cell.textLabel.text = amp ? NSLocalizedString(@"Amplitude", @"Amplitude voice-activity mode") : NSLocalizedString(@"Signal to Noise", @"SNR voice-activity mode");
        if ([[d stringForKey:@"AudioVADKind"] isEqualToString:amp ? @"amplitude" : @"snr"]) cell.accessoryType = UITableViewCellAccessoryCheckmark;
    } else if (sec == 2 && ip.row == 3) cell.textLabel.text = NSLocalizedString(@"Help", nil);
    return cell;
}
- (NSString *)tableView:(UITableView *)tv titleForHeaderInSection:(NSInteger)s { NSInteger l = [self logicalSection:s]; return l == 0 ? NSLocalizedString(@"Method", nil) : l == 1 ? NSLocalizedString(@"Configuration", nil) : nil; }
- (void)tableView:(UITableView *)tv didSelectRowAtIndexPath:(NSIndexPath *)ip {
    [tv deselectRowAtIndexPath:ip animated:YES]; NSInteger sec = [self logicalSection:ip.section];
    if (sec == 0) { [NSUserDefaults.standardUserDefaults setObject:ip.row == 0 ? @"amplitude" : @"snr" forKey:@"AudioVADKind"]; MUUpdateCheckmarks(tv, ip.section, ip.row); [self applyDetectionPreferences]; }
    else if (sec == 2 && ip.row == 3) MUShowSimpleAlert(self, NSLocalizedString(@"Voice Activity Help", nil), NSLocalizedString(@"To calibrate the voice activity correctly, adjust the sliders so that:\n\n1. The first few utterances you make are inside the green area.\n2. While talking, the bar should stay inside the yellow area.\n3. When not speaking, the bar should stay inside the red area.", @"Help text for Voice Activity"));
}
- (void)updateVADKey:(NSString *)k otherKey:(NSString *)ok otherTag:(NSInteger)tag value:(float)v clampUp:(BOOL)up {
    NSUserDefaults *d = NSUserDefaults.standardUserDefaults; [d setFloat:v forKey:k];
    if (up ? (v > [d floatForKey:ok]) : (v < [d floatForKey:ok])) { [d setFloat:v forKey:ok]; UISlider *o = (UISlider *)[self.tableView viewWithTag:tag]; if ([o isKindOfClass:UISlider.class]) o.value = v; }
    [self applyDetectionPreferences];
}
- (void)vadBelowChanged:(UISlider *)s { [self updateVADKey:@"AudioVADBelow" otherKey:@"AudioVADAbove" otherTag:2101 value:s.value clampUp:YES]; }
- (void)vadAboveChanged:(UISlider *)s { [self updateVADKey:@"AudioVADAbove" otherKey:@"AudioVADBelow" otherTag:2100 value:s.value clampUp:NO]; }
- (void)vadHoldTimeChanged:(UISlider *)s {
    float hold = fminf(1.5f, fmaxf(0.0f, roundf(s.value * 20.0f) / 20.0f)); [NSUserDefaults.standardUserDefaults setFloat:hold forKey:@"AudioVADHoldTime"];
    UILabel *vl = (UILabel *)[s.superview viewWithTag:2001]; if ([vl isKindOfClass:UILabel.class]) vl.text = [NSString stringWithFormat:NSLocalizedString(@"%d ms", nil), (int)lrintf(hold * 1000.0f)];
    [self applyDetectionPreferences];
}
- (void)applyDetectionPreferences {
    NSUserDefaults *d = NSUserDefaults.standardUserDefaults; MLAudio *a = MLAudio.sharedAudio; MLAudioSettings s; [a readAudioSettings:&s];
    s.vadKind = [[d stringForKey:@"AudioVADKind"] isEqualToString:@"snr"] ? MLVADKindSignalToNoise : MLVADKindAmplitude;
    s.vadMin = [d floatForKey:@"AudioVADBelow"]; s.vadMax = [d floatForKey:@"AudioVADAbove"];
    s.vadHoldTime = [d objectForKey:@"AudioVADHoldTime"] ? [d floatForKey:@"AudioVADHoldTime"] : 0.35f; [a updateAudioSettings:&s];
}
@end
