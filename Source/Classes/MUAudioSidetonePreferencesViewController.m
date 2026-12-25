#import "MUInterface.h"
#import "MUAudioSidetonePreferencesViewController.h"
#import "MUApplicationDelegate.h"

@implementation MUAudioSidetonePreferencesViewController
- (id)init { return [super initWithStyle:UITableViewStyleInsetGrouped]; }
- (void)viewWillAppear:(BOOL)animated { [super viewWillAppear:animated]; MUConfigureDetailTable(self, NSLocalizedString(@"Sidetone", nil)); }
- (NSInteger)numberOfSectionsInTableView:(UITableView *)tv { return 1; }
- (NSInteger)tableView:(UITableView *)tv numberOfRowsInSection:(NSInteger)s { return 2; }
- (NSString *)tableView:(UITableView *)tv titleForHeaderInSection:(NSInteger)s { return NSLocalizedString(@"Sidetone Feedback", nil); }
- (UITableViewCell *)tableView:(UITableView *)tv cellForRowAtIndexPath:(NSIndexPath *)ip {
    NSUserDefaults *d = NSUserDefaults.standardUserDefaults;
    if (ip.row == 1) return MUMakeSliderCell(NSLocalizedString(@"Playback Volume", nil), 0, 1, [d floatForKey:@"AudioSidetoneVolume"], [d boolForKey:@"AudioSidetone"], nil, self, @selector(sidetoneVolumeChanged:));
    UITableViewCell *cell = MUDequeueStandardCell(tv, @"MUAudioSidetonePreferencesCell", UITableViewCellStyleSubtitle);
    cell.selectionStyle = UITableViewCellSelectionStyleNone; cell.textLabel.text = NSLocalizedString(@"Enable Sidetone", nil);
    cell.accessoryView = MUMakeSwitchAccessory([d boolForKey:@"AudioSidetone"], self, @selector(sidetoneStatusChanged:));
    return cell;
}
- (void)sidetoneStatusChanged:(UISwitch *)s {
    [NSUserDefaults.standardUserDefaults setBool:s.on forKey:@"AudioSidetone"]; [(MUApplicationDelegate *)UIApplication.sharedApplication.delegate reloadPreferences];
    [self.tableView reloadRowsAtIndexPaths:@[[NSIndexPath indexPathForRow:1 inSection:0]] withRowAnimation:UITableViewRowAnimationNone];
}
- (void)sidetoneVolumeChanged:(UISlider *)s { [NSUserDefaults.standardUserDefaults setFloat:s.value forKey:@"AudioSidetoneVolume"]; [(MUApplicationDelegate *)UIApplication.sharedApplication.delegate reloadPreferences]; }
@end
