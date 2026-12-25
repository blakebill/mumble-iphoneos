// Use of this source code is governed by the BSD-style license in LICENSE.
#import "MUMessageAttachmentViewController.h"
#import "MUImageViewController.h"
#import "MUImage.h"
#import "MUInterface.h"
@implementation MUMessageAttachmentViewController { NSArray *_links, *_images; MUImageLoader _imageLoader; NSUInteger _imageCount; }
- (id)initWithImages:(NSArray *)images andLinks:(NSArray *)links imageCount:(NSUInteger)count imageLoader:(MUImageLoader)loader {
    if ((self = [super initWithStyle:UITableViewStyleInsetGrouped])) { _images = images; _links = links; _imageLoader = [loader copy]; _imageCount = count; }
    return self;
}
- (void)viewWillAppear:(BOOL)animated { [super viewWillAppear:animated]; MUConfigureDetailTable(self, NSLocalizedString(@"Attachments", nil)); }
- (NSInteger)numberOfSectionsInTableView:(UITableView *)tv { return _imageCount > 0 ? 2 : 1; }
- (NSInteger)tableView:(UITableView *)tv numberOfRowsInSection:(NSInteger)s { return (_imageCount > 0 && s == 0) ? 1 : _links.count; }
- (NSString *)tableView:(UITableView *)tv titleForHeaderInSection:(NSInteger)s { return (_imageCount > 0 && s == 0) ? NSLocalizedString(@"Images", nil) : NSLocalizedString(@"Links", nil); }
- (UITableViewCell *)tableView:(UITableView *)tv cellForRowAtIndexPath:(NSIndexPath *)path {
    UITableViewCell *cell = MUDequeueStandardCell(tv, @"Cell", UITableViewCellStyleSubtitle);
    if (_imageCount > 0 && path.section == 0) {
        UIImage *img = _images.firstObject;
        cell.imageView.image = img ? [MUImage tableViewCellImageFromImage:img] : [UIImage systemImageNamed:@"photo.on.rectangle"];
        cell.textLabel.text = NSLocalizedString(@"Images", nil);
        cell.detailTextLabel.text = _imageCount > 1 ? [NSString stringWithFormat:NSLocalizedString(@"%lu images", nil), (unsigned long)_imageCount] : NSLocalizedString(@"1 image", nil);
        cell.accessoryType = UITableViewCellAccessoryDisclosureIndicator;
    } else {
        cell.imageView.image = nil; NSString *urlStr = _links[path.row];
        cell.textLabel.text = [NSURL URLWithString:urlStr].host; cell.detailTextLabel.text = urlStr;
    }
    return cell;
}
- (void)tableView:(UITableView *)tv didSelectRowAtIndexPath:(NSIndexPath *)path {
    if (_imageCount > 0 && path.section == 0) [self.navigationController pushViewController:(_imageLoader ? [[MUImageViewController alloc] initWithImageLoader:_imageLoader] : [[MUImageViewController alloc] initWithImages:_images]) animated:YES];
    else if ((NSUInteger)path.row < _links.count) { NSURL *u = [NSURL URLWithString:_links[(NSUInteger)path.row]]; if (u) [UIApplication.sharedApplication openURL:u options:@{} completionHandler:nil]; }
    [tv deselectRowAtIndexPath:path animated:YES];
}
@end
