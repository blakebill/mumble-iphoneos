#import "MUAboutViewController.h"
#import "MULegalViewController.h"
#import "MUInterface.h"

@implementation MUAboutViewController
- (id)init { return [super initWithStyle:UITableViewStyleInsetGrouped]; }
- (void)viewDidLoad { [super viewDidLoad]; self.title = NSLocalizedString(@"About", nil); MUConfigureTable(self.tableView); }
- (void)viewWillAppear:(BOOL)animated { [super viewWillAppear:animated]; [self.tableView deselectRowAtIndexPath:self.tableView.indexPathForSelectedRow animated:animated]; }
- (NSInteger)numberOfSectionsInTableView:(UITableView *)tv { return 2; }
- (NSInteger)tableView:(UITableView *)tv numberOfRowsInSection:(NSInteger)s { return s == 0 ? 1 : 4; }
- (UITableViewCell *)tableView:(UITableView *)tv cellForRowAtIndexPath:(NSIndexPath *)ip {
    UITableViewCell *cell = [tv dequeueReusableCellWithIdentifier:@"aboutItem"] ?: [[UITableViewCell alloc] initWithStyle:UITableViewCellStyleDefault reuseIdentifier:@"aboutItem"];
    UIListContentConfiguration *c = ip.section == 0 ? [UIListContentConfiguration subtitleCellConfiguration] : [UIListContentConfiguration cellConfiguration];
    if (ip.section == 0) {
        c.text = [NSBundle.mainBundle objectForInfoDictionaryKey:@"CFBundleDisplayName"]; c.textProperties.font = [UIFont preferredFontForTextStyle:UIFontTextStyleTitle1];
        c.secondaryText = [NSString stringWithFormat:@"%@\n%@", [NSBundle.mainBundle objectForInfoDictionaryKey:@"CFBundleShortVersionString"], NSLocalizedString(@"Low latency, high quality voice chat", nil)];
        c.secondaryTextProperties.numberOfLines = 0; c.secondaryTextProperties.color = UIColor.secondaryLabelColor;
        cell.selectionStyle = UITableViewCellSelectionStyleNone; cell.accessoryType = UITableViewCellAccessoryNone;
    } else {
        c.text = @[NSLocalizedString(@"Website", nil), NSLocalizedString(@"Legal", nil), NSLocalizedString(@"Support", nil), NSLocalizedString(@"Privacy Policy", nil)][ip.row];
        c.image = [UIImage systemImageNamed:@[@"globe", @"doc.text", @"questionmark.circle", @"hand.raised"][ip.row]];
        c.imageProperties.tintColor = UIColor.labelColor; c.imageProperties.reservedLayoutSize = CGSizeMake(28, 28);
        cell.selectionStyle = UITableViewCellSelectionStyleDefault; cell.accessoryType = UITableViewCellAccessoryDisclosureIndicator;
    }
    cell.contentConfiguration = c; return cell;
}
- (void)tableView:(UITableView *)tv didSelectRowAtIndexPath:(NSIndexPath *)ip {
    [tv deselectRowAtIndexPath:ip animated:YES]; if (ip.section != 1) return;
    if (ip.row == 1) [self presentViewController:[[UINavigationController alloc] initWithRootViewController:[MULegalViewController new]] animated:YES completion:nil];
    else [UIApplication.sharedApplication openURL:[NSURL URLWithString:@[@"https://github.com/blakebill/mumble-iphoneos", @"", @"https://github.com/blakebill/mumble-iphoneos/issues", @"https://rubycore.pages.dev/en/mumble/privacy/"][ip.row]] options:@{} completionHandler:nil];
}
@end
