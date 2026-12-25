// Use of this source code is governed by the BSD-style license in LICENSE.
#import "MUInterface.h"
#import "MUPublicServerList.h"
#import "MUPublicServerListController.h"
#import "MUCountryServerListController.h"
@implementation MUPublicServerListController { MUPublicServerList *_serverList; }
- (id)init { if ((self = [super initWithStyle:UITableViewStyleInsetGrouped])) _serverList = [MUPublicServerList new]; return self; }
- (void)dealloc { [NSNotificationCenter.defaultCenter removeObserver:self name:MUPublicServerListDidUpdateNotification object:nil]; }
- (void)viewWillAppear:(BOOL)animated {
    [super viewWillAppear:animated];
    MUConfigureDetailTable(self, NSLocalizedString(@"Public Servers", nil));
    [NSNotificationCenter.defaultCenter removeObserver:self name:MUPublicServerListDidUpdateNotification object:nil];
    [NSNotificationCenter.defaultCenter addObserver:self selector:@selector(serverListDidUpdate:) name:MUPublicServerListDidUpdateNotification object:nil];
    if (!_serverList.isParsed) {
        UIActivityIndicatorView *s = [[UIActivityIndicatorView alloc] initWithActivityIndicatorStyle:UIActivityIndicatorViewStyleMedium];
        self.navigationItem.rightBarButtonItem = [[UIBarButtonItem alloc] initWithCustomView:s]; [s startAnimating];
    }
}
- (void)viewDidAppear:(BOOL)animated { [super viewDidAppear:animated]; [[MUPublicServerListFetcher new] attemptUpdate]; [self reloadServerList]; }
- (void)viewDidDisappear:(BOOL)animated {
    [super viewDidDisappear:animated];
    if (self.isMovingFromParentViewController || self.isBeingDismissed) [NSNotificationCenter.defaultCenter removeObserver:self name:MUPublicServerListDidUpdateNotification object:nil];
}
- (void)reloadServerList { if (!_serverList.isParsed) [_serverList parse]; self.navigationItem.rightBarButtonItem = nil; [self.tableView reloadData]; }
- (void)serverListDidUpdate:(NSNotification *)n { [_serverList invalidate]; [self reloadServerList]; }
- (NSInteger)numberOfSectionsInTableView:(UITableView *)tv { return _serverList.numberOfContinents; }
- (NSString *)tableView:(UITableView *)tv titleForHeaderInSection:(NSInteger)s { return [_serverList continentNameAtIndex:s]; }
- (NSInteger)tableView:(UITableView *)tv numberOfRowsInSection:(NSInteger)s { return [_serverList numberOfCountriesAtContinentIndex:s]; }
- (CGFloat)tableView:(UITableView *)tv heightForRowAtIndexPath:(NSIndexPath *)ip { return UITableViewAutomaticDimension; }
- (UITableViewCell *)tableView:(UITableView *)tv cellForRowAtIndexPath:(NSIndexPath *)ip {
    UITableViewCell *cell = MUDequeueStandardCell(tv, @"countryItem", UITableViewCellStyleSubtitle);
    NSDictionary *info = [_serverList countryAtIndexPath:ip]; NSUInteger n = [info[@"servers"] count];
    cell.accessoryType = UITableViewCellAccessoryDisclosureIndicator; cell.textLabel.text = info[@"name"];
    cell.detailTextLabel.text = [NSString stringWithFormat:@"%lu %@", (unsigned long)n, n > 1 ? @"servers" : @"server"];
    return cell;
}
- (void)tableView:(UITableView *)tv didSelectRowAtIndexPath:(NSIndexPath *)ip {
    NSDictionary *info = [_serverList countryAtIndexPath:ip];
    [self.navigationController pushViewController:[[MUCountryServerListController alloc] initWithName:info[@"name"] serverList:info[@"servers"]] animated:YES];
}
@end
