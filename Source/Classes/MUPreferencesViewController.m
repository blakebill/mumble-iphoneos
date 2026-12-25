#import "MUInterface.h"
#import "MUPreferencesViewController.h"
#import "MUApplicationDelegate.h"
#import "MUConnectionController.h"
#import "MUCertificatePreferencesViewController.h"
#import "MUAudioTransmissionPreferencesViewController.h"
#import "MUAdvancedAudioPreferencesViewController.h"
#import "MUCertificateController.h"
#import "MUAboutViewController.h"
#import "MLClient.h"

@implementation MUPreferencesViewController
- (id)init { return [super initWithStyle:UITableViewStyleInsetGrouped]; }
- (void)viewWillAppear:(BOOL)animated { [super viewWillAppear:animated]; MUConfigureDetailTable(self, NSLocalizedString(@"Preferences", nil)); [self.tableView reloadData]; }
- (void)viewWillDisappear:(BOOL)animated { [super viewWillDisappear:animated]; [(MUApplicationDelegate *)UIApplication.sharedApplication.delegate reloadPreferences]; }
- (NSInteger)numberOfSectionsInTableView:(UITableView *)tv { return self.showsAppInformation ? 3 : 2; }
- (NSInteger)tableView:(UITableView *)tv numberOfRowsInSection:(NSInteger)s { return s == 0 ? 3 : s == 1 ? 2 : (s == 2 && self.showsAppInformation) ? 1 : 0; }

- (UITableViewCell *)tableView:(UITableView *)tv cellForRowAtIndexPath:(NSIndexPath *)ip {
    NSUserDefaults *d = NSUserDefaults.standardUserDefaults;
    if (ip.section == 0 && ip.row == 0) {
        UITableViewCell *cell = [tv dequeueReusableCellWithIdentifier:@"VolumeSliderCell"]; UISlider *s = (UISlider *)[cell.contentView viewWithTag:1001];
        if (!cell) {
            cell = [[UITableViewCell alloc] initWithStyle:UITableViewCellStyleDefault reuseIdentifier:@"VolumeSliderCell"];
            MUConfigureStandardCell(cell); cell.selectionStyle = UITableViewCellSelectionStyleNone;
            s = [UISlider new]; s.translatesAutoresizingMaskIntoConstraints = NO; s.tag = 1001; s.minimumValue = 0; s.maximumValue = 1;
            s.accessibilityLabel = NSLocalizedString(@"Playback Volume", nil);
            s.minimumValueImage = [[UIImage systemImageNamed:@"speaker.fill" withConfiguration:[UIImageSymbolConfiguration configurationWithPointSize:15 weight:UIImageSymbolWeightMedium]] imageWithTintColor:UIColor.secondaryLabelColor renderingMode:UIImageRenderingModeAlwaysOriginal];
            s.maximumValueImage = [[UIImage systemImageNamed:@"speaker.wave.3.fill" withConfiguration:[UIImageSymbolConfiguration configurationWithPointSize:22 weight:UIImageSymbolWeightMedium]] imageWithTintColor:UIColor.secondaryLabelColor renderingMode:UIImageRenderingModeAlwaysOriginal];
            [s addTarget:self action:@selector(audioVolumeChanged:) forControlEvents:UIControlEventValueChanged]; [cell.contentView addSubview:s];
            UILayoutGuide *m = cell.contentView.layoutMarginsGuide;
            [NSLayoutConstraint activateConstraints:@[[cell.contentView.heightAnchor constraintGreaterThanOrEqualToConstant:44], [s.heightAnchor constraintGreaterThanOrEqualToConstant:44], [s.leadingAnchor constraintEqualToAnchor:m.leadingAnchor], [s.trailingAnchor constraintEqualToAnchor:m.trailingAnchor], [s.centerYAnchor constraintEqualToAnchor:cell.contentView.centerYAnchor]]];
        }
        s.value = [d floatForKey:@"AudioOutputVolume"]; return cell;
    }
    if ((ip.section == 0 && ip.row == 1) || (ip.section == 1 && ip.row == 1)) {
        UITableViewCell *cell = MUDequeueStandardCell(tv, @"PreferencesValueCell", UITableViewCellStyleValue1);
        cell.detailTextLabel.textColor = UIColor.secondaryLabelColor; cell.accessoryType = UITableViewCellAccessoryDisclosureIndicator;
        if (ip.section == 0) {
            NSString *x = [d stringForKey:@"AudioTransmitMethod"]; cell.textLabel.text = NSLocalizedString(@"Transmission", nil);
            cell.detailTextLabel.text = [x isEqualToString:@"vad"] ? NSLocalizedString(@"Voice Activated", @"Voice activated transmission mode") : [x isEqualToString:@"ptt"] ? NSLocalizedString(@"Push-to-talk", @"Push-to-talk transmission mode") : [x isEqualToString:@"continuous"] ? NSLocalizedString(@"Continuous", @"Continuous transmission mode") : nil;
        } else {
            MLCertificate *cert = [MUCertificateController defaultCertificate];
            cell.textLabel.text = NSLocalizedString(@"Certificate", nil); cell.detailTextLabel.text = cert ? cert.subjectName : NSLocalizedString(@"None", @"None (No certificate chosen)");
        }
        return cell;
    }
    UITableViewCell *cell = MUDequeueStandardCell(tv, @"PreferencesCell", UITableViewCellStyleDefault);
    cell.contentConfiguration = nil; cell.textLabel.text = nil;
    if (ip.section == 0 && ip.row == 2) { cell.textLabel.text = NSLocalizedString(@"Advanced", nil); cell.accessoryType = UITableViewCellAccessoryDisclosureIndicator; }
    else if (ip.section == 1 && ip.row == 0) { cell.textLabel.text = NSLocalizedString(@"Force TCP", nil); cell.accessoryView = MUMakeSwitchAccessory([d boolForKey:@"NetworkForceTCP"], self, @selector(forceTCPChanged:)); cell.selectionStyle = UITableViewCellSelectionStyleNone; }
    else if (ip.section == 2 && self.showsAppInformation) {
        UIListContentConfiguration *c = [UIListContentConfiguration cellConfiguration];
        c.text = NSLocalizedString(@"About", nil); c.image = [UIImage systemImageNamed:@"info.circle"]; c.imageProperties.tintColor = UIColor.labelColor;
        cell.contentConfiguration = c; cell.accessoryType = UITableViewCellAccessoryDisclosureIndicator;
    }
    return cell;
}
- (NSString *)tableView:(UITableView *)tv titleForHeaderInSection:(NSInteger)s { return s == 0 ? NSLocalizedString(@"Audio", nil) : s == 1 ? NSLocalizedString(@"Network", nil) : nil; }
- (void)tableView:(UITableView *)tv didSelectRowAtIndexPath:(NSIndexPath *)ip {
    [tv deselectRowAtIndexPath:ip animated:YES];
    UIViewController *next = (ip.section == 0 && ip.row == 1) ? [MUAudioTransmissionPreferencesViewController new] : (ip.section == 0 && ip.row == 2) ? [MUAdvancedAudioPreferencesViewController new] : (ip.section == 1 && ip.row == 1) ? [MUCertificatePreferencesViewController new] : (ip.section == 2 && self.showsAppInformation) ? [MUAboutViewController new] : nil;
    if (next) [self.navigationController pushViewController:next animated:YES];
}
- (void)audioVolumeChanged:(UISlider *)s { [NSUserDefaults.standardUserDefaults setFloat:s.value forKey:@"AudioOutputVolume"]; [(MUApplicationDelegate *)UIApplication.sharedApplication.delegate reloadPreferences]; }
- (void)forceTCPChanged:(UISwitch *)s { [NSUserDefaults.standardUserDefaults setBool:s.on forKey:@"NetworkForceTCP"]; [MUConnectionController.sharedController setForceTCP:s.on]; }
@end
