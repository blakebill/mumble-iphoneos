#import "MUAudioBarView.h"
#import "MUAudioBarViewCell.h"
#import "MUInterface.h"

@implementation MUAudioBarViewCell
- (id)initWithStyle:(UITableViewCellStyle)style reuseIdentifier:(NSString *)reuseIdentifier {
    if ((self = [super initWithStyle:style reuseIdentifier:reuseIdentifier])) {
        MUAudioBarView *meter = [[MUAudioBarView alloc] initWithFrame:CGRectZero];
        [self.contentView addSubview:meter]; MUPinEdges(meter, self.contentView, UIEdgeInsetsZero);
        [self.contentView.heightAnchor constraintGreaterThanOrEqualToConstant:72].active = YES;
    }
    return self;
}
@end
