// Use of this source code is governed by the BSD-style license in LICENSE.
@import UIKit;
#import "MUImageViewController.h"
@interface MUMessageAttachmentViewController : UITableViewController
- (id)initWithImages:(NSArray *)images andLinks:(NSArray *)links imageCount:(NSUInteger)count imageLoader:(MUImageLoader)loader;
@end
