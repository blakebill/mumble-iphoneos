#import "MUInterface.h"
#import "MUAudioQualityPreferencesViewController.h"
#import "MUApplicationDelegate.h"

@implementation MUAudioQualityPreferencesViewController
- (id)init { return [super initWithStyle:UITableViewStyleInsetGrouped]; }
- (void)viewWillAppear:(BOOL)animated { [super viewWillAppear:animated]; MUConfigureDetailTable(self, NSLocalizedString(@"Audio Quality", nil)); }
- (NSInteger)numberOfSectionsInTableView:(UITableView *)tv { return 1; }
- (NSInteger)tableView:(UITableView *)tv numberOfRowsInSection:(NSInteger)s { return 3; }
- (NSString *)tableView:(UITableView *)tv titleForHeaderInSection:(NSInteger)s { return NSLocalizedString(@"Quality Presets", nil); }
- (UITableViewCell *)tableView:(UITableView *)tv cellForRowAtIndexPath:(NSIndexPath *)ip {
    UITableViewCell *cell = MUDequeueStandardCell(tv, @"MUAudioQualityPreferencesCell", UITableViewCellStyleSubtitle);
    cell.textLabel.text = @[NSLocalizedString(@"Low", nil), NSLocalizedString(@"Balanced", nil), NSLocalizedString(@"High", nil)][ip.row]; cell.textLabel.textColor = UIColor.labelColor;
    cell.detailTextLabel.text = @[NSLocalizedString(@"24 kbit/s, 40 ms audio per packet", nil), NSLocalizedString(@"48 kbit/s, 20 ms audio per packet", nil), NSLocalizedString(@"96 kbit/s, 20 ms audio per packet", nil)][ip.row];
    cell.detailTextLabel.textColor = UIColor.secondaryLabelColor;
    if ([@[@"low", @"balanced", @"high"][ip.row] isEqualToString:[NSUserDefaults.standardUserDefaults stringForKey:@"AudioQualityKind"]]) cell.accessoryType = UITableViewCellAccessoryCheckmark;
    return cell;
}
- (void)tableView:(UITableView *)tv didSelectRowAtIndexPath:(NSIndexPath *)ip {
    [tv deselectRowAtIndexPath:ip animated:YES]; NSString *v = @[@"low", @"balanced", @"high"][ip.row];
    if (![v isEqualToString:[NSUserDefaults.standardUserDefaults stringForKey:@"AudioQualityKind"]]) { [NSUserDefaults.standardUserDefaults setObject:v forKey:@"AudioQualityKind"]; [(MUApplicationDelegate *)UIApplication.sharedApplication.delegate reloadPreferences]; }
    MUUpdateCheckmarks(tv, ip.section, ip.row);
}
@end
