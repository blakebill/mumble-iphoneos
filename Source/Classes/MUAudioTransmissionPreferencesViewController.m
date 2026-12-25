#import "MUAudioTransmissionPreferencesViewController.h"
#import "MUVoiceActivitySetupViewController.h"
#import "MUApplicationDelegate.h"
#import "MUInterface.h"

@implementation MUAudioTransmissionPreferencesViewController
- (id)init {
    if ((self = [super initWithStyle:UITableViewStyleInsetGrouped])) { self.title = NSLocalizedString(@"Transmission", nil); self.navigationItem.largeTitleDisplayMode = UINavigationItemLargeTitleDisplayModeNever; }
    return self;
}
- (void)viewDidLoad {
    [super viewDidLoad]; MUConfigureTable(self.tableView); self.tableView.estimatedRowHeight = 52;
    self.tableView.estimatedSectionHeaderHeight = self.tableView.estimatedSectionFooterHeight = 0;
}
- (void)viewWillAppear:(BOOL)animated { [super viewWillAppear:animated]; MUConfigureDetailTable(self, NSLocalizedString(@"Transmission", nil)); [self.tableView reloadData]; }
- (NSInteger)numberOfSectionsInTableView:(UITableView *)tv { return [[NSUserDefaults.standardUserDefaults stringForKey:@"AudioTransmitMethod"] isEqualToString:@"vad"] ? 2 : 1; }
- (NSInteger)tableView:(UITableView *)tv numberOfRowsInSection:(NSInteger)s { return s == 0 ? 3 : 1; }
- (CGFloat)tableView:(UITableView *)tv heightForRowAtIndexPath:(NSIndexPath *)ip { return UITableViewAutomaticDimension; }

- (UITableViewCell *)tableView:(UITableView *)tv cellForRowAtIndexPath:(NSIndexPath *)ip {
    UITableViewCell *cell = MUDequeueStandardCell(tv, @"AudioXmitOptionCell", UITableViewCellStyleDefault); cell.textLabel.textColor = UIColor.labelColor;
    if (ip.section == 0) {
        cell.textLabel.text = @[NSLocalizedString(@"Voice Activated", nil), NSLocalizedString(@"Push-to-talk", nil), NSLocalizedString(@"Continuous", nil)][ip.row];
        if ([[NSUserDefaults.standardUserDefaults stringForKey:@"AudioTransmitMethod"] isEqualToString:@[@"vad", @"ptt", @"continuous"][ip.row]]) cell.accessoryType = UITableViewCellAccessoryCheckmark;
    } else { cell.textLabel.text = NSLocalizedString(@"Voice Activity", nil); cell.accessoryType = UITableViewCellAccessoryDisclosureIndicator; }
    return cell;
}
- (NSString *)tableView:(UITableView *)tv titleForHeaderInSection:(NSInteger)s { return s == 0 ? NSLocalizedString(@"Method", nil) : nil; }
- (NSString *)tableView:(UITableView *)tv titleForFooterInSection:(NSInteger)s {
    if (s != 0) return nil;
    NSString *cur = [NSUserDefaults.standardUserDefaults stringForKey:@"AudioTransmitMethod"];
    return [cur isEqualToString:@"vad"] ? NSLocalizedString(@"Mumble transmits when it senses you talking. Adjust the sensitivity below.", nil)
        : [cur isEqualToString:@"ptt"] ? NSLocalizedString(@"Touch the microphone button to speak while connected to a server.", nil)
        : NSLocalizedString(@"Mumble continuously transmits all recorded audio.", nil);
}
- (void)tableView:(UITableView *)tv didSelectRowAtIndexPath:(NSIndexPath *)ip {
    [tv deselectRowAtIndexPath:ip animated:YES];
    if (ip.section == 1) { [self.navigationController pushViewController:[MUVoiceActivitySetupViewController new] animated:YES]; return; }
    NSString *prev = [NSUserDefaults.standardUserDefaults stringForKey:@"AudioTransmitMethod"], *m = @[@"vad", @"ptt", @"continuous"][ip.row];
    if ([prev isEqualToString:m]) return;
    BOOL wasVad = [prev isEqualToString:@"vad"], isVad = [m isEqualToString:@"vad"];
    [(MUApplicationDelegate *)UIApplication.sharedApplication.delegate setAudioTransmitMethod:m];
    MUUpdateCheckmarks(tv, 0, ip.row); [tv footerViewForSection:0].textLabel.text = [self tableView:tv titleForFooterInSection:0];
    if (wasVad != isVad) [tv performBatchUpdates:^{ NSIndexSet *sec = [NSIndexSet indexSetWithIndex:1]; if (isVad) [tv insertSections:sec withRowAnimation:UITableViewRowAnimationFade]; else [tv deleteSections:sec withRowAnimation:UITableViewRowAnimationFade]; } completion:nil];
}
@end
