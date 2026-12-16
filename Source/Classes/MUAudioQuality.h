#import "MLClient.h"

typedef struct {
    int bitrate;
    int frames;
} MUAudioQuality;

static inline NSArray<NSString *> *MUQualityKinds(void) {
    return @[@"low", @"balanced", @"high", @"veryHigh", @"ultra", @"custom"];
}

static inline NSString *MUSelectedQualityKind(void) {
    NSString *kind = [NSUserDefaults.standardUserDefaults stringForKey:@"AudioQualityKind"];
    return [MUQualityKinds() containsObject:kind ?: @""] ? kind : @"balanced";
}

static inline NSString *MUQualityTitle(NSString *kind) {
    if ([kind isEqualToString:@"low"]) return NSLocalizedString(@"Low", nil);
    if ([kind isEqualToString:@"high"]) return NSLocalizedString(@"High", nil);
    if ([kind isEqualToString:@"veryHigh"]) return NSLocalizedString(@"Very High", nil);
    if ([kind isEqualToString:@"ultra"]) return NSLocalizedString(@"Ultra", nil);
    if ([kind isEqualToString:@"custom"]) return NSLocalizedString(@"Custom", nil);
    return NSLocalizedString(@"Balanced", nil);
}

static inline NSArray<NSNumber *> *MUCustomBitrates(int frames) {
    NSArray<NSNumber *> *rates = @[@24, @32, @48, @64, @80, @96, @112, @128, @160, @192, @224, @256, @320];
    int maximum = [MLAudio maximumTargetBitrateForAudioPerPacket:frames] / 1000;
    NSUInteger count = rates.count;
    while (count > 1 && rates[count - 1].intValue > maximum) count--;
    return [rates subarrayWithRange:NSMakeRange(0, count)];
}

static inline MUAudioQuality MUQualityForKind(NSString *kind) {
    if ([kind isEqualToString:@"low"]) return (MUAudioQuality){24000, 4};
    if ([kind isEqualToString:@"high"]) return (MUAudioQuality){96000, 2};
    if ([kind isEqualToString:@"veryHigh"]) return (MUAudioQuality){128000, 2};
    if ([kind isEqualToString:@"ultra"]) return (MUAudioQuality){192000, 2};
    if (![kind isEqualToString:@"custom"]) return (MUAudioQuality){48000, 2};

    NSUserDefaults *defaults = NSUserDefaults.standardUserDefaults;
    NSInteger duration = [defaults integerForKey:@"AudioQualityCustomAudioPerPacket"];
    int frames = duration == 1 || duration == 4 || duration == 6 ? (int)duration : 2;
    NSInteger requested = [defaults integerForKey:@"AudioQualityCustomBitrate"];
    NSArray<NSNumber *> *rates = MUCustomBitrates(frames);
    int bitrate = rates.firstObject.intValue * 1000;
    for (NSNumber *rate in rates) {
        int next = rate.intValue * 1000;
        if (requested < (bitrate + next) / 2) break;
        bitrate = next;
    }
    return (MUAudioQuality){bitrate, frames};
}
