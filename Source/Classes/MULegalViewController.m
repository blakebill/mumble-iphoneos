#import "MULegalViewController.h"
#import "MUInterface.h"

@implementation MULegalViewController { UITextView *_textView; }

static UIFont *MUScaledFont(UIFont *base, UIFontTextStyle style) {
    return [[UIFontMetrics metricsForTextStyle:style] scaledFontForFont:base];
}

static NSAttributedString *MUFormatLegalText(NSString *source) {
    NSMutableAttributedString *out = [NSMutableAttributedString new];
    UIFont *h1 = MUScaledFont([UIFont systemFontOfSize:28 weight:UIFontWeightBold], UIFontTextStyleTitle1);
    UIFont *h2 = MUScaledFont([UIFont systemFontOfSize:22 weight:UIFontWeightSemibold], UIFontTextStyleTitle2);
    UIFont *h3 = [UIFont preferredFontForTextStyle:UIFontTextStyleHeadline];
    UIFont *body = [UIFont preferredFontForTextStyle:UIFontTextStyleBody];
    UIFont *mono = MUScaledFont([UIFont monospacedSystemFontOfSize:12.5 weight:UIFontWeightRegular], UIFontTextStyleFootnote);

    NSMutableParagraphStyle *pH1 = [NSMutableParagraphStyle new]; pH1.paragraphSpacing = 8; pH1.paragraphSpacingBefore = 4;
    NSMutableParagraphStyle *pH2 = [NSMutableParagraphStyle new]; pH2.paragraphSpacing = 6; pH2.paragraphSpacingBefore = 18;
    NSMutableParagraphStyle *pH3 = [NSMutableParagraphStyle new]; pH3.paragraphSpacing = 4; pH3.paragraphSpacingBefore = 14;
    NSMutableParagraphStyle *pBody = [NSMutableParagraphStyle new]; pBody.lineSpacing = 3; pBody.paragraphSpacing = 8;
    NSMutableParagraphStyle *pMono = [NSMutableParagraphStyle new]; pMono.lineSpacing = 2; pMono.paragraphSpacing = 2;

    BOOL inCode = NO;
    NSMutableArray<NSString *> *codeLines = [NSMutableArray array];
    NSArray<NSString *> *lines = [source componentsSeparatedByCharactersInSet:NSCharacterSet.newlineCharacterSet];

    void (^flushCode)(void) = ^{
        if (!codeLines.count) return;
        NSString *block = [[codeLines componentsJoinedByString:@"\n"] stringByAppendingString:@"\n"];
        NSDictionary *attrs = @{ NSFontAttributeName: mono, NSForegroundColorAttributeName: UIColor.secondaryLabelColor, NSParagraphStyleAttributeName: pMono };
        [out appendAttributedString:[[NSAttributedString alloc] initWithString:block attributes:attrs]];
        [codeLines removeAllObjects];
    };

    for (NSString *line in lines) {
        if ([line isEqualToString:@"```"]) {
            if (inCode) { flushCode(); inCode = NO; } else { inCode = YES; }
            continue;
        }
        if (inCode) { [codeLines addObject:line]; continue; }
        NSString *trimmed = [line stringByTrimmingCharactersInSet:NSCharacterSet.whitespaceCharacterSet];
        if (!trimmed.length || [trimmed hasPrefix:@"<!--"] || [trimmed isEqualToString:@"---"]) continue;

        UIFont *font = body; UIColor *color = UIColor.labelColor; NSParagraphStyle *style = pBody; NSString *text = trimmed;
        if ([trimmed hasPrefix:@"### "]) { font = h3; style = pH3; text = [trimmed substringFromIndex:4]; }
        else if ([trimmed hasPrefix:@"## "]) { font = h2; style = pH2; text = [trimmed substringFromIndex:3]; }
        else if ([trimmed hasPrefix:@"# "]) { font = h1; style = pH1; text = [trimmed substringFromIndex:2]; }
        NSDictionary *attrs = @{ NSFontAttributeName: font, NSForegroundColorAttributeName: color, NSParagraphStyleAttributeName: style };
        [out appendAttributedString:[[NSAttributedString alloc] initWithString:[text stringByAppendingString:@"\n"] attributes:attrs]];
    }
    flushCode();
    return out;
}

- (void)viewDidLoad {
    [super viewDidLoad];
    self.title = NSLocalizedString(@"Legal", nil); self.navigationItem.largeTitleDisplayMode = UINavigationItemLargeTitleDisplayModeNever;
    self.view.backgroundColor = UIColor.systemBackgroundColor;
    _textView = [[UITextView alloc] initWithFrame:CGRectZero];
    _textView.editable = NO; _textView.selectable = YES; _textView.alwaysBounceVertical = YES;
    _textView.backgroundColor = UIColor.systemBackgroundColor;
    _textView.dataDetectorTypes = UIDataDetectorTypeLink;
    _textView.adjustsFontForContentSizeCategory = YES;
    _textView.textContainerInset = UIEdgeInsetsMake(16, 20, 28, 20);
    _textView.textContainer.lineFragmentPadding = 0;
    [self.view addSubview:_textView];
    MUPinEdges(_textView, self.view.safeAreaLayoutGuide, UIEdgeInsetsZero);
    self.navigationItem.rightBarButtonItem = [[UIBarButtonItem alloc] initWithBarButtonSystemItem:UIBarButtonSystemItemDone target:self action:@selector(doneButtonClicked:)];
    NSURL *url = [NSBundle.mainBundle URLForResource:@"Legal" withExtension:@"txt"];
    NSString *content = url ? ([NSString stringWithContentsOfURL:url encoding:NSUTF8StringEncoding error:nil] ?: @"") : @"";
    _textView.attributedText = MUFormatLegalText(content);
}
- (void)doneButtonClicked:(id)sender { [self dismissViewControllerAnimated:YES completion:nil]; }
@end
