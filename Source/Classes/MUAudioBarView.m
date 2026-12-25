#import "MUAudioBarView.h"
#import "MUInterface.h"
#import "MLClient.h"

@implementation MUAudioBarView {
    CGFloat _below, _above, _value;
    NSTimer *_timer;
    UIProgressView *_progress;
    UILabel *_levelLabel;
}
- (id)initWithFrame:(CGRect)frame {
    if ((self = [super initWithFrame:frame])) {
        _value = 0.5f; self.backgroundColor = UIColor.clearColor;
        self.directionalLayoutMargins = NSDirectionalEdgeInsetsMake(16, 20, 16, 20); self.preservesSuperviewLayoutMargins = YES;
        _levelLabel = MUMakeLabel(0, NSTextAlignmentNatural, UIColor.secondaryLabelColor, NO);
        _levelLabel.font = [UIFont preferredFontForTextStyle:UIFontTextStyleCaption1]; _levelLabel.adjustsFontForContentSizeCategory = YES; _levelLabel.accessibilityElementsHidden = YES;
        _progress = [[UIProgressView alloc] initWithProgressViewStyle:UIProgressViewStyleDefault];
        _progress.isAccessibilityElement = YES; _progress.accessibilityLabel = NSLocalizedString(@"Microphone Level", nil);
        UIStackView *stack = [[UIStackView alloc] initWithArrangedSubviews:@[_levelLabel, _progress]];
        stack.axis = UILayoutConstraintAxisVertical; stack.spacing = 12; stack.translatesAutoresizingMaskIntoConstraints = NO; [self addSubview:stack];
        [NSLayoutConstraint activateConstraints:@[[stack.leadingAnchor constraintEqualToAnchor:self.layoutMarginsGuide.leadingAnchor], [stack.trailingAnchor constraintEqualToAnchor:self.layoutMarginsGuide.trailingAnchor], [stack.topAnchor constraintEqualToAnchor:self.topAnchor constant:16], [stack.bottomAnchor constraintEqualToAnchor:self.bottomAnchor constant:-16]]];
        for (NSNotificationName n in @[UIApplicationDidEnterBackgroundNotification, UIApplicationDidBecomeActiveNotification]) [NSNotificationCenter.defaultCenter addObserver:self selector:@selector(updateMetering) name:n object:nil];
    }
    return self;
}
- (void)dealloc { if (_timer) [MLAudio.sharedAudio endMetering]; [_timer invalidate]; [NSNotificationCenter.defaultCenter removeObserver:self]; }
- (void)didMoveToWindow { [super didMoveToWindow]; [self updateMetering]; }
- (void)setHidden:(BOOL)hidden { [super setHidden:hidden]; [self updateMetering]; }
- (void)updateMetering {
    BOOL visible = self.window && !self.hidden && UIApplication.sharedApplication.applicationState != UIApplicationStateBackground;
    if (!visible) { if (_timer) [MLAudio.sharedAudio endMetering]; [_timer invalidate]; _timer = nil; }
    else if (!_timer) {
        [MLAudio.sharedAudio beginMetering]; __weak MUAudioBarView *ws = self;
        _timer = [NSTimer timerWithTimeInterval:1.0 / 20 repeats:YES block:^(NSTimer *t) { [ws tickTock]; }];
        _timer.tolerance = .015; [NSRunLoop.mainRunLoop addTimer:_timer forMode:NSRunLoopCommonModes]; [self tickTock];
    } else [MLAudio.sharedAudio resumeIfNeeded];
}
- (void)tickTock {
    CGFloat prev = _value, below = [NSUserDefaults.standardUserDefaults floatForKey:@"AudioVADBelow"], above = [NSUserDefaults.standardUserDefaults floatForKey:@"AudioVADAbove"];
    BOOL changed = _below != below || _above != above; _below = below; _above = above;
    MLAudio *a = MLAudio.sharedAudio; MLAudioSettings s; [a readAudioSettings:&s];
    _value = MIN(1, MAX(0, (s.enablePreprocessor && s.vadKind == MLVADKindSignalToNoise) ? [a speechProbablity] : ([a peakCleanMic] + 96.0) / 96.0));
    if (changed || fabs(_value - prev) * self.bounds.size.width >= 1 || !_levelLabel.text.length) {
        NSString *st = _value >= _above ? NSLocalizedString(@"Speech Detected", nil) : _value < _below ? NSLocalizedString(@"Below Silence Threshold", nil) : NSLocalizedString(@"Detecting Speech", nil);
        _progress.progress = _value; _progress.progressTintColor = _value >= _above ? UIColor.systemGreenColor : _value < _below ? UIColor.systemRedColor : UIColor.systemOrangeColor;
        _progress.accessibilityValue = [NSString stringWithFormat:@"%@, %.0f%%", st, _value * 100]; _levelLabel.text = st;
    }
}
@end
