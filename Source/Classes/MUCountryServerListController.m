// Use of this source code is governed by the BSD-style license in LICENSE.
#import "MUCountryServerListController.h"
#import "MUInterface.h"
#import "MUDatabase.h"
#import "MUFavouriteServer.h"
#import "MUFavouriteServerListController.h"
#import "MUFavouriteServerEditViewController.h"
#import "MUConnectionController.h"
#import "MUServerCell.h"
#import <stdatomic.h>

@interface MUCountryServerListController () <UISearchResultsUpdating, UITableViewDelegate, UITableViewDataSource> {
    UITableView *_tableView; NSArray *_visibleServers, *_countryServers, *_lastSearchMatches;
    NSString *_countryName, *_lastSearchTerm; UISearchController *_searchController; _Atomic(NSUInteger) _searchGeneration;
}
@end
@implementation MUCountryServerListController
- (id)initWithName:(NSString *)country serverList:(NSArray *)servers {
    if ((self = [super init])) { _countryServers = servers; _visibleServers = [servers mutableCopy]; _countryName = [country copy]; }
    return self;
}
- (UITableView *)tableView { return _tableView; }
- (void)viewDidLoad {
    [super viewDidLoad]; self.view.backgroundColor = UIColor.systemBackgroundColor;
    _tableView = [[UITableView alloc] initWithFrame:CGRectZero style:UITableViewStylePlain];
    _tableView.dataSource = self; _tableView.delegate = self; MUConfigureTable(_tableView); _tableView.estimatedRowHeight = 64;
    [self.view addSubview:_tableView]; MUPinEdges(_tableView, self.view, UIEdgeInsetsZero);
    [NSNotificationCenter.defaultCenter addObserver:self selector:@selector(keyboardFrameWillChange:) name:UIKeyboardWillChangeFrameNotification object:nil];
    _searchController = [[UISearchController alloc] initWithSearchResultsController:nil];
    _searchController.searchResultsUpdater = self; _searchController.obscuresBackgroundDuringPresentation = NO;
    self.navigationItem.searchController = _searchController; self.navigationItem.hidesSearchBarWhenScrolling = NO;
    self.navigationItem.largeTitleDisplayMode = UINavigationItemLargeTitleDisplayModeNever; self.definesPresentationContext = YES;
    [self resetSearch];
}
- (void)viewWillAppear:(BOOL)animated { [super viewWillAppear:animated]; self.title = _countryName; }
- (void)dealloc { [NSNotificationCenter.defaultCenter removeObserver:self]; }
- (void)keyboardFrameWillChange:(NSNotification *)n {
    CGRect local = [self.view convertRect:[n.userInfo[UIKeyboardFrameEndUserInfoKey] CGRectValue] fromView:nil];
    CGFloat overlap = CGRectGetMaxY(self.view.bounds) - CGRectGetMinY(local);
    if (overlap < 0 || overlap >= CGRectGetHeight(self.view.bounds)) overlap = 0;
    UIEdgeInsets insets = _tableView.contentInset; if (fabs(insets.bottom - overlap) < 0.5) return;
    insets.bottom = overlap; _tableView.contentInset = insets; _tableView.scrollIndicatorInsets = insets;
}
- (NSInteger)numberOfSectionsInTableView:(UITableView *)tv { return 1; }
- (NSInteger)tableView:(UITableView *)tv numberOfRowsInSection:(NSInteger)s { return (NSInteger)_visibleServers.count; }
- (void)tableView:(UITableView *)tv willDisplayCell:(UITableViewCell *)cell forRowAtIndexPath:(NSIndexPath *)ip {
    if ([cell isKindOfClass:MUServerCell.class]) [(MUServerCell *)cell setShowsVerifiedCertificate:[_visibleServers[(NSUInteger)ip.row][@"ca"] integerValue] > 0];
}
- (UITableViewCell *)tableView:(UITableView *)tv cellForRowAtIndexPath:(NSIndexPath *)ip {
    MUServerCell *cell = (MUServerCell *)[tv dequeueReusableCellWithIdentifier:MUServerCell.reuseIdentifier] ?: [MUServerCell new];
    NSDictionary *s = _visibleServers[(NSUInteger)ip.row];
    [cell populateFromDisplayName:s[@"name"] hostName:s[@"ip"] port:s[@"port"]]; cell.selectionStyle = UITableViewCellSelectionStyleDefault; return cell;
}
- (void)tableView:(UITableView *)tv didSelectRowAtIndexPath:(NSIndexPath *)ip {
    NSDictionary *s = _visibleServers[(NSUInteger)ip.row]; [tv deselectRowAtIndexPath:ip animated:YES];
    [MUConnectionController presentServerActionsWithName:s[@"name"] hostname:s[@"ip"] port:(NSUInteger)[s[@"port"] integerValue] fromViewController:self sourceView:[tv cellForRowAtIndexPath:ip] onAddFavourite:^{ [self presentAddAsFavouriteDialogForServer:s]; }];
}
- (void)presentAddAsFavouriteDialogForServer:(NSDictionary *)s {
    NSUInteger port = (NSUInteger)[s[@"port"] integerValue];
    MUFavouriteServer *fav = [[MUFavouriteServer alloc] initWithDisplayName:s[@"name"] hostName:s[@"ip"] port:port userName:[MUDatabase usernameForServerWithHostname:s[@"ip"] port:(NSInteger)port] password:nil];
    MUFavouriteServerEditViewController *edit = [[MUFavouriteServerEditViewController alloc] initInEditMode:NO withContentOfFavouriteServer:fav];
    edit.target = self; edit.doneAction = @selector(doneButtonClicked:); MUPresentFormSheet(self.navigationController, edit);
}
- (void)doneButtonClicked:(id)sender {
    [MUDatabase storeFavourite:[(MUFavouriteServerEditViewController *)sender copyFavouriteFromContent]];
    [self.navigationController popToRootViewControllerAnimated:NO]; [self.navigationController pushViewController:[MUFavouriteServerListController new] animated:YES];
}
- (void)resetSearch { _lastSearchTerm = nil; _lastSearchMatches = nil; _visibleServers = _countryServers; }
- (void)updateSearchResultsForSearchController:(UISearchController *)sc {
    NSString *term = [sc.searchBar.text copy] ?: @"";
    NSUInteger gen = atomic_fetch_add_explicit(&_searchGeneration, 1, memory_order_relaxed) + 1;
    if (!term.length) { [self resetSearch]; [_tableView reloadData]; return; }
    NSArray *source = (_lastSearchTerm.length && _lastSearchMatches && [term hasPrefix:_lastSearchTerm]) ? _lastSearchMatches : _countryServers;
    __weak MUCountryServerListController *ws = self;
    dispatch_async(dispatch_get_global_queue(QOS_CLASS_USER_INITIATED, 0), ^{
        NSMutableArray *matches = [NSMutableArray arrayWithCapacity:MIN(source.count, (NSUInteger)128)]; NSUInteger i = 0;
        for (NSDictionary *s in source) {
            if ((++i & 63) == 0) { MUCountryServerListController *c = ws; if (!c || atomic_load_explicit(&c->_searchGeneration, memory_order_relaxed) != gen) return; }
            NSString *name = [s[@"name"] isKindOfClass:NSString.class] ? s[@"name"] : @"", *ip = [s[@"ip"] isKindOfClass:NSString.class] ? s[@"ip"] : @"";
            if ((name.length && [name rangeOfString:term options:NSCaseInsensitiveSearch | NSDiacriticInsensitiveSearch].location != NSNotFound) ||
                (ip.length && [ip rangeOfString:term options:NSCaseInsensitiveSearch].location != NSNotFound)) [matches addObject:s];
        }
        dispatch_async(dispatch_get_main_queue(), ^{
            MUCountryServerListController *c = ws;
            if (!c || atomic_load_explicit(&c->_searchGeneration, memory_order_relaxed) != gen) return;
            c->_lastSearchTerm = term; c->_lastSearchMatches = matches; c->_visibleServers = matches; [c->_tableView reloadData];
        });
    });
}
@end
