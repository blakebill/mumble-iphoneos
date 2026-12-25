// Use of this source code is governed by the BSD-style license in LICENSE.
#import "MUServerTableViewCell.h"
@implementation MUServerTableViewCell
- (id)initWithReuseIdentifier:(NSString *)identifier { return [super initWithStyle:UITableViewCellStyleDefault reuseIdentifier:identifier]; }
- (void)layoutSubviews {
    [super layoutSubviews];
    CGFloat lead = _channelRow ? 16 : ((UIListContentConfiguration *)self.contentConfiguration).directionalLayoutMargins.leading + 48;
    UIEdgeInsets s = self.safeAreaInsets;
    UIEdgeInsets inset = self.effectiveUserInterfaceLayoutDirection == UIUserInterfaceLayoutDirectionRightToLeft ? UIEdgeInsetsMake(0, s.left + 16, 0, s.right + lead) : UIEdgeInsetsMake(0, s.left + lead, 0, s.right + 16);
    if (!UIEdgeInsetsEqualToEdgeInsets(self.separatorInset, inset)) self.separatorInset = inset;
}
@end
