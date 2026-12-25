#import "MUInterface.h"
#import "MUFavouriteServerListController.h"
#import "MUDatabase.h"
#import "MUFavouriteServer.h"
#import "MUFavouriteServerEditViewController.h"
#import "MUConnectionController.h"
#import "MUServerCell.h"

@implementation MUFavouriteServerListController {
    NSMutableArray *_favouriteServers;
    NSUInteger _loadGeneration;
}
- (id)init { if ((self = [super init])) _favouriteServers = [NSMutableArray array]; return self; }
- (void)viewWillAppear:(BOOL)animated {
    [super viewWillAppear:animated]; MUConfigureDetailTable(self, NSLocalizedString(@"Favourite Servers", nil));
    self.navigationItem.rightBarButtonItem = [[UIBarButtonItem alloc] initWithBarButtonSystemItem:UIBarButtonSystemItemAdd target:self action:@selector(addButtonClicked:)];
    [self reloadFavourites];
}
- (void)reloadFavourites {
    NSUInteger gen = ++_loadGeneration; __weak MUFavouriteServerListController *ws = self;
    dispatch_async(dispatch_get_global_queue(QOS_CLASS_USER_INITIATED, 0), ^{
        NSMutableArray *s = [MUDatabase fetchAllFavourites]; [s sortUsingSelector:@selector(compare:)];
        dispatch_async(dispatch_get_main_queue(), ^{
            MUFavouriteServerListController *c = ws; if (!c || gen != c->_loadGeneration) return;
            c->_favouriteServers = s; [c.tableView reloadData];
        });
    });
}
- (NSInteger)numberOfSectionsInTableView:(UITableView *)tv { return 1; }
- (NSInteger)tableView:(UITableView *)tv numberOfRowsInSection:(NSInteger)s { return _favouriteServers.count; }
- (BOOL)tableView:(UITableView *)tv canEditRowAtIndexPath:(NSIndexPath *)ip { return YES; }
- (UITableViewCell *)tableView:(UITableView *)tv cellForRowAtIndexPath:(NSIndexPath *)ip {
    MUServerCell *cell = (MUServerCell *)[tv dequeueReusableCellWithIdentifier:MUServerCell.reuseIdentifier] ?: [MUServerCell new];
    [cell populateFromFavouriteServer:_favouriteServers[ip.row]]; cell.selectionStyle = UITableViewCellSelectionStyleDefault; return cell;
}
- (void)tableView:(UITableView *)tv commitEditingStyle:(UITableViewCellEditingStyle)style forRowAtIndexPath:(NSIndexPath *)ip { if (style == UITableViewCellEditingStyleDelete) [self deleteFavouriteAtIndexPath:ip]; }

- (void)tableView:(UITableView *)tv didSelectRowAtIndexPath:(NSIndexPath *)ip {
    MUFavouriteServer *fav = _favouriteServers[ip.row]; [tv deselectRowAtIndexPath:ip animated:YES];
    UIAlertController *sheet = [UIAlertController alertControllerWithTitle:fav.displayName message:nil preferredStyle:UIAlertControllerStyleActionSheet];
    MUConfigureServerActionSheet(sheet, [tv cellForRowAtIndexPath:ip] ?: self.view);
    [sheet addAction:[UIAlertAction actionWithTitle:NSLocalizedString(@"Cancel", nil) style:UIAlertActionStyleCancel handler:nil]];
    [sheet addAction:[UIAlertAction actionWithTitle:NSLocalizedString(@"Delete", nil) style:UIAlertActionStyleDestructive handler:^(UIAlertAction *a) {
        MUShowConfirmAlert(self, NSLocalizedString(@"Delete Favourite", nil), NSLocalizedString(@"Are you sure you want to delete this favourite server?", nil), NSLocalizedString(@"No", nil), NSLocalizedString(@"Yes", nil), UIAlertActionStyleDefault, ^{ [self deleteFavouriteAtIndexPath:ip]; });
    }]];
    [sheet addAction:[UIAlertAction actionWithTitle:NSLocalizedString(@"Edit", nil) style:UIAlertActionStyleDefault handler:^(UIAlertAction *a) { [self presentFavouriteEditorInEditMode:YES server:fav]; }]];
    [sheet addAction:[UIAlertAction actionWithTitle:NSLocalizedString(@"Connect", nil) style:UIAlertActionStyleDefault handler:^(UIAlertAction *a) { [MUConnectionController.sharedController connectToFavouriteServer:fav withParentViewController:self]; }]];
    [self presentViewController:sheet animated:YES completion:nil];
}

- (void)deleteFavouriteAtIndexPath:(NSIndexPath *)ip {
    MUFavouriteServer *fav = _favouriteServers[ip.row]; [_favouriteServers removeObjectAtIndex:ip.row];
    [self.tableView deleteRowsAtIndexPaths:@[ip] withRowAnimation:UITableViewRowAnimationAutomatic]; ++_loadGeneration;
    dispatch_async(dispatch_get_global_queue(QOS_CLASS_USER_INITIATED, 0), ^{ [MUDatabase deleteFavourite:fav]; });
}
- (void)presentFavouriteEditorInEditMode:(BOOL)edit server:(MUFavouriteServer *)fav {
    MUFavouriteServerEditViewController *vc = [[MUFavouriteServerEditViewController alloc] initInEditMode:edit withContentOfFavouriteServer:fav];
    vc.target = self; vc.doneAction = @selector(doneButtonClicked:); MUPresentFormSheet(self.navigationController, vc);
}
- (void)presentNewFavouriteDialog { [self presentFavouriteEditorInEditMode:NO server:nil]; }
- (void)presentEditDialogForFavourite:(MUFavouriteServer *)fav { [self presentFavouriteEditorInEditMode:YES server:fav]; }
- (void)addButtonClicked:(id)sender { [self presentNewFavouriteDialog]; }
- (void)doneButtonClicked:(id)sender {
    MUFavouriteServer *srv = [(MUFavouriteServerEditViewController *)sender copyFavouriteFromContent]; __weak MUFavouriteServerListController *ws = self;
    dispatch_async(dispatch_get_global_queue(QOS_CLASS_USER_INITIATED, 0), ^{ [MUDatabase storeFavourite:srv]; dispatch_async(dispatch_get_main_queue(), ^{ [ws reloadFavourites]; }); });
}
@end
