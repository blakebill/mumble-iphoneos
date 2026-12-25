#import "MUCertificateCreationProgressView.h"
#import "MUInterface.h"

@implementation MUCertificateCreationProgressView { NSString *_identityName, *_emailAddress; }
- (id)initWithName:(NSString *)name email:(NSString *)email { if ((self = [super init])) { _identityName = [name copy]; _emailAddress = [email copy]; } return self; }
- (void)viewDidLoad {
    [super viewDidLoad];
    self.title = NSLocalizedString(@"Generating Certificate", nil); self.navigationItem.largeTitleDisplayMode = UINavigationItemLargeTitleDisplayModeNever;
    self.navigationItem.hidesBackButton = YES; self.view.backgroundColor = UIColor.systemGroupedBackgroundColor;
    UIImageView *sym = [[UIImageView alloc] initWithImage:[UIImage systemImageNamed:@"person.crop.circle.badge.checkmark"]];
    sym.contentMode = UIViewContentModeScaleAspectFit; sym.tintColor = UIColor.systemBlueColor; sym.accessibilityElementsHidden = YES;
    UIActivityIndicatorView *act = [[UIActivityIndicatorView alloc] initWithActivityIndicatorStyle:UIActivityIndicatorViewStyleLarge]; [act startAnimating];
    UILabel *name = MUMakeLabel(0, NSTextAlignmentCenter, UIColor.labelColor, NO), *email = MUMakeLabel(0, NSTextAlignmentCenter, UIColor.secondaryLabelColor, !_emailAddress.length), *status = MUMakeLabel(0, NSTextAlignmentCenter, UIColor.secondaryLabelColor, NO);
    name.text = _identityName; email.text = _emailAddress; status.text = NSLocalizedString(@"Please Wait...", nil);
    for (UILabel *l in @[name, email, status]) { l.font = [UIFont preferredFontForTextStyle:l == name ? UIFontTextStyleHeadline : UIFontTextStyleBody]; l.adjustsFontForContentSizeCategory = YES; }
    UIStackView *stack = [[UIStackView alloc] initWithArrangedSubviews:@[sym, name, email, act, status]];
    stack.axis = UILayoutConstraintAxisVertical; stack.alignment = UIStackViewAlignmentCenter; stack.spacing = 20; stack.translatesAutoresizingMaskIntoConstraints = NO;
    UIScrollView *scroll = [UIScrollView new]; [self.view addSubview:scroll]; [scroll addSubview:stack]; MUPinEdges(scroll, self.view.safeAreaLayoutGuide, UIEdgeInsetsZero);
    NSLayoutConstraint *cy = [stack.centerYAnchor constraintEqualToAnchor:scroll.frameLayoutGuide.centerYAnchor]; cy.priority = UILayoutPriorityDefaultHigh;
    [NSLayoutConstraint activateConstraints:@[
        [stack.leadingAnchor constraintEqualToAnchor:scroll.contentLayoutGuide.leadingAnchor constant:24], [stack.trailingAnchor constraintEqualToAnchor:scroll.contentLayoutGuide.trailingAnchor constant:-24],
        [stack.widthAnchor constraintEqualToAnchor:scroll.frameLayoutGuide.widthAnchor constant:-48], [stack.topAnchor constraintGreaterThanOrEqualToAnchor:scroll.contentLayoutGuide.topAnchor constant:24],
        [stack.bottomAnchor constraintEqualToAnchor:scroll.contentLayoutGuide.bottomAnchor constant:-24], cy,
        [sym.widthAnchor constraintEqualToConstant:80], [sym.heightAnchor constraintEqualToConstant:80],
        [name.widthAnchor constraintEqualToAnchor:stack.widthAnchor], [email.widthAnchor constraintEqualToAnchor:stack.widthAnchor], [status.widthAnchor constraintEqualToAnchor:stack.widthAnchor]
    ]];
}
@end
