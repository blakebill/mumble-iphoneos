// Copyright 2009-2026 The 'Mumble for iOS' Developers. All rights reserved.
// Use of this source code is governed by a BSD-style
// license that can be found in the LICENSE file.
//
// Third-party open-source attributions (see Resources/Legal.html):
// - Bundled `TextSpeckle.png` particle sprite and `CAEmitterLayer` spoiler parameters adapted from
//   SpoilerViewExample (https://github.com/artemnovichkov/SpoilerViewExample),
//   Copyright (c) 2023 Artem Novichkov, licensed under the MIT License.
// - 9-slice stretchable bubble transition (`ChatMessageBackground`) and word-segmented dust reveal
//   choreography (`InvisibleInkDustNode`) adapted with attribution from Telegram for iOS
//   (https://github.com/TelegramMessenger/Telegram-iOS), Copyright (c) Telegram Messenger Inc.

#import "MUMessageBubbleTableViewCell.h"
#import <QuartzCore/QuartzCore.h>
#import <objc/message.h>
#import <dlfcn.h>
#import <arpa/inet.h>

static const CGFloat MUMessageInset = 12.0;
static const CGFloat MUMessagePaddingH = 12.0;
static const CGFloat MUMessagePaddingV = 7.5;
static const CGFloat MUMessageTailWidth = 6.0;
static const CGFloat MUMessageTailDrop = 1.5;
static const CGFloat MURichLinkCardHeight = 62.0;

static inline void MUConfigureProMotionAnimation(CAAnimation *anim) {
    anim.preferredFrameRateRange = CAFrameRateRangeMake(80.0f, 120.0f, 120.0f);
}

static CASpringAnimation *MUTelegramCellSpringAnimation(NSString *keyPath,
                                                        CGFloat mass,
                                                        CGFloat stiffness,
                                                        CGFloat damping,
                                                        CFTimeInterval targetDuration) {
    CASpringAnimation *spring = [CASpringAnimation animationWithKeyPath:keyPath];
    spring.mass = mass;
    spring.stiffness = stiffness;
    spring.damping = damping;
    spring.initialVelocity = 0.0;
    CFTimeInterval safeTarget = MAX(0.04, targetDuration);
    CFTimeInterval naturalSettling = spring.settlingDuration > 0.01 ? spring.settlingDuration : safeTarget;
    spring.duration = naturalSettling;
    spring.speed = (float)(naturalSettling / safeTarget);
    MUConfigureProMotionAnimation(spring);
    return spring;
}

@implementation MUMessageCellConfiguration
@end

// Emits an identical 9-segment Bezier topology whether tailed or grouped-tailless,
// modeled after Telegram-iOS's fluid continuous bubble + corner tail silhouette.
static UIBezierPath *MUMessageBubblePathWithCluster(CGSize size, BOOL rightSide, BOOL groupedTop, BOOL groupedBottom) {
    CGFloat left = MUMessageTailWidth;
    CGFloat right = MAX(left + 8.0, size.width - MUMessageTailWidth);
    CGFloat height = MAX(8.0, size.height - (groupedBottom ? 0.0 : MUMessageTailDrop));
    CGFloat tailBottom = height + MUMessageTailDrop;

    CGFloat rOuter = MIN(17.0, MIN((right - left) * 0.5, height * 0.5));
    CGFloat rInnerTop = groupedTop ? MIN(5.5, rOuter) : rOuter;
    CGFloat rInnerBot = groupedBottom ? MIN(5.5, rOuter) : rOuter;
    CGFloat k = 0.55228475;

    UIBezierPath *path = [UIBezierPath bezierPath];
    [path moveToPoint:CGPointMake(left + rOuter, 0)];
    [path addLineToPoint:CGPointMake(right - rInnerTop, 0)];
    [path addCurveToPoint:CGPointMake(right, rInnerTop)
            controlPoint1:CGPointMake(right - rInnerTop * (1.0 - k), 0)
            controlPoint2:CGPointMake(right, rInnerTop * (1.0 - k))];

    if (!groupedBottom) {
        CGFloat tailStart = MAX(rInnerTop, height - 13.0);
        [path addLineToPoint:CGPointMake(right, tailStart)];
        [path addCurveToPoint:CGPointMake(right + MUMessageTailWidth, tailBottom - 0.5)
                controlPoint1:CGPointMake(right, height - 3.2)
                controlPoint2:CGPointMake(right + 2.2, tailBottom - 1.2)];
        [path addCurveToPoint:CGPointMake(right - 8.5, height - 2.2)
                controlPoint1:CGPointMake(right + 1.2, tailBottom + 0.6)
                controlPoint2:CGPointMake(right - 4.2, height + 0.6)];
        [path addCurveToPoint:CGPointMake(right - rOuter, height)
                controlPoint1:CGPointMake(right - 11.5, height - 0.3)
                controlPoint2:CGPointMake(right - rOuter + 3.2, height)];
    } else {
        [path addLineToPoint:CGPointMake(right, height - rInnerBot)];
        [path addCurveToPoint:CGPointMake(right, height - rInnerBot * 0.55)
                controlPoint1:CGPointMake(right, height - rInnerBot * 0.85)
                controlPoint2:CGPointMake(right, height - rInnerBot * 0.70)];
        [path addCurveToPoint:CGPointMake(right - rInnerBot * 0.45, height)
                controlPoint1:CGPointMake(right, height - rInnerBot * 0.20)
                controlPoint2:CGPointMake(right - rInnerBot * 0.20, height)];
        [path addCurveToPoint:CGPointMake(right - rInnerBot, height)
                controlPoint1:CGPointMake(right - rInnerBot * 0.65, height)
                controlPoint2:CGPointMake(right - rInnerBot * 0.85, height)];
    }

    [path addLineToPoint:CGPointMake(left + rOuter, height)];
    [path addCurveToPoint:CGPointMake(left, height - rOuter)
            controlPoint1:CGPointMake(left + rOuter * (1.0 - k), height)
            controlPoint2:CGPointMake(left, height - rOuter * (1.0 - k))];
    [path addLineToPoint:CGPointMake(left, rOuter)];
    [path addCurveToPoint:CGPointMake(left + rOuter, 0)
            controlPoint1:CGPointMake(left, rOuter * (1.0 - k))
            controlPoint2:CGPointMake(left + rOuter * (1.0 - k), 0)];
    [path closePath];

    if (!rightSide) {
        [path applyTransform:CGAffineTransformMake(-1, 0, 0, 1, size.width, 0)];
    }
    return path;
}

static BOOL MUCharacterSequenceIsEmoji(NSString *cluster) {
    if (!cluster.length) return NO;
    const UTF32Char *scalars = NULL;
    NSData *utf32 = [cluster dataUsingEncoding:NSUTF32LittleEndianStringEncoding];
    if (!utf32.length) return NO;
    scalars = (const UTF32Char *)utf32.bytes;
    NSUInteger count = utf32.length / sizeof(UTF32Char);
    BOOL hasEmojiScalar = NO;
    for (NSUInteger i = 0; i < count; i++) {
        UTF32Char c = scalars[i];
        if ((c >= 0x1F300 && c <= 0x1FAFF) ||
            (c >= 0x1F1E6 && c <= 0x1F1FF) ||
            (c >= 0x2600 && c <= 0x27BF) ||
            (c >= 0x1F000 && c <= 0x1F02F) ||
            (c >= 0x1F600 && c <= 0x1F64F) ||
            (c >= 0x1F680 && c <= 0x1F6FF) ||
            (c >= 0x1F900 && c <= 0x1F9FF) ||
            c == 0x20E3 || c == 0xFE0F || c == 0x2764 || c == 0x2728 ||
            c == 0x2B50 || c == 0x231A || c == 0x231B || c == 0x23F0 || c == 0x23F3) {
            hasEmojiScalar = YES;
            break;
        }
    }
    if (!hasEmojiScalar) return NO;
    // Reject plain ASCII digits/symbols with accidental FE0F unless keycap 20E3 is present
    if (count == 1 && scalars[0] < 0x80) return NO;
    return YES;
}

// Returns 1..3 when a message consists purely of 1 to 3 emojis (renders borderless Jumbo Emoji like iMessage)
static NSUInteger MUJumboEmojiCount(NSString *text) {
    if (!text.length || text.length > 36) return 0;
    NSString *trimmed = [text stringByTrimmingCharactersInSet:NSCharacterSet.whitespaceAndNewlineCharacterSet];
    if (!trimmed.length) return 0;

    __block NSUInteger emojiCount = 0;
    __block BOOL invalid = NO;
    [trimmed enumerateSubstringsInRange:NSMakeRange(0, trimmed.length)
                                options:NSStringEnumerationByComposedCharacterSequences
                             usingBlock:^(NSString *substring, NSRange substringRange, NSRange enclosingRange, BOOL *stop) {
        if ([substring stringByTrimmingCharactersInSet:NSCharacterSet.whitespaceCharacterSet].length == 0) {
            return;
        }
        if (!MUCharacterSequenceIsEmoji(substring)) {
            invalid = YES;
            *stop = YES;
            return;
        }
        emojiCount++;
        if (emojiCount > 3) {
            invalid = YES;
            *stop = YES;
        }
    }];
    return (!invalid && emojiCount >= 1 && emojiCount <= 3) ? emojiCount : 0;
}

#pragma mark - 120Hz GPU 9-Slice Bubble Background View (Ported from Telegram-iOS ChatMessageBackground.swift)

static UIImage *MUBubbleStretchableTemplateImage(BOOL rightSide, BOOL groupedTop, BOOL groupedBottom) {
    static UIImage *sTemplates[8];
    static dispatch_once_t onceToken;
    dispatch_once(&onceToken, ^{
        UIGraphicsImageRendererFormat *fmt = [UIGraphicsImageRendererFormat defaultFormat];
        fmt.scale = 3.0;
        fmt.opaque = NO;
        for (int idx = 0; idx < 8; idx++) {
            BOOL rSide = (idx & 4) != 0;
            BOOL gTop  = (idx & 2) != 0;
            BOOL gBot  = (idx & 1) != 0;
            CGSize tplSize = CGSizeMake(50.0, gBot ? 35.0 : 36.5);
            UIImage *raw = [[[UIGraphicsImageRenderer alloc] initWithSize:tplSize format:fmt] imageWithActions:^(UIGraphicsImageRendererContext *ctx) {
                [[UIColor whiteColor] setFill];
                [MUMessageBubblePathWithCluster(tplSize, rSide, gTop, gBot) fill];
            }];
            UIEdgeInsets caps = UIEdgeInsetsMake(17.0, 24.0, gBot ? 17.0 : 18.5, 24.0);
            sTemplates[idx] = [[raw resizableImageWithCapInsets:caps resizingMode:UIImageResizingModeStretch] imageWithRenderingMode:UIImageRenderingModeAlwaysTemplate];
        }
    });
    int key = (rightSide ? 4 : 0) | (groupedTop ? 2 : 0) | (groupedBottom ? 1 : 0);
    return sTemplates[key];
}

@interface MUMessageBubbleBackgroundView : UIView {
    UIImageView *_imageView;
    BOOL _hasConfiguredShape;
    BOOL _rightSide;
    BOOL _groupedTop;
    BOOL _groupedBottom;
    UIBezierPath *_cachedPath;
    CGSize _cachedPathSize;
}
- (void)setFillColor:(UIColor *)color
           rightSide:(BOOL)rightSide
          groupedTop:(BOOL)groupedTop
       groupedBottom:(BOOL)groupedBottom
        animateMorph:(BOOL)animateMorph;
- (void)animateFromCapsuleSize:(CGSize)capsuleSize
              initialFillColor:(UIColor *)initialFillColor
            horizontalDuration:(CFTimeInterval)horizontalDuration
              verticalDuration:(CFTimeInterval)verticalDuration;
- (UIBezierPath *)currentBubblePath;
@end

@implementation MUMessageBubbleBackgroundView

- (instancetype)initWithFrame:(CGRect)frame {
    if ((self = [super initWithFrame:frame])) {
        self.opaque = NO;
        self.userInteractionEnabled = NO;
        self.clipsToBounds = NO;
        _imageView = [[UIImageView alloc] initWithFrame:self.bounds];
        _imageView.autoresizingMask = UIViewAutoresizingFlexibleWidth | UIViewAutoresizingFlexibleHeight;
        _imageView.userInteractionEnabled = NO;
        [self addSubview:_imageView];
    }
    return self;
}

- (UIBezierPath *)currentBubblePath {
    CGSize size = self.bounds.size;
    if (size.width <= 2 * MUMessageTailWidth || size.height <= 4.0) return nil;
    if (!_cachedPath || !CGSizeEqualToSize(_cachedPathSize, size)) {
        _cachedPathSize = size;
        _cachedPath = MUMessageBubblePathWithCluster(size, _rightSide, _groupedTop, _groupedBottom);
    }
    return _cachedPath;
}

- (void)setFillColor:(UIColor *)color
           rightSide:(BOOL)rightSide
          groupedTop:(BOOL)groupedTop
       groupedBottom:(BOOL)groupedBottom
        animateMorph:(BOOL)animateMorph {
    BOOL shapeChanged = (!_hasConfiguredShape || _rightSide != rightSide || _groupedTop != groupedTop || _groupedBottom != groupedBottom);
    UIImage *previousImage = _imageView.image;
    UIColor *previousTint = _imageView.tintColor;

    _hasConfiguredShape = YES;
    _rightSide = rightSide;
    _groupedTop = groupedTop;
    _groupedBottom = groupedBottom;

    if (color && ![_imageView.tintColor isEqual:color]) {
        _imageView.tintColor = color;
    }

    if (shapeChanged) {
        _cachedPath = nil;
        UIImage *nextImage = MUBubbleStretchableTemplateImage(rightSide, groupedTop, groupedBottom);
        if (animateMorph && previousImage && previousImage != nextImage && !CGRectIsEmpty(self.bounds) && !UIAccessibilityIsReduceMotionEnabled()) {
            UIImageView *ghostView = [[UIImageView alloc] initWithFrame:_imageView.frame];
            ghostView.image = previousImage;
            ghostView.tintColor = previousTint ?: color;
            ghostView.userInteractionEnabled = NO;
            [self addSubview:ghostView];

            _imageView.image = nextImage;

            CABasicAnimation *fadeIn = [CABasicAnimation animationWithKeyPath:@"opacity"];
            fadeIn.fromValue = @(0.0f);
            fadeIn.toValue = @(1.0f);
            fadeIn.duration = 0.20;
            MUConfigureProMotionAnimation(fadeIn);
            [_imageView.layer addAnimation:fadeIn forKey:@"tgTailFadeIn"];

            CABasicAnimation *fadeOut = [CABasicAnimation animationWithKeyPath:@"opacity"];
            fadeOut.fromValue = @(1.0f);
            fadeOut.toValue = @(0.0f);
            fadeOut.duration = 0.22;
            fadeOut.fillMode = kCAFillModeForwards;
            fadeOut.removedOnCompletion = NO;
            MUConfigureProMotionAnimation(fadeOut);
            [CATransaction begin];
            [CATransaction setCompletionBlock:^{
                [ghostView removeFromSuperview];
            }];
            [ghostView.layer addAnimation:fadeOut forKey:@"tgTailFadeOut"];
            [CATransaction commit];
        } else {
            _imageView.image = nextImage;
        }
    }
}

// Direct 120Hz GPU port of Telegram-iOS ChatMessageBackground.swift `animateFrom(sourceView:transition:)` (lines 407-426)
- (void)animateFromCapsuleSize:(CGSize)capsuleSize
              initialFillColor:(UIColor *)initialFillColor
            horizontalDuration:(CFTimeInterval)horizontalDuration
              verticalDuration:(CFTimeInterval)verticalDuration {
    CGSize targetSize = self.bounds.size;
    if (targetSize.width <= 2.0 * MUMessageTailWidth || targetSize.height <= 4.0) return;

    CGFloat yDelta = targetSize.height - capsuleSize.height;
    CGRect sourceCapsuleBodyRect = CGRectMake(MUMessageTailWidth, yDelta, capsuleSize.width, capsuleSize.height);
    CGRect targetBodyRect = CGRectMake(MUMessageTailWidth,
                                       0.0,
                                       MAX(8.0, targetSize.width - 2.0 * MUMessageTailWidth),
                                       MAX(8.0, targetSize.height - (_groupedBottom ? 0.0 : MUMessageTailDrop)));
    CGRect sourceImageRect = CGRectMake(0.0, yDelta, capsuleSize.width + 2.0 * MUMessageTailWidth, capsuleSize.height);
    CGRect targetImageRect = CGRectMake(0.0, 0.0, targetSize.width, targetSize.height);

    UIView *sourceCapsuleView = [[UIView alloc] initWithFrame:sourceCapsuleBodyRect];
    sourceCapsuleView.userInteractionEnabled = NO;
    sourceCapsuleView.backgroundColor = initialFillColor ?: UIColor.secondarySystemFillColor;
    sourceCapsuleView.layer.cornerRadius = MIN(18.0, capsuleSize.height * 0.5);
    sourceCapsuleView.layer.cornerCurve = kCACornerCurveContinuous;
    [self addSubview:sourceCapsuleView];

    // 1. Target 9-slice bubble image fades in (0.10s) and stretches smoothly on GPU from sourceImageRect -> targetImageRect
    CABasicAnimation *imgAlpha = [CABasicAnimation animationWithKeyPath:@"opacity"];
    imgAlpha.fromValue = @(0.0f);
    imgAlpha.toValue = @(1.0f);
    imgAlpha.duration = 0.10;
    MUConfigureProMotionAnimation(imgAlpha);
    [_imageView.layer addAnimation:imgAlpha forKey:@"tgBgAlphaIn"];

    CASpringAnimation *imgBoundsW = MUTelegramCellSpringAnimation(@"bounds.size.width", 1.0, 400.0, 40.0, horizontalDuration);
    imgBoundsW.fromValue = @(sourceImageRect.size.width);
    imgBoundsW.toValue = @(targetImageRect.size.width);
    [_imageView.layer addAnimation:imgBoundsW forKey:@"tgBgBoundsW"];

    CASpringAnimation *imgBoundsH = MUTelegramCellSpringAnimation(@"bounds.size.height", 1.0, 300.0, 26.0, verticalDuration);
    imgBoundsH.fromValue = @(sourceImageRect.size.height);
    imgBoundsH.toValue = @(targetImageRect.size.height);
    [_imageView.layer addAnimation:imgBoundsH forKey:@"tgBgBoundsH"];

    CASpringAnimation *imgPosX = MUTelegramCellSpringAnimation(@"position.x", 1.0, 400.0, 40.0, horizontalDuration);
    imgPosX.fromValue = @(CGRectGetMidX(sourceImageRect));
    imgPosX.toValue = @(CGRectGetMidX(targetImageRect));
    [_imageView.layer addAnimation:imgPosX forKey:@"tgBgPosX"];

    CASpringAnimation *imgPosY = MUTelegramCellSpringAnimation(@"position.y", 1.0, 300.0, 26.0, verticalDuration);
    imgPosY.fromValue = @(CGRectGetMidY(sourceImageRect));
    imgPosY.toValue = @(CGRectGetMidY(targetImageRect));
    [_imageView.layer addAnimation:imgPosY forKey:@"tgBgPosY"];

    // 2. Source composer capsule cross-fades out (0.15s) while contracting in lockstep with the 9-slice bubble
    [CATransaction begin];
    [CATransaction setDisableActions:YES];
    sourceCapsuleView.frame = targetBodyRect;
    sourceCapsuleView.alpha = 0.0;
    [CATransaction commit];

    CASpringAnimation *srcW = MUTelegramCellSpringAnimation(@"bounds.size.width", 1.0, 400.0, 40.0, horizontalDuration);
    srcW.fromValue = @(sourceCapsuleBodyRect.size.width);
    srcW.toValue = @(targetBodyRect.size.width);
    [sourceCapsuleView.layer addAnimation:srcW forKey:@"tgSrcCapW"];

    CASpringAnimation *srcH = MUTelegramCellSpringAnimation(@"bounds.size.height", 1.0, 300.0, 26.0, verticalDuration);
    srcH.fromValue = @(sourceCapsuleBodyRect.size.height);
    srcH.toValue = @(targetBodyRect.size.height);
    [sourceCapsuleView.layer addAnimation:srcH forKey:@"tgSrcCapH"];

    CASpringAnimation *srcX = MUTelegramCellSpringAnimation(@"position.x", 1.0, 400.0, 40.0, horizontalDuration);
    srcX.fromValue = @(CGRectGetMidX(sourceCapsuleBodyRect));
    srcX.toValue = @(CGRectGetMidX(targetBodyRect));
    [sourceCapsuleView.layer addAnimation:srcX forKey:@"tgSrcCapX"];

    CASpringAnimation *srcY = MUTelegramCellSpringAnimation(@"position.y", 1.0, 300.0, 26.0, verticalDuration);
    srcY.fromValue = @(CGRectGetMidY(sourceCapsuleBodyRect));
    srcY.toValue = @(CGRectGetMidY(targetBodyRect));
    [sourceCapsuleView.layer addAnimation:srcY forKey:@"tgSrcCapY"];

    CABasicAnimation *srcFade = [CABasicAnimation animationWithKeyPath:@"opacity"];
    srcFade.fromValue = @(1.0f);
    srcFade.toValue = @(0.0f);
    srcFade.duration = 0.15;
    srcFade.fillMode = kCAFillModeForwards;
    srcFade.removedOnCompletion = NO;
    MUConfigureProMotionAnimation(srcFade);
    [CATransaction begin];
    [CATransaction setCompletionBlock:^{
        [sourceCapsuleView removeFromSuperview];
    }];
    [sourceCapsuleView.layer addAnimation:srcFade forKey:@"tgSrcCapFade"];
    [CATransaction commit];
}
@end

#pragma mark - TextKit Line & Word Fragment Helper (Exact rects & wordRects for Telegram InvisibleInkDustNode)

static void MUTextExtractLineAndWordRects(NSString *text,
                                          UIFont *font,
                                          CGFloat maxWidth,
                                          NSArray<NSValue *> **outLineRects,
                                          NSArray<NSValue *> **outWordRects) {
    if (!text.length || !font || maxWidth <= 1.0) {
        if (outLineRects) *outLineRects = @[];
        if (outWordRects) *outWordRects = @[];
        return;
    }
    static NSTextStorage *storage;
    static NSLayoutManager *layoutManager;
    static NSTextContainer *container;
    static dispatch_once_t onceToken;
    dispatch_once(&onceToken, ^{
        storage = [[NSTextStorage alloc] init];
        layoutManager = [[NSLayoutManager alloc] init];
        container = [[NSTextContainer alloc] initWithSize:CGSizeMake(200.0, CGFLOAT_MAX)];
        container.lineFragmentPadding = 0.0;
        [layoutManager addTextContainer:container];
        [storage addLayoutManager:layoutManager];
    });

    if (!NSThread.isMainThread) {
        CGRect fallback = [text boundingRectWithSize:CGSizeMake(maxWidth, CGFLOAT_MAX)
                                             options:NSStringDrawingUsesLineFragmentOrigin | NSStringDrawingUsesFontLeading
                                          attributes:@{NSFontAttributeName: font}
                                             context:nil];
        NSArray<NSValue *> *single = @[[NSValue valueWithCGRect:CGRectMake(0, 0, ceil(fallback.size.width), ceil(fallback.size.height))]];
        if (outLineRects) *outLineRects = single;
        if (outWordRects) *outWordRects = single;
        return;
    }

    container.size = CGSizeMake(maxWidth, CGFLOAT_MAX);
    [storage beginEditing];
    [storage replaceCharactersInRange:NSMakeRange(0, storage.length) withString:text];
    [storage setAttributes:@{NSFontAttributeName: font} range:NSMakeRange(0, storage.length)];
    [storage endEditing];
    [layoutManager ensureLayoutForTextContainer:container];

    NSMutableArray<NSValue *> *lines = [NSMutableArray array];
    NSRange allGlyphs = [layoutManager glyphRangeForTextContainer:container];
    [layoutManager enumerateLineFragmentsForGlyphRange:allGlyphs usingBlock:^(CGRect rect, CGRect usedRect, NSTextContainer *tc, NSRange lineGlyphRange, BOOL *stop) {
        if (usedRect.size.width > 0.5 && usedRect.size.height > 0.5) {
            [lines addObject:[NSValue valueWithCGRect:usedRect]];
        }
    }];

    NSMutableArray<NSValue *> *words = [NSMutableArray array];
    if (outWordRects) {
        [text enumerateSubstringsInRange:NSMakeRange(0, text.length)
                                 options:NSStringEnumerationByWords
                              usingBlock:^(NSString *substring, NSRange wordRange, NSRange enclosingRange, BOOL *stop) {
            NSRange gr = [layoutManager glyphRangeForCharacterRange:wordRange actualCharacterRange:NULL];
            [layoutManager enumerateEnclosingRectsForGlyphRange:gr
                                       withinSelectedGlyphRange:NSMakeRange(NSNotFound, 0)
                                                inTextContainer:container
                                                     usingBlock:^(CGRect rect, BOOL *innerStop) {
                if (rect.size.width > 0.5 && rect.size.height > 0.5) {
                    [words addObject:[NSValue valueWithCGRect:CGRectInset(rect, -0.5, 0.5)]];
                }
            }];
        }];
        if (words.count == 0) {
            [words addObjectsFromArray:lines];
        }
    }

    if (outLineRects) *outLineRects = lines;
    if (outWordRects) *outWordRects = words;
}

#pragma mark - Telegram-iOS InvisibleInkDustNode (Ported with Bundled TextSpeckle.png & CAEmitterBehavior)

static UIImage *MUTelegramTextSpeckleImage(void) {
    static UIImage *speckle;
    static dispatch_once_t onceToken;
    dispatch_once(&onceToken, ^{
        NSString *path = [[NSBundle mainBundle] pathForResource:@"TextSpeckle" ofType:@"png"];
        if (path.length) {
            speckle = [UIImage imageWithContentsOfFile:path];
        }
        if (!speckle) {
            speckle = [UIImage imageNamed:@"TextSpeckle.png"] ?: [UIImage imageNamed:@"TextSpeckle"];
        }
        if (!speckle) {
            // Exact 4x4 diamond-softened fallback matching TextSpeckle.png if invoked outside bundle
            UIGraphicsImageRendererFormat *fmt = [UIGraphicsImageRendererFormat preferredFormat];
            fmt.scale = 2.0;
            fmt.opaque = NO;
            speckle = [[[UIGraphicsImageRenderer alloc] initWithSize:CGSizeMake(2.0, 2.0) format:fmt] imageWithActions:^(UIGraphicsImageRendererContext *ctx) {
                [[UIColor whiteColor] setFill];
                [[UIBezierPath bezierPathWithOvalInRect:CGRectMake(0.0, 0.0, 2.0, 2.0)] fill];
            }];
        }
    });
    return speckle;
}

// Direct port of Telegram-iOS InvisibleInkDustNode.swift `generateMaskImage(size:position:inverse:)`
static UIImage *MUGenerateTelegramSpotMaskImage(CGSize originalSize, CGPoint position, BOOL inverse) {
    if (originalSize.width < 1.0 || originalSize.height < 1.0) return nil;
    CGSize size = originalSize;
    CGFloat scale = 1.0;
    if (MAX(size.width, size.height) > 640.0) {
        CGFloat factor = 640.0 / MAX(size.width, size.height);
        size = CGSizeMake(MAX(1.0, floor(size.width * factor)), MAX(1.0, floor(size.height * factor)));
        scale = size.width / originalSize.width;
        position = CGPointMake(position.x * scale, position.y * scale);
    }
    UIGraphicsImageRendererFormat *fmt = [UIGraphicsImageRendererFormat preferredFormat];
    fmt.opaque = NO;
    return [[[UIGraphicsImageRenderer alloc] initWithSize:size format:fmt] imageWithActions:^(UIGraphicsImageRendererContext *ctx) {
        CGContextRef cg = ctx.CGContext;
        CGContextClearRect(cg, CGRectMake(0.0, 0.0, size.width, size.height));
        CGFloat startAlpha = inverse ? 0.0 : 1.0;
        CGFloat endAlpha = inverse ? 1.0 : 0.0;
        CGFloat locations[4] = {0.0, 0.7, 0.95, 1.0};
        CGFloat comps[16] = {
            1.0, 1.0, 1.0, startAlpha,
            1.0, 1.0, 1.0, startAlpha,
            1.0, 1.0, 1.0, endAlpha,
            1.0, 1.0, 1.0, endAlpha
        };
        CGColorSpaceRef cs = CGColorSpaceCreateDeviceRGB();
        CGGradientRef grad = CGGradientCreateWithColorComponents(cs, comps, locations, 4);
        CGFloat endRadius = MIN(10.0, MIN(size.width, size.height) * 0.4) * scale;
        CGContextDrawRadialGradient(cg, grad, position, 0.0, position, MAX(2.0, endRadius), kCGGradientDrawsAfterEndLocation);
        CGGradientRelease(grad);
        CGColorSpaceRelease(cs);
    }];
}

@interface MUInvisibleInkOverlayView : UIView {
    UIVisualEffectView *_mediaBlurView;
    UIView *_emitterHostView;
    CAEmitterLayer *_emitterLayer;
    CAEmitterCell *_emitterCell;

    UIView *_emitterMaskView;
    UIImageView *_emitterSpotView;
    UIView *_emitterMaskFillView;

    UIImageView *_staticReduceMotionView;

    NSArray<NSValue *> *_lineRectsInOverlay;
    NSArray<NSValue *> *_wordRectsInOverlay;
    NSArray<NSValue *> *_mediaRectsInOverlay;
    UIColor *_particleColor;
    float _currentBirthRate;

    CGSize _appliedEmitterSize;
    NSArray<NSValue *> *_appliedWordRects;
    UIColor *_appliedResolvedColor;
    BOOL _appliedReduceMotion;
    BOOL _hasAppliedEmitterParams;

    BOOL _revealed;
    BOOL _isExploding;
    NSUInteger _revealGeneration;
}
@property(nonatomic,readonly,getter=isRevealed) BOOL revealed;
@property(nonatomic,readonly) NSUInteger activeParticleCount;
@property(nonatomic,copy) void (^onBeginSpotReveal)(UIImage *textMaskImage, CGPoint positionInOverlay, CGSize emitterSize, CGFloat targetScale, CFTimeInterval spotDuration);
@property(nonatomic,copy) void (^onDidReveal)(void);

- (void)configureWithParticleColor:(UIColor *)particleColor
                lineRectsInOverlay:(NSArray<NSValue *> *)lineRects
                wordRectsInOverlay:(NSArray<NSValue *> *)wordRects
               mediaRectsInOverlay:(NSArray<NSValue *> *)mediaRects;
- (void)setConcealedState:(BOOL)concealed;
- (void)revealFromPoint:(CGPoint)pointInOverlay animated:(BOOL)animated;
@end

@implementation MUInvisibleInkOverlayView

- (instancetype)initWithFrame:(CGRect)frame {
    if ((self = [super initWithFrame:frame])) {
        self.opaque = NO;
        self.backgroundColor = UIColor.clearColor;
        self.clipsToBounds = NO;

        _mediaBlurView = [[UIVisualEffectView alloc] initWithEffect:[UIBlurEffect effectWithStyle:UIBlurEffectStyleSystemThinMaterial]];
        _mediaBlurView.userInteractionEnabled = NO;
        _mediaBlurView.hidden = YES;
        [self addSubview:_mediaBlurView];

        _emitterHostView = [UIView new];
        _emitterHostView.userInteractionEnabled = NO;
        _emitterHostView.clipsToBounds = YES;
        [self addSubview:_emitterHostView];

        _emitterMaskView = [UIView new];
        _emitterMaskView.userInteractionEnabled = NO;
        _emitterSpotView = [UIImageView new];
        _emitterSpotView.contentMode = UIViewContentModeScaleToFill;
        _emitterMaskFillView = [UIView new];
        _emitterMaskFillView.backgroundColor = UIColor.whiteColor;
        [_emitterMaskView addSubview:_emitterSpotView];
        [_emitterMaskView addSubview:_emitterMaskFillView];

        // Word-segmented CAEmitterCell & CAEmitterLayer setup adapted from Telegram-iOS InvisibleInkDustNode.swift
        UIImage *speckle = MUTelegramTextSpeckleImage();
        _emitterCell = [CAEmitterCell emitterCell];
        _emitterCell.name = @"dustCell";
        _emitterCell.contents = (__bridge id)speckle.CGImage;
        _emitterCell.contentsScale = 1.8;
        _emitterCell.emissionRange = (CGFloat)(M_PI * 2.0);
        _emitterCell.lifetime = 1.0f;
        _emitterCell.scale = 0.5f;
        _emitterCell.velocityRange = 20.0f;
        _emitterCell.alphaRange = 0.8f;
        _emitterCell.alphaSpeed = -0.75f;

        _emitterLayer = [CAEmitterLayer layer];
        _emitterLayer.masksToBounds = YES;
        _emitterLayer.allowsGroupOpacity = YES;
        _emitterLayer.lifetime = 1.0f;
        _emitterLayer.emitterPosition = CGPointZero;
        _emitterLayer.seed = arc4random();
        _emitterLayer.emitterSize = CGSizeMake(1.0, 1.0);
        _emitterLayer.emitterShape = (CAEmitterLayerEmitterShape)@"rectangles";
        // Pre-warm emitter so steady-state particles exist immediately on frame 0
        _emitterLayer.beginTime = CACurrentMediaTime() - 1.2;
        _emitterLayer.emitterCells = @[_emitterCell];
        [_emitterHostView.layer addSublayer:_emitterLayer];

        UITapGestureRecognizer *tap = [[UITapGestureRecognizer alloc] initWithTarget:self action:@selector(handleTapGesture:)];
        [self addGestureRecognizer:tap];

        __weak MUInvisibleInkOverlayView *weakSelf = self;
        [self registerForTraitChanges:@[[UITraitUserInterfaceStyle class]] withHandler:^(__kindof MUInvisibleInkOverlayView *view, UITraitCollection *prev) {
            [weakSelf syncEmitterParametersIfNeeded];
        }];
    }
    return self;
}

- (BOOL)isRevealed { return _revealed; }
- (NSUInteger)activeParticleCount { return (NSUInteger)lrintf(_currentBirthRate); }

- (BOOL)pointInside:(CGPoint)point withEvent:(UIEvent *)event {
    if (_revealed || !self.userInteractionEnabled || self.hidden) return NO;
    for (NSValue *v in _lineRectsInOverlay) {
        if (CGRectContainsPoint(CGRectInset(v.CGRectValue, -12.0, -8.0), point)) return YES;
    }
    for (NSValue *v in _mediaRectsInOverlay) {
        if (CGRectContainsPoint(v.CGRectValue, point)) return YES;
    }
    return CGRectContainsPoint(CGRectInset(self.bounds, 12.0, 10.0), point);
}

- (void)configureWithParticleColor:(UIColor *)particleColor
                lineRectsInOverlay:(NSArray<NSValue *> *)lineRects
                wordRectsInOverlay:(NSArray<NSValue *> *)wordRects
               mediaRectsInOverlay:(NSArray<NSValue *> *)mediaRects {
    _particleColor = particleColor ?: UIColor.whiteColor;
    _lineRectsInOverlay = [lineRects copy] ?: @[];
    _mediaRectsInOverlay = [mediaRects copy] ?: @[];

    NSMutableArray<NSValue *> *combinedWordRects = [NSMutableArray arrayWithArray:wordRects ?: @[]];
    for (NSValue *mv in _mediaRectsInOverlay) {
        [combinedWordRects addObject:mv];
    }
    if (combinedWordRects.count == 0 && _lineRectsInOverlay.count > 0) {
        [combinedWordRects addObjectsFromArray:_lineRectsInOverlay];
    }
    _wordRectsInOverlay = combinedWordRects;

    _mediaBlurView.hidden = (_mediaRectsInOverlay.count == 0);
    if (!_mediaBlurView.hidden) {
        _mediaBlurView.frame = self.bounds;
        UIBezierPath *mediaPath = [UIBezierPath bezierPath];
        for (NSValue *val in _mediaRectsInOverlay) {
            [mediaPath appendPath:[UIBezierPath bezierPathWithRoundedRect:val.CGRectValue cornerRadius:15.0]];
        }
        CAShapeLayer *blurMask = [CAShapeLayer layer];
        blurMask.path = mediaPath.CGPath;
        _mediaBlurView.layer.mask = blurMask;
        _mediaBlurView.alpha = _revealed ? 0.0 : 1.0;
    }

    [self syncEmitterParametersIfNeeded];
    [self updateEmitterPlaybackState];
}

// Keeps CAEmitterLayer compositing at 80-120Hz on ProMotion displays (0% main-thread CPU; Render Server only)
// while visible & concealed, and releases VRR immediately when revealed or detached from window.
- (void)updateEmitterPlaybackState {
    BOOL reduceMotion = UIAccessibilityIsReduceMotionEnabled();
    BOOL shouldEmit = (!reduceMotion && self.window != nil && !self.hidden && (!_revealed || _isExploding) && _currentBirthRate > 0.0f);
    float targetLayerRate = shouldEmit ? 1.0f : 0.0f;
    if (fabsf(_emitterLayer.birthRate - targetLayerRate) > 0.01f) {
        [CATransaction begin];
        [CATransaction setDisableActions:YES];
        _emitterLayer.birthRate = targetLayerRate;
        [CATransaction commit];
    }

    static NSString * const kProMotionEmitterKey = @"tgProMotionEmitterPacing";
    if (shouldEmit) {
        if (![_emitterLayer animationForKey:kProMotionEmitterKey]) {
            CABasicAnimation *pacing = [CABasicAnimation animationWithKeyPath:@"opacity"];
            pacing.fromValue = @(1.0f);
            pacing.toValue = @(1.0f);
            pacing.duration = 1.5;
            pacing.repeatCount = HUGE_VALF;
            pacing.removedOnCompletion = NO;
            MUConfigureProMotionAnimation(pacing);
            [_emitterLayer addAnimation:pacing forKey:kProMotionEmitterKey];
        }
    } else {
        if ([_emitterLayer animationForKey:kProMotionEmitterKey]) {
            [_emitterLayer removeAnimationForKey:kProMotionEmitterKey];
        }
    }
}

// Guarded by dirty-check so layoutSubviews / scrolling / flight extraction NEVER resets live CAEmitterLayer particles!
- (void)syncEmitterParametersIfNeeded {
    CGSize size = self.bounds.size;
    if (size.width < 2.0 || size.height < 2.0) return;

    UIColor *resolved = [(_particleColor ?: UIColor.whiteColor) resolvedColorWithTraitCollection:self.traitCollection];
    BOOL reduceMotion = UIAccessibilityIsReduceMotionEnabled();

    if (_hasAppliedEmitterParams &&
        CGSizeEqualToSize(size, _appliedEmitterSize) &&
        _appliedReduceMotion == reduceMotion &&
        [_appliedResolvedColor isEqual:resolved] &&
        [_appliedWordRects isEqualToArray:_wordRectsInOverlay]) {
        return;
    }

    _hasAppliedEmitterParams = YES;
    _appliedEmitterSize = size;
    _appliedReduceMotion = reduceMotion;
    _appliedResolvedColor = resolved;
    _appliedWordRects = [_wordRectsInOverlay copy];

    CGColorRef cgColor = resolved.CGColor;
    float square = 0.0f;
    for (NSValue *val in _wordRectsInOverlay) {
        CGRect r = val.CGRectValue;
        square += (float)(MAX(0.0, r.size.width) * MAX(0.0, r.size.height));
    }
    // Exact Telegram-iOS InvisibleInkDustNode.swift birthRate formula (`min(100000, square * 0.35)` with floor 120 for tiny words)
    float rate = _wordRectsInOverlay.count > 0 ? fminf(100000.0f, fmaxf(120.0f, square * 0.35f)) : 0.0f;
    _currentBirthRate = rate;

    if (reduceMotion) {
        _emitterHostView.hidden = YES;
        [self updateEmitterPlaybackState];
        if (!_staticReduceMotionView) {
            _staticReduceMotionView = [UIImageView new];
            _staticReduceMotionView.userInteractionEnabled = NO;
            [self addSubview:_staticReduceMotionView];
        }
        _staticReduceMotionView.hidden = _revealed;
        _staticReduceMotionView.frame = self.bounds;
        UIGraphicsImageRendererFormat *fmt = [UIGraphicsImageRendererFormat preferredFormat];
        fmt.opaque = NO;
        _staticReduceMotionView.image = [[[UIGraphicsImageRenderer alloc] initWithSize:size format:fmt] imageWithActions:^(UIGraphicsImageRendererContext *ctx) {
            [resolved setFill];
            uint32_t seed = 0x51F39A17u;
            for (NSValue *val in self->_wordRectsInOverlay) {
                CGRect r = val.CGRectValue;
                NSInteger dots = (NSInteger)(r.size.width * r.size.height * 0.25);
                for (NSInteger i = 0; i < dots; i++) {
                    seed = seed * 1664525u + 1013904223u;
                    CGFloat x = r.origin.x + ((seed & 0xFFFFu) / 65535.0) * r.size.width;
                    seed = seed * 1664525u + 1013904223u;
                    CGFloat y = r.origin.y + ((seed & 0xFFFFu) / 65535.0) * r.size.height;
                    CGContextFillEllipseInRect(ctx.CGContext, CGRectMake(x, y, 1.1, 1.1));
                }
            }
        }];
        return;
    }

    if (_staticReduceMotionView) _staticReduceMotionView.hidden = YES;
    _emitterHostView.hidden = NO;

    [CATransaction begin];
    [CATransaction setDisableActions:YES];
    _emitterHostView.frame = self.bounds;
    _emitterMaskView.frame = self.bounds;
    _emitterMaskFillView.frame = self.bounds;
    _emitterLayer.frame = self.bounds;

    _emitterCell.color = cgColor;
    _emitterCell.birthRate = rate;
    @try {
        [_emitterLayer setValue:_wordRectsInOverlay forKey:@"emitterRects"];
        [_emitterLayer setValue:(__bridge id)cgColor forKeyPath:@"emitterCells.dustCell.color"];
        [_emitterLayer setValue:@(rate) forKeyPath:@"emitterCells.dustCell.birthRate"];
    } @catch (__unused NSException *e) {}
    [CATransaction commit];

    [self updateEmitterPlaybackState];
}

- (void)layoutSubviews {
    [super layoutSubviews];
    [self syncEmitterParametersIfNeeded];
}

- (void)didMoveToWindow {
    [super didMoveToWindow];
    [self syncEmitterParametersIfNeeded];
    [self updateEmitterPlaybackState];
}

- (void)setConcealedState:(BOOL)concealed {
    _revealGeneration++;
    _isExploding = NO;
    _revealed = !concealed;
    [_emitterSpotView.layer removeAllAnimations];
    [_emitterMaskFillView.layer removeAllAnimations];
    _emitterHostView.maskView = nil;
    if (concealed) {
        self.hidden = NO;
        self.alpha = 1.0;
        self.userInteractionEnabled = YES;
        if (!_mediaBlurView.hidden) _mediaBlurView.alpha = 1.0;
    } else {
        self.hidden = YES;
        self.alpha = 0.0;
        self.userInteractionEnabled = NO;
    }
    [self syncEmitterParametersIfNeeded];
    [self updateEmitterPlaybackState];
}

- (void)handleTapGesture:(UITapGestureRecognizer *)tap {
    if (_revealed) return;
    CGPoint pt = [tap locationInView:self];
    [self revealFromPoint:pt animated:!UIAccessibilityIsReduceMotionEnabled()];
}

// Exact 120Hz port of Telegram-iOS InvisibleInkDustNode.swift `revealAtLocation(_:)` (with async background mask generation)
- (void)revealFromPoint:(CGPoint)position animated:(BOOL)animated {
    if (_revealed) return;
    _revealed = YES;
    self.userInteractionEnabled = NO;
    NSUInteger gen = ++_revealGeneration;

    CGSize maskSize = self.bounds.size;
    CGPoint clamped = CGPointMake(MIN(MAX(0.0, position.x), maskSize.width),
                                  MIN(MAX(0.0, position.y), maskSize.height));

    if (self.window) {
        UIImpactFeedbackGenerator *haptic = [[UIImpactFeedbackGenerator alloc] initWithStyle:UIImpactFeedbackStyleSoft];
        [haptic impactOccurredWithIntensity:0.85];
    }

    if (self.onDidReveal) {
        self.onDidReveal();
    }

    if (!animated || UIAccessibilityIsReduceMotionEnabled() || maskSize.width < 4.0 || maskSize.height < 4.0) {
        _isExploding = NO;
        self.alpha = 0.0;
        self.hidden = YES;
        if (self.onBeginSpotReveal) {
            self.onBeginSpotReveal(nil, clamped, maskSize, 1.0, 0.0);
        }
        [self updateEmitterPlaybackState];
        return;
    }

    _isExploding = YES;
    [self updateEmitterPlaybackState];

    CGFloat xFactor = (clamped.x / maskSize.width - 0.5) * 2.0;
    CGFloat yFactor = (clamped.y / maskSize.height - 0.5) * 2.0;
    CGFloat maxFactor = MAX(fabs(xFactor), fabs(yFactor));
    CGFloat scaleAddition = maxFactor * 4.0;
    CFTimeInterval durationAddition = -maxFactor * 0.2;
    if (maskSize.height > 0.0 && (maskSize.width / maskSize.height) < 0.7) {
        scaleAddition *= 5.0;
        durationAddition *= 2.0;
    }
    CGFloat targetScale = 10.5 + scaleAddition;
    CFTimeInterval spotDuration = MAX(0.28, 0.55 + durationAddition);

    // Generate radial gradient masks off the main thread during the 0.10s vortex window (InvisibleInkDustNode.swift line 194)
    __block UIImage *preparedTextMask = nil;
    __block UIImage *preparedEmitterMask = nil;
    dispatch_async(dispatch_get_global_queue(QOS_CLASS_USER_INTERACTIVE, 0), ^{
        UIImage *tMask = MUGenerateTelegramSpotMaskImage(maskSize, clamped, NO);
        UIImage *eMask = MUGenerateTelegramSpotMaskImage(maskSize, clamped, YES);
        dispatch_async(dispatch_get_main_queue(), ^{
            preparedTextMask = tMask;
            preparedEmitterMask = eMask;
        });
    });

    // 0.10s fingerAttractor vortex phase, followed by 120Hz dual inverse radial spot expansion (InvisibleInkDustNode.swift line 204)
    __weak MUInvisibleInkOverlayView *weakSelf = self;
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(0.10 * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
        MUInvisibleInkOverlayView *strong = weakSelf;
        if (!strong || strong->_revealGeneration != gen) return;

        UIImage *textMaskImage = preparedTextMask ?: MUGenerateTelegramSpotMaskImage(maskSize, clamped, NO);
        UIImage *emitterMaskImage = preparedEmitterMask ?: MUGenerateTelegramSpotMaskImage(maskSize, clamped, YES);
        strong->_emitterSpotView.image = emitterMaskImage;

        if (strong.onBeginSpotReveal) {
            strong.onBeginSpotReveal(textMaskImage, clamped, maskSize, targetScale, spotDuration);
        }

        if (!strong->_mediaBlurView.hidden) {
            [UIView animateWithDuration:0.32 animations:^{
                strong->_mediaBlurView.alpha = 0.0;
            }];
        }

        [CATransaction begin];
        [CATransaction setDisableActions:YES];
        strong->_emitterMaskView.frame = CGRectMake(0.0, 0.0, maskSize.width, maskSize.height);
        strong->_emitterMaskFillView.frame = CGRectMake(0.0, 0.0, maskSize.width, maskSize.height);
        strong->_emitterMaskFillView.alpha = 0.0;
        strong->_emitterSpotView.layer.anchorPoint = CGPointMake(clamped.x / maskSize.width, clamped.y / maskSize.height);
        strong->_emitterSpotView.bounds = CGRectMake(0.0, 0.0, maskSize.width * 3.0, maskSize.height * 3.0);
        strong->_emitterSpotView.layer.position = clamped;
        strong->_emitterHostView.maskView = strong->_emitterMaskView;
        [CATransaction commit];

        CABasicAnimation *spotScale = [CABasicAnimation animationWithKeyPath:@"transform.scale"];
        spotScale.fromValue = @(0.3333);
        spotScale.toValue = @(targetScale);
        spotScale.duration = spotDuration;
        spotScale.timingFunction = [CAMediaTimingFunction functionWithName:kCAMediaTimingFunctionEaseInEaseOut];
        spotScale.removedOnCompletion = NO;
        spotScale.fillMode = kCAFillModeForwards;
        MUConfigureProMotionAnimation(spotScale);
        [strong->_emitterSpotView.layer addAnimation:spotScale forKey:@"tgEmitterSpotScale"];

        CABasicAnimation *fillFade = [CABasicAnimation animationWithKeyPath:@"opacity"];
        fillFade.fromValue = @(1.0f);
        fillFade.toValue = @(0.0f);
        fillFade.duration = 0.15;
        MUConfigureProMotionAnimation(fillFade);
        [strong->_emitterMaskFillView.layer addAnimation:fillFade forKey:@"tgEmitterFillFade"];

        dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(spotDuration * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
            MUInvisibleInkOverlayView *s2 = weakSelf;
            if (!s2 || s2->_revealGeneration != gen) return;
            s2.alpha = 0.0;
            s2.hidden = YES;
            s2->_emitterHostView.maskView = nil;
            [s2 updateEmitterPlaybackState];
        });
    });

    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(0.80 * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
        MUInvisibleInkOverlayView *strong = weakSelf;
        if (!strong || strong->_revealGeneration != gen) return;
        strong->_isExploding = NO;
        [strong->_emitterSpotView.layer removeAllAnimations];
        [strong->_emitterMaskFillView.layer removeAllAnimations];
        [strong updateEmitterPlaybackState];
    });
}

@end

#pragma mark - Rich Link Preview Card (Backed by LinkPresentation Cache)

@interface MURichLinkCardView : UIControl {
    NSURL *_url;
    UIImageView *_iconView;
    UILabel *_titleLabel;
    UILabel *_domainLabel;
    UIImageView *_chevronView;
}
@property(nonatomic,strong,readonly) NSURL *url;
- (void)configureWithURL:(NSURL *)url;
@end

@implementation MURichLinkCardView

static NSCache<NSString *, NSDictionary *> *MULinkMetadataCache(void) {
    static NSCache *cache;
    static dispatch_once_t onceToken;
    dispatch_once(&onceToken, ^{
        cache = [NSCache new];
        cache.countLimit = 96;
    });
    return cache;
}

static NSMutableSet<NSString *> *MUInFlightLinkURLs(void) {
    static NSMutableSet *set;
    static dispatch_once_t onceToken;
    dispatch_once(&onceToken, ^{ set = [NSMutableSet set]; });
    return set;
}

static BOOL MUShouldFetchExternalLinkPreview(NSURL *url) {
    NSString *scheme = url.scheme.lowercaseString;
    if (![scheme isEqualToString:@"http"] && ![scheme isEqualToString:@"https"]) return NO;
    NSString *host = url.host.lowercaseString ?: @"";
    if ([host hasPrefix:@"["] && [host hasSuffix:@"]"] && host.length > 2) {
        host = [host substringWithRange:NSMakeRange(1, host.length - 2)];
    }
    if (!host.length) return NO;
    if ([host isEqualToString:@"localhost"] || [host isEqualToString:@"example.com"] ||
        [host isEqualToString:@"example.org"] || [host isEqualToString:@"example.net"] ||
        [host hasSuffix:@".example"] || [host hasSuffix:@".example.org"] || [host hasSuffix:@".example.com"] ||
        [host hasSuffix:@".example.net"] || [host hasSuffix:@".invalid"] || [host hasSuffix:@".local"] ||
        [host hasSuffix:@".internal"] || [host hasSuffix:@".localhost"]) {
        return NO;
    }
    struct in_addr v4;
    if (inet_pton(AF_INET, host.UTF8String, &v4) == 1) {
        uint32_t addr = ntohl(v4.s_addr);
        uint8_t a = (addr >> 24) & 0xFF;
        uint8_t b = (addr >> 16) & 0xFF;
        if (a == 0 || a == 10 || a == 127 ||
            (a == 169 && b == 254) ||
            (a == 172 && b >= 16 && b <= 31) ||
            (a == 192 && b == 168) ||
            (a == 100 && b >= 64 && b <= 127) ||
            a >= 224) {
            return NO;
        }
    }
    struct in6_addr v6;
    if (inet_pton(AF_INET6, host.UTF8String, &v6) == 1) {
        if (IN6_IS_ADDR_UNSPECIFIED(&v6) || IN6_IS_ADDR_LOOPBACK(&v6) ||
            IN6_IS_ADDR_LINKLOCAL(&v6) || IN6_IS_ADDR_SITELOCAL(&v6) ||
            IN6_IS_ADDR_MULTICAST(&v6) || (v6.s6_addr[0] & 0xFE) == 0xFC) {
            return NO;
        }
    }
    return YES;
}

static Class MULPMetadataProviderClass(void) {
    static Class cls;
    static dispatch_once_t onceToken;
    dispatch_once(&onceToken, ^{
        dlopen("/System/Library/Frameworks/LinkPresentation.framework/LinkPresentation", RTLD_LAZY);
        cls = NSClassFromString(@"LPMetadataProvider");
    });
    return cls;
}

- (instancetype)initWithFrame:(CGRect)frame {
    if ((self = [super initWithFrame:frame])) {
        self.backgroundColor = UIColor.secondarySystemGroupedBackgroundColor;
        self.layer.cornerRadius = 16.0;
        self.layer.cornerCurve = kCACornerCurveContinuous;
        self.layer.borderWidth = 0.5;
        self.layer.borderColor = UIColor.separatorColor.CGColor;
        self.clipsToBounds = YES;

        _iconView = [UIImageView new];
        _iconView.contentMode = UIViewContentModeScaleAspectFill;
        _iconView.backgroundColor = UIColor.tertiarySystemFillColor;
        _iconView.layer.cornerRadius = 10.0;
        _iconView.layer.cornerCurve = kCACornerCurveContinuous;
        _iconView.clipsToBounds = YES;
        [self addSubview:_iconView];

        _titleLabel = [UILabel new];
        _titleLabel.numberOfLines = 1;
        _titleLabel.textColor = UIColor.labelColor;
        [self addSubview:_titleLabel];

        _domainLabel = [UILabel new];
        _domainLabel.numberOfLines = 1;
        _domainLabel.textColor = UIColor.secondaryLabelColor;
        [self addSubview:_domainLabel];

        _chevronView = [[UIImageView alloc] initWithImage:[UIImage systemImageNamed:@"chevron.right" withConfiguration:[UIImageSymbolConfiguration configurationWithPointSize:12 weight:UIImageSymbolWeightSemibold]]];
        _chevronView.tintColor = UIColor.tertiaryLabelColor;
        _chevronView.contentMode = UIViewContentModeScaleAspectFit;
        [self addSubview:_chevronView];

        [self registerForTraitChanges:@[[UITraitUserInterfaceStyle class]] withHandler:^(__kindof MURichLinkCardView *card, UITraitCollection *prev) {
            card.layer.borderColor = [UIColor.separatorColor resolvedColorWithTraitCollection:card.traitCollection].CGColor;
        }];
    }
    return self;
}

- (void)configureWithURL:(NSURL *)url {
    _url = url;
    if (!url) return;
    NSString *key = url.absoluteString ?: @"";
    NSString *host = url.host ?: key;
    NSString *fallbackTitle = host;
    if (url.path.length > 1) {
        NSString *last = url.lastPathComponent;
        if (last.length > 0 && ![last isEqualToString:@"/"]) {
            fallbackTitle = [last stringByRemovingPercentEncoding] ?: last;
        }
    }

    NSDictionary *cached = [MULinkMetadataCache() objectForKey:key];
    NSString *resolvedTitle = [cached[@"title"] length] ? cached[@"title"] : fallbackTitle;
    UIImage *resolvedIcon = cached[@"icon"];

    _titleLabel.font = [UIFont preferredFontForTextStyle:UIFontTextStyleSubheadline compatibleWithTraitCollection:self.traitCollection];
    _titleLabel.font = [UIFont systemFontOfSize:_titleLabel.font.pointSize weight:UIFontWeightSemibold];
    _domainLabel.font = [UIFont preferredFontForTextStyle:UIFontTextStyleCaption1 compatibleWithTraitCollection:self.traitCollection];

    _titleLabel.text = resolvedTitle;
    _domainLabel.text = host.lowercaseString;

    if (resolvedIcon) {
        _iconView.contentMode = UIViewContentModeScaleAspectFill;
        _iconView.image = resolvedIcon;
    } else {
        _iconView.contentMode = UIViewContentModeCenter;
        UIImageSymbolConfiguration *cfg = [UIImageSymbolConfiguration configurationWithPointSize:19 weight:UIImageSymbolWeightMedium];
        _iconView.image = [UIImage systemImageNamed:@"safari.fill" withConfiguration:cfg];
        _iconView.tintColor = UIColor.systemBlueColor;
    }
    [self setNeedsLayout];

    if (!cached && MUShouldFetchExternalLinkPreview(url) && ![MUInFlightLinkURLs() containsObject:key]) {
        Class providerCls = MULPMetadataProviderClass();
        SEL startSel = NSSelectorFromString(@"startFetchingMetadataForURL:completionHandler:");
        if (providerCls && [providerCls instancesRespondToSelector:startSel]) {
            [MUInFlightLinkURLs() addObject:key];
            id provider = [providerCls new];
            SEL timeoutSel = NSSelectorFromString(@"setTimeout:");
            if ([provider respondsToSelector:timeoutSel]) {
                ((void (*)(id, SEL, NSTimeInterval))objc_msgSend)(provider, timeoutSel, 5.0);
            }
            __weak MURichLinkCardView *weakSelf = self;
            void (^handler)(id, NSError *) = ^(id metadata, NSError *error) {
                dispatch_async(dispatch_get_main_queue(), ^{
                    [MUInFlightLinkURLs() removeObject:key];
                    if (!metadata || error) return;
                    NSString *metaTitle = [metadata valueForKey:@"title"];
                    NSMutableDictionary *entry = [NSMutableDictionary dictionary];
                    if ([metaTitle isKindOfClass:NSString.class] && metaTitle.length) {
                        entry[@"title"] = metaTitle;
                    }
                    [MULinkMetadataCache() setObject:[entry copy] forKey:key];
                    MURichLinkCardView *card = weakSelf;
                    if (card && [card->_url.absoluteString isEqualToString:key] && [entry[@"title"] length]) {
                        card->_titleLabel.text = entry[@"title"];
                    }
                    NSItemProvider *iconProvider = [metadata valueForKey:@"iconProvider"];
                    if ([iconProvider isKindOfClass:NSItemProvider.class] && [iconProvider canLoadObjectOfClass:UIImage.class]) {
                        [iconProvider loadObjectOfClass:UIImage.class completionHandler:^(id<NSItemProviderReading> obj, NSError *imgErr) {
                            if (![obj isKindOfClass:UIImage.class]) return;
                            dispatch_async(dispatch_get_main_queue(), ^{
                                entry[@"icon"] = obj;
                                [MULinkMetadataCache() setObject:[entry copy] forKey:key];
                                MURichLinkCardView *card2 = weakSelf;
                                if (card2 && [card2->_url.absoluteString isEqualToString:key]) {
                                    card2->_iconView.contentMode = UIViewContentModeScaleAspectFill;
                                    card2->_iconView.image = (UIImage *)obj;
                                }
                            });
                        }];
                    }
                });
            };
            ((void (*)(id, SEL, NSURL *, void (^)(id, NSError *)))objc_msgSend)(provider, startSel, url, handler);
        }
    }
}

- (void)layoutSubviews {
    [super layoutSubviews];
    CGSize sz = self.bounds.size;
    _iconView.frame = CGRectMake(10.0, (sz.height - 42.0) * 0.5, 42.0, 42.0);
    _chevronView.frame = CGRectMake(sz.width - 22.0, (sz.height - 14.0) * 0.5, 10.0, 14.0);
    CGFloat textX = CGRectGetMaxX(_iconView.frame) + 10.0;
    CGFloat textW = MAX(0.0, CGRectGetMinX(_chevronView.frame) - textX - 8.0);
    _titleLabel.frame = CGRectMake(textX, 11.0, textW, 20.0);
    _domainLabel.frame = CGRectMake(textX, 32.0, textW, 17.0);
}
@end

#pragma mark - Layout Measurement

@interface MUMessageLayout : NSObject
@property(nonatomic) CGRect timeSeparatorPillRect;
@property(nonatomic) CGRect headingRect;
@property(nonatomic) CGRect replyBlockRect;
@property(nonatomic) CGRect replyBarRect;
@property(nonatomic) CGRect replyAuthorRect;
@property(nonatomic) CGRect replyTextRect;
@property(nonatomic) CGRect bubbleRect;
@property(nonatomic) CGRect textBubbleRect;
@property(nonatomic) CGRect messageRect;
@property(nonatomic) CGRect inlineTimeRect;
@property(nonatomic) BOOL inlineTimeUsesPill;
@property(nonatomic) CGRect linkCardRect;
@property(nonatomic) CGRect metadataRect;
@property(nonatomic) CGFloat height;
@property(nonatomic) NSUInteger jumboEmojiCount;
@property(nonatomic,copy) NSArray<NSValue *> *textLineRectsInMessage;
@property(nonatomic,copy) NSArray<NSValue *> *textWordRectsInMessage;
@property(nonatomic,copy) NSArray<NSValue *> *imageRects;
@end
@implementation MUMessageLayout
@end

static UIFont *MUMessageFont(UIFontTextStyle style, UITraitCollection *traits) {
    return [UIFont preferredFontForTextStyle:style compatibleWithTraitCollection:traits];
}

static UIFont *MUInlineTimestampFont(UITraitCollection *traits) {
    CGFloat base = [MUMessageFont(UIFontTextStyleCaption2, traits) pointSize];
    return [UIFont monospacedDigitSystemFontOfSize:MAX(10.5, MIN(13.0, base - 0.5)) weight:UIFontWeightRegular];
}

static NSString *MUDisplayInlineTimeString(MUMessageCellConfiguration *cfg) {
    if (!cfg.sideTimestampText.length) return nil;
    return cfg.rightSide ? [NSString stringWithFormat:@"%@ ✓", cfg.sideTimestampText] : cfg.sideTimestampText;
}

static CGSize MUMessageTextSize(NSString *text, UIFont *font, CGFloat width) {
    if (text.length == 0) return CGSizeZero;
    CGRect rect = [text boundingRectWithSize:CGSizeMake(MAX(1.0, width), CGFLOAT_MAX)
                                     options:NSStringDrawingUsesLineFragmentOrigin | NSStringDrawingUsesFontLeading
                                  attributes:@{NSFontAttributeName: font}
                                     context:nil];
    return CGSizeMake(ceil(rect.size.width), ceil(rect.size.height));
}

static UIFont *MUMessageBodyFont(NSUInteger jumboCount, UITraitCollection *traits) {
    if (jumboCount == 1) return [UIFont systemFontOfSize:46.0];
    if (jumboCount == 2) return [UIFont systemFontOfSize:36.0];
    if (jumboCount == 3) return [UIFont systemFontOfSize:30.0];
    return MUMessageFont(UIFontTextStyleBody, traits);
}

static MUMessageLayout *MUMessageMeasureWithConfig(MUMessageCellConfiguration *cfg,
                                                   CGFloat width,
                                                   UITraitCollection *traits) {
    MUMessageLayout *layout = [MUMessageLayout new];
    CGFloat availableWidth = MAX(1.0, width - 2.0 * (MUMessageInset + 6.0));
    CGFloat maxBubbleWidth = MIN(520.0, availableWidth * 0.80);

    NSArray *images = (NSArray *)cfg.imageSizes ?: (NSArray *)cfg.images;
    BOOL hasReply = cfg.replyPreview.length > 0;
    BOOL hasLinkCard = cfg.primaryLinkURL != nil;
    NSUInteger jumboCount = (!images.count && !hasReply && !hasLinkCard) ? MUJumboEmojiCount(cfg.message) : 0;
    layout.jumboEmojiCount = jumboCount;

    UIFont *bodyFont = MUMessageBodyFont(jumboCount, traits);
    CGFloat padH = jumboCount > 0 ? 2.0 : MUMessagePaddingH;
    CGFloat padV = jumboCount > 0 ? 2.0 : MUMessagePaddingV;
    CGFloat maxTextWidth = MAX(1.0, maxBubbleWidth - 2.0 * padH);

    BOOL needWords = [cfg.effectIdentifier isEqualToString:@"invisible_ink"];
    NSArray<NSValue *> *lineRects = nil;
    NSArray<NSValue *> *wordRects = nil;
    MUTextExtractLineAndWordRects(cfg.message, bodyFont, maxTextWidth, &lineRects, needWords ? &wordRects : NULL);
    layout.textLineRectsInMessage = lineRects;
    layout.textWordRectsInMessage = wordRects;

    CGFloat measuredTextW = 0.0;
    CGFloat measuredTextH = 0.0;
    for (NSValue *val in lineRects) {
        CGRect lr = val.CGRectValue;
        measuredTextW = MAX(measuredTextW, ceil(CGRectGetMaxX(lr)));
        measuredTextH = MAX(measuredTextH, ceil(CGRectGetMaxY(lr)));
    }
    if (lineRects.count == 0 && cfg.message.length > 0) {
        CGSize fallback = MUMessageTextSize(cfg.message, bodyFont, maxTextWidth);
        measuredTextW = fallback.width;
        measuredTextH = fallback.height;
    }

    // Telegram-iOS Inline Timestamp math (tucked beside last line when room permits, or compact row below)
    NSString *inlineTimeText = MUDisplayInlineTimeString(cfg);
    UIFont *inlineTimeFont = MUInlineTimestampFont(traits);
    CGSize inlineTimeSize = inlineTimeText.length ? MUMessageTextSize(inlineTimeText, inlineTimeFont, 120.0) : CGSizeZero;

    // Telegram-iOS Embedded In-Bubble Reply Quote measurement
    CGFloat replyInnerWidth = 0.0;
    CGFloat replyBlockHeight = 0.0;
    UIFont *replyCapFont = MUMessageFont(UIFontTextStyleCaption1, traits);
    UIFont *replyAuthorFont = [UIFont systemFontOfSize:replyCapFont.pointSize weight:UIFontWeightSemibold];
    if (hasReply) {
        CGFloat maxReplyTextW = MAX(40.0, maxTextWidth - 18.0);
        CGSize authSz = cfg.replyAuthor.length ? MUMessageTextSize(cfg.replyAuthor, replyAuthorFont, maxReplyTextW) : CGSizeZero;
        CGSize prevSz = MUMessageTextSize(cfg.replyPreview, replyCapFont, maxReplyTextW);
        CGFloat clampedPrevH = MIN(ceil(replyCapFont.lineHeight), prevSz.height);
        replyInnerWidth = MIN(maxTextWidth, MAX(authSz.width, MIN(maxReplyTextW, prevSz.width)) + 18.0);
        replyBlockHeight = (authSz.height > 0 ? authSz.height + 1.0 : 0.0) + clampedPrevH + 10.0;
    }

    BOOL hasTextBubble = (measuredTextH > 0 || hasReply || (!images.count && !hasLinkCard));
    CGFloat extraInlineTimeRowH = 0.0;
    CGFloat textBubbleWidth = 44.0;

    if (jumboCount > 0) {
        textBubbleWidth = MAX(44.0, measuredTextW + 4.0);
        if (inlineTimeSize.width > 0) {
            extraInlineTimeRowH = inlineTimeSize.height + 6.0;
            textBubbleWidth = MAX(textBubbleWidth, inlineTimeSize.width + 14.0);
        }
    } else if (hasTextBubble) {
        CGFloat lastLineW = lineRects.count > 0 ? ceil([lineRects.lastObject CGRectValue].size.width) : measuredTextW;
        CGFloat baseInnerW = MAX(measuredTextW, replyInnerWidth);
        if (inlineTimeSize.width > 0) {
            CGFloat sameLineW = lastLineW + 8.0 + inlineTimeSize.width;
            if (measuredTextH > 0 && sameLineW <= maxTextWidth) {
                baseInnerW = MAX(baseInnerW, sameLineW);
            } else {
                baseInnerW = MAX(baseInnerW, inlineTimeSize.width + 4.0);
                extraInlineTimeRowH = inlineTimeSize.height + 2.0;
            }
        }
        textBubbleWidth = MAX(52.0, baseInnerW + 2.0 * padH);
    }

    CGFloat contentWidth = hasTextBubble ? textBubbleWidth : 40.0;

    NSMutableArray<NSValue *> *imageSizes = [NSMutableArray array];
    for (id image in images) {
        CGSize size = [image isKindOfClass:NSValue.class] ? [image CGSizeValue] : [(UIImage *)image size];
        if (size.width <= 0 || size.height <= 0) {
            [imageSizes addObject:[NSValue valueWithCGSize:CGSizeZero]];
            continue;
        }
        CGFloat scale = MIN(1.0, MIN(maxBubbleWidth / size.width, 300.0 / size.height));
        size = CGSizeMake(MAX(64.0, floor(size.width * scale)), MAX(48.0, floor(size.height * scale)));
        contentWidth = MAX(contentWidth, size.width);
        [imageSizes addObject:[NSValue valueWithCGSize:size]];
    }

    CGFloat linkCardWidth = hasLinkCard ? MIN(maxBubbleWidth, MAX(236.0, contentWidth)) : 0.0;
    if (hasLinkCard) contentWidth = MAX(contentWidth, linkCardWidth);

    CGFloat y = cfg.hasUpperClusterNeighbor ? 1.5 : 5.0;

    // 1. Centered Telegram-Style Translucent Date Pill
    if (cfg.timeSeparatorText.length > 0) {
        y = 8.0;
        UIFont *sepFont = [UIFont systemFontOfSize:[MUMessageFont(UIFontTextStyleCaption2, traits) pointSize] weight:UIFontWeightSemibold];
        CGSize sepSz = MUMessageTextSize(cfg.timeSeparatorText, sepFont, availableWidth - 24.0);
        CGFloat pillW = sepSz.width + 20.0;
        CGFloat pillH = MAX(22.0, sepSz.height + 6.0);
        layout.timeSeparatorPillRect = CGRectMake((width - pillW) * 0.5, y, pillW, pillH);
        y += pillH + 8.0;
    }

    // 2. Cluster Sender / DM Header
    if (cfg.heading.length > 0) {
        UIFont *headFont = MUMessageFont(UIFontTextStyleCaption1, traits);
        CGSize headSz = MUMessageTextSize(cfg.heading, headFont, availableWidth - 28.0);
        CGFloat headIndent = cfg.rightSide ? MUMessageInset + 6.0 : MUMessageInset + 12.0;
        layout.headingRect = CGRectMake(headIndent, y, width - 2.0 * headIndent, headSz.height);
        y += headSz.height + 3.0;
    }

    // 3. Main Bubble (with Embedded In-Bubble Reply Quote + Text + Inline Timestamp), Photos & Rich Link Card
    CGFloat bubbleWidth = contentWidth;
    CGFloat x = cfg.rightSide ? (width - MUMessageInset - 6.0 - bubbleWidth) : (MUMessageInset + 6.0);
    CGFloat bubbleY = y;

    if (hasTextBubble) {
        CGFloat textX = cfg.rightSide ? (x + bubbleWidth - textBubbleWidth) : x;
        if (jumboCount > 0) {
            CGFloat emojiBoxH = measuredTextH + 4.0;
            layout.textBubbleRect = CGRectMake(textX, y, textBubbleWidth, emojiBoxH + extraInlineTimeRowH);
            CGFloat emojiX = cfg.rightSide ? (textX + textBubbleWidth - measuredTextW - 2.0) : (textX + 2.0);
            layout.messageRect = CGRectMake(emojiX, y + 2.0, measuredTextW, measuredTextH);
            if (inlineTimeSize.width > 0) {
                CGFloat pillW = inlineTimeSize.width + 12.0;
                CGFloat pillH = inlineTimeSize.height + 4.0;
                CGFloat pillX = cfg.rightSide ? (CGRectGetMaxX(layout.textBubbleRect) - pillW) : textX;
                layout.inlineTimeRect = CGRectMake(pillX, y + emojiBoxH + 1.0, pillW, pillH);
                layout.inlineTimeUsesPill = YES;
            }
            y += emojiBoxH + extraInlineTimeRowH;
        } else {
            CGFloat innerCursorY = y + padV;
            if (hasReply) {
                CGFloat blockW = textBubbleWidth - 2.0 * (padH - 2.0);
                CGFloat blockX = textX + (padH - 2.0);
                layout.replyBlockRect = CGRectMake(blockX, innerCursorY, blockW, replyBlockHeight);
                layout.replyBarRect = CGRectMake(blockX, innerCursorY, 3.0, replyBlockHeight);
                CGFloat textLeft = blockX + 9.0;
                CGFloat textAvailW = MAX(10.0, blockW - 14.0);
                CGFloat rY = innerCursorY + 4.5;
                if (cfg.replyAuthor.length > 0) {
                    CGFloat authH = ceil(replyAuthorFont.lineHeight);
                    layout.replyAuthorRect = CGRectMake(textLeft, rY, textAvailW, authH);
                    rY += authH + 1.0;
                }
                layout.replyTextRect = CGRectMake(textLeft, rY, textAvailW, ceil(replyCapFont.lineHeight));
                innerCursorY += replyBlockHeight + (measuredTextH > 0 ? 5.0 : 0.0);
            }
            if (measuredTextH > 0) {
                layout.messageRect = CGRectMake(textX + padH, innerCursorY, textBubbleWidth - 2.0 * padH, measuredTextH);
                innerCursorY += measuredTextH;
            }
            innerCursorY += extraInlineTimeRowH;
            CGFloat textHeight = MAX(35.0, (innerCursorY + padV) - y);
            layout.textBubbleRect = CGRectMake(textX, y, textBubbleWidth, textHeight);
            if (inlineTimeSize.width > 0) {
                layout.inlineTimeRect = CGRectMake(CGRectGetMaxX(layout.textBubbleRect) - padH + 2.0 - inlineTimeSize.width,
                                                   CGRectGetMaxY(layout.textBubbleRect) - 5.5 - inlineTimeSize.height,
                                                   inlineTimeSize.width,
                                                   inlineTimeSize.height);
                layout.inlineTimeUsesPill = NO;
            }
            y += textHeight;
        }
    }

    NSMutableArray<NSValue *> *imageRects = [NSMutableArray array];
    for (NSValue *value in imageSizes) {
        CGSize size = value.CGSizeValue;
        if (y > bubbleY && size.height > 0) y += 4.0;
        CGFloat imageX = cfg.rightSide ? (x + bubbleWidth - size.width) : x;
        CGRect rect = CGRectMake(imageX, y, size.width, size.height);
        [imageRects addObject:[NSValue valueWithCGRect:rect]];
        y += size.height;
    }

    // Photo-only message gets Telegram's translucent corner timestamp badge inside the bottom-right of the last photo
    if (!hasTextBubble && imageRects.count > 0 && inlineTimeSize.width > 0) {
        CGRect lastImg = [imageRects.lastObject CGRectValue];
        CGFloat pillW = inlineTimeSize.width + 12.0;
        CGFloat pillH = inlineTimeSize.height + 4.0;
        layout.inlineTimeRect = CGRectMake(CGRectGetMaxX(lastImg) - pillW - 7.0,
                                           CGRectGetMaxY(lastImg) - pillH - 6.0,
                                           pillW, pillH);
        layout.inlineTimeUsesPill = YES;
    }

    if (hasLinkCard) {
        if (y > bubbleY) y += 4.0;
        CGFloat cardX = cfg.rightSide ? (x + bubbleWidth - linkCardWidth) : x;
        layout.linkCardRect = CGRectMake(cardX, y, linkCardWidth, MURichLinkCardHeight);
        y += MURichLinkCardHeight;
    }

    layout.bubbleRect = CGRectMake(x, bubbleY, bubbleWidth, y - bubbleY);
    layout.imageRects = imageRects;

    // 4. Optional Attachment Footer (only when explicitly supplied)
    if (cfg.footer.length > 0) {
        CGSize metaSz = MUMessageTextSize(cfg.footer, MUMessageFont(UIFontTextStyleCaption2, traits), availableWidth);
        if (metaSz.height > 0) {
            y += 3.0;
            layout.metadataRect = CGRectMake(MUMessageInset + 10.0, y, width - 2.0 * (MUMessageInset + 10.0), metaSz.height);
            y += metaSz.height;
        }
    }

    CGFloat bottomPad = cfg.hasLowerClusterNeighbor ? 1.5 : 5.5;
    layout.height = ceil(y + bottomPad);
    return layout;
}

#pragma mark - Inner Bubble Content View

@interface MUMessageBubbleView : UIView <UIContextMenuInteractionDelegate, UITextViewDelegate> {
    MUMessageCellConfiguration *_config;
    BOOL _hasConfiguration;
    MUMessageLayout *_cachedLayout;
    CGFloat _cachedLayoutWidth;
    UIContentSizeCategory _cachedContentSizeCategory;
    CGRect _selectionBubbleRect;
    BOOL _selected;
    BOOL _contextMenuActive;
    BOOL _flightHidden;
    BOOL _extractedForFlight;
    NSUInteger _textRevealGen;
    CGFloat _replySwipeOffset;
    UIColor *_viewportOutgoingColor;

    __weak MUMessageBubbleTableViewCell *_cell;
    UIContextMenuInteraction *_contextMenuInteraction;

    UIView *_timeSeparatorPillView;
    UILabel *_timeSeparatorLabel;
    UILabel *_headingLabel;
    UIImageView *_speakingBadgeView;
    UIView *_slidingClusterContainer;
    MUMessageBubbleBackgroundView *_bubbleBackground;
    UIView *_replyBlockBackground;
    UIView *_replyBarView;
    UILabel *_replyAuthorLabel;
    UILabel *_replyLabel;
    UITextView *_messageLabel;
    UIView *_textSpotMaskContainer;
    UIImageView *_textSpotMaskImageView;
    UILabel *_inlineTimestampLabel;
    NSMutableArray<UIImageView *> *_imageViews;
    MURichLinkCardView *_linkCardView;
    MUInvisibleInkOverlayView *_invisibleInkView;
    UILabel *_metadataLabel;
    UIImageView *_replySwipeIconView;
}
@property(nonatomic,readonly) BOOL hasConfiguration;
- (instancetype)initWithFrame:(CGRect)frame andTableViewCell:(MUMessageBubbleTableViewCell *)cell;
- (void)applyConfiguration:(MUMessageCellConfiguration *)config animateTailMorph:(BOOL)animateTail;
- (void)setSenderIsSpeaking:(BOOL)speaking animated:(BOOL)animated;
- (void)setReplySwipeOffset:(CGFloat)offset;
- (void)setViewportOutgoingColor:(UIColor *)color;
- (void)setFlightContentHidden:(BOOL)hidden;
- (BOOL)isFlightContentHidden;
- (BOOL)isInvisibleInkRevealed;
- (void)revealInvisibleInkAtPoint:(CGPoint)pointInView animated:(BOOL)animated;
- (void)playBubbleEffect:(NSString *)effectIdentifier;
- (CGRect)textBubbleBackgroundFrameInView:(UIView *)targetView;
- (UIColor *)resolvedBubbleColor;
- (BOOL)isJumboEmojiBubble;
- (UIView *)extractClusterContainerForFlightTransition;
- (void)restoreExtractedClusterContainer;
- (void)animateExtractedMorphFromCapsuleSize:(CGSize)capsuleSize
                     composerContentSnapshot:(UIView *)composerContentSnapshot
                          textFrameInCapsule:(CGRect)textFrameInCapsule
                            initialFillColor:(UIColor *)initialFillColor
                          horizontalDuration:(CFTimeInterval)horizontalDuration
                            verticalDuration:(CFTimeInterval)verticalDuration;
- (BOOL)attachmentFooterContainsPoint:(CGPoint)point;
- (NSInteger)imageIndexAtPoint:(CGPoint)point;
- (BOOL)isEditMenuVisible;
- (void)dismissEditMenu;
- (void)setSelected:(BOOL)selected;
- (BOOL)isSelected;
@end

@implementation MUMessageBubbleView
@synthesize hasConfiguration = _hasConfiguration;

- (instancetype)initWithFrame:(CGRect)frame andTableViewCell:(MUMessageBubbleTableViewCell *)cell {
    if ((self = [super initWithFrame:frame])) {
        self.opaque = NO;
        _cell = cell;
        _config = [MUMessageCellConfiguration new];

        _timeSeparatorPillView = [UIView new];
        _timeSeparatorPillView.backgroundColor = UIColor.tertiarySystemFillColor;
        _timeSeparatorPillView.layer.cornerRadius = 11.0;
        _timeSeparatorPillView.layer.cornerCurve = kCACornerCurveContinuous;
        _timeSeparatorPillView.clipsToBounds = YES;
        [self addSubview:_timeSeparatorPillView];

        _timeSeparatorLabel = [UILabel new];
        _timeSeparatorLabel.textAlignment = NSTextAlignmentCenter;
        _timeSeparatorLabel.textColor = UIColor.secondaryLabelColor;
        [self addSubview:_timeSeparatorLabel];

        _slidingClusterContainer = [UIView new];
        _slidingClusterContainer.opaque = NO;
        _slidingClusterContainer.backgroundColor = UIColor.clearColor;
        [self addSubview:_slidingClusterContainer];

        _headingLabel = [UILabel new];
        _headingLabel.numberOfLines = 1;
        [_slidingClusterContainer addSubview:_headingLabel];

        UIImageSymbolConfiguration *waveCfg = [UIImageSymbolConfiguration configurationWithPointSize:11 weight:UIImageSymbolWeightBold];
        _speakingBadgeView = [[UIImageView alloc] initWithImage:[UIImage systemImageNamed:@"waveform" withConfiguration:waveCfg]];
        _speakingBadgeView.tintColor = UIColor.systemGreenColor;
        _speakingBadgeView.alpha = 0.0;
        [_slidingClusterContainer addSubview:_speakingBadgeView];

        _bubbleBackground = [MUMessageBubbleBackgroundView new];
        _bubbleBackground.opaque = NO;
        _bubbleBackground.userInteractionEnabled = NO;
        [_slidingClusterContainer addSubview:_bubbleBackground];

        _replyBlockBackground = [UIView new];
        _replyBlockBackground.layer.cornerRadius = 7.0;
        _replyBlockBackground.layer.cornerCurve = kCACornerCurveContinuous;
        _replyBlockBackground.clipsToBounds = YES;
        _replyBlockBackground.userInteractionEnabled = NO;
        _replyBlockBackground.hidden = YES;
        [_slidingClusterContainer addSubview:_replyBlockBackground];

        _replyBarView = [UIView new];
        _replyBarView.layer.cornerRadius = 1.5;
        _replyBarView.userInteractionEnabled = NO;
        _replyBarView.hidden = YES;
        [_slidingClusterContainer addSubview:_replyBarView];

        _replyAuthorLabel = [UILabel new];
        _replyAuthorLabel.numberOfLines = 1;
        _replyAuthorLabel.userInteractionEnabled = NO;
        _replyAuthorLabel.hidden = YES;
        [_slidingClusterContainer addSubview:_replyAuthorLabel];

        _replyLabel = [UILabel new];
        _replyLabel.numberOfLines = 1;
        _replyLabel.lineBreakMode = NSLineBreakByTruncatingTail;
        _replyLabel.userInteractionEnabled = NO;
        _replyLabel.hidden = YES;
        [_slidingClusterContainer addSubview:_replyLabel];

        _messageLabel = [UITextView new];
        _messageLabel.backgroundColor = UIColor.clearColor;
        _messageLabel.editable = NO;
        _messageLabel.selectable = YES;
        _messageLabel.scrollEnabled = NO;
        _messageLabel.textContainerInset = UIEdgeInsetsZero;
        _messageLabel.textContainer.lineFragmentPadding = 0;
        _messageLabel.contentInsetAdjustmentBehavior = UIScrollViewContentInsetAdjustmentNever;
        _messageLabel.dataDetectorTypes = UIDataDetectorTypeLink;
        _messageLabel.delegate = self;
        _messageLabel.adjustsFontForContentSizeCategory = YES;
        [_slidingClusterContainer addSubview:_messageLabel];

        _inlineTimestampLabel = [UILabel new];
        _inlineTimestampLabel.numberOfLines = 1;
        _inlineTimestampLabel.textAlignment = NSTextAlignmentCenter;
        _inlineTimestampLabel.userInteractionEnabled = NO;
        _inlineTimestampLabel.layer.cornerCurve = kCACornerCurveContinuous;
        _inlineTimestampLabel.clipsToBounds = YES;
        [_slidingClusterContainer addSubview:_inlineTimestampLabel];

        _imageViews = [NSMutableArray array];

        _metadataLabel = [UILabel new];
        _metadataLabel.numberOfLines = 1;
        [_slidingClusterContainer addSubview:_metadataLabel];

        UIImageSymbolConfiguration *repCfg = [UIImageSymbolConfiguration configurationWithPointSize:22 weight:UIImageSymbolWeightMedium];
        _replySwipeIconView = [[UIImageView alloc] initWithImage:[UIImage systemImageNamed:@"arrowshape.turn.up.left.circle.fill" withConfiguration:repCfg]];
        _replySwipeIconView.tintColor = UIColor.secondaryLabelColor;
        _replySwipeIconView.alpha = 0.0;
        [self addSubview:_replySwipeIconView];

        _contextMenuInteraction = [[UIContextMenuInteraction alloc] initWithDelegate:self];
        [_slidingClusterContainer addInteraction:_contextMenuInteraction];

        self.isAccessibilityElement = YES;
        [self registerForTraitChanges:@[[UITraitUserInterfaceStyle class], [UITraitPreferredContentSizeCategory class], [UITraitAccessibilityContrast class]]
                            withHandler:^(__kindof MUMessageBubbleView *view, UITraitCollection *previousTraits) {
            [view setNeedsLayout];
        }];
    }
    return self;
}

- (UIColor *)incomingBubbleColor {
    if (UIAccessibilityDarkerSystemColorsEnabled()) {
        return UIColor.secondarySystemFillColor;
    }
    return [UIColor colorWithDynamicProvider:^UIColor *(UITraitCollection *tc) {
        if (tc.userInterfaceStyle == UIUserInterfaceStyleDark) {
            return [UIColor colorWithRed:0.152 green:0.152 blue:0.165 alpha:1.0];
        }
        return [UIColor colorWithRed:0.914 green:0.914 blue:0.924 alpha:1.0];
    }];
}

- (UIColor *)resolvedBubbleColor {
    if (_config.rightSide) {
        return _viewportOutgoingColor ?: [MUMessageBubbleTableViewCell outgoingBubbleColorAtViewportProgress:0.65 traitCollection:self.traitCollection];
    }
    return [self incomingBubbleColor];
}

- (void)applyConfiguration:(MUMessageCellConfiguration *)config animateTailMorph:(BOOL)animateTail {
    if (!config) {
        _hasConfiguration = NO;
        _config = [MUMessageCellConfiguration new];
        _cachedLayout = nil;
        _selectionBubbleRect = CGRectZero;
        if (_invisibleInkView) [_invisibleInkView setConcealedState:NO];
        _slidingClusterContainer.hidden = YES;
        _timeSeparatorPillView.hidden = YES;
        _timeSeparatorLabel.hidden = YES;
        _replySwipeIconView.hidden = YES;
        self.isAccessibilityElement = NO;
        self.userInteractionEnabled = NO;
        return;
    }
    BOOL wasGroupedBottom = _hasConfiguration && _config.hasLowerClusterNeighbor;
    _hasConfiguration = YES;
    _config = config;
    _cachedLayout = nil;
    _slidingClusterContainer.hidden = NO;
    _replySwipeIconView.hidden = NO;
    self.isAccessibilityElement = YES;
    self.userInteractionEnabled = YES;
    [self syncImageViews];
    [self syncLinkCard];
    [self syncInvisibleInk];
    [self setSenderIsSpeaking:_config.senderIsSpeaking animated:NO];
    [self setNeedsLayout];
    if (animateTail && wasGroupedBottom != _config.hasLowerClusterNeighbor) {
        [self layoutIfNeeded];
        [_bubbleBackground setFillColor:[self resolvedBubbleColor]
                              rightSide:_config.rightSide
                             groupedTop:_config.hasUpperClusterNeighbor
                          groupedBottom:_config.hasLowerClusterNeighbor
                           animateMorph:YES];
    }
}

- (void)syncImageViews {
    NSUInteger count = _config.imageSizes ? _config.imageSizes.count : _config.images.count;
    while (_imageViews.count > count) {
        [_imageViews.lastObject removeFromSuperview];
        [_imageViews removeLastObject];
    }
    while (_imageViews.count < count) {
        UIImageView *view = [UIImageView new];
        view.contentMode = UIViewContentModeScaleAspectFill;
        view.clipsToBounds = YES;
        view.layer.cornerRadius = 16.0;
        view.layer.cornerCurve = kCACornerCurveContinuous;
        view.layer.borderWidth = 0.5;
        view.layer.borderColor = UIColor.separatorColor.CGColor;
        [_slidingClusterContainer addSubview:view];
        [_imageViews addObject:view];
    }
    for (NSUInteger i = 0; i < count; i++) {
        UIImageView *view = _imageViews[i];
        UIImage *image = i < _config.images.count ? _config.images[i] : nil;
        if (view.image != image) view.image = image;
        view.backgroundColor = image ? UIColor.clearColor : UIColor.tertiarySystemFillColor;
    }
}

- (void)syncLinkCard {
    if (_config.primaryLinkURL) {
        if (!_linkCardView) {
            _linkCardView = [MURichLinkCardView new];
            [_linkCardView addTarget:self action:@selector(linkCardTapped:) forControlEvents:UIControlEventTouchUpInside];
            [_slidingClusterContainer addSubview:_linkCardView];
        }
        _linkCardView.hidden = NO;
        [_linkCardView configureWithURL:_config.primaryLinkURL];
    } else if (_linkCardView) {
        _linkCardView.hidden = YES;
    }
}

- (void)syncInvisibleInk {
    BOOL isInvisibleInk = [_config.effectIdentifier isEqualToString:@"invisible_ink"];
    _textRevealGen++;
    [_textSpotMaskImageView.layer removeAllAnimations];
    _messageLabel.maskView = nil;
    if (isInvisibleInk) {
        if (!_invisibleInkView) {
            _invisibleInkView = [MUInvisibleInkOverlayView new];
            __weak MUMessageBubbleView *weakSelf = self;
            _invisibleInkView.onDidReveal = ^{
                MUMessageBubbleView *strong = weakSelf;
                if (!strong) return;
                strong->_config.invisibleInkRevealed = YES;
                strong->_messageLabel.selectable = YES;
                [strong setNeedsLayout];
                id<MUMessageBubbleTableViewCellDelegate> del = [strong->_cell delegate];
                if ([del respondsToSelector:@selector(messageBubbleTableViewCellDidRevealInvisibleInk:)]) {
                    [del messageBubbleTableViewCellDidRevealInvisibleInk:strong->_cell];
                }
            };
            _invisibleInkView.onBeginSpotReveal = ^(UIImage *textMaskImage, CGPoint positionInOverlay, CGSize emitterSize, CGFloat targetScale, CFTimeInterval spotDuration) {
                MUMessageBubbleView *strong = weakSelf;
                if (!strong) return;
                [strong startTelegramTextSpotRevealWithMaskImage:textMaskImage
                                               positionInOverlay:positionInOverlay
                                                     emitterSize:emitterSize
                                                     targetScale:targetScale
                                                    spotDuration:spotDuration];
            };
            [_slidingClusterContainer addSubview:_invisibleInkView];
        }
        [_slidingClusterContainer bringSubviewToFront:_invisibleInkView];
        [_slidingClusterContainer bringSubviewToFront:_inlineTimestampLabel];
        BOOL concealed = !_config.invisibleInkRevealed;
        [_invisibleInkView setConcealedState:concealed];
        _messageLabel.alpha = concealed ? 0.0 : 1.0;
        _messageLabel.selectable = !concealed;
        for (UIImageView *iv in _imageViews) iv.alpha = _selected ? 0.78 : 1.0;
    } else {
        if (_invisibleInkView) {
            [_invisibleInkView setConcealedState:NO];
        }
        _messageLabel.alpha = 1.0;
        _messageLabel.selectable = YES;
        for (UIImageView *iv in _imageViews) iv.alpha = _selected ? 0.78 : 1.0;
    }
}

// Direct 120Hz port of Telegram-iOS InvisibleInkDustNode.swift lines 209-231 textSpotNode reveal
// (invoked right as the 0.10s fingerAttractor vortex finishes)
- (void)startTelegramTextSpotRevealWithMaskImage:(UIImage *)textMaskImage
                               positionInOverlay:(CGPoint)positionInOverlay
                                     emitterSize:(CGSize)emitterSize
                                     targetScale:(CGFloat)targetScale
                                    spotDuration:(CFTimeInterval)spotDuration {
    NSUInteger gen = ++_textRevealGen;
    _messageLabel.alpha = 1.0;
    if (!textMaskImage || spotDuration <= 0.01 || CGRectIsEmpty(_messageLabel.bounds)) {
        _messageLabel.maskView = nil;
        return;
    }

    if (!_textSpotMaskContainer) {
        _textSpotMaskContainer = [UIView new];
        _textSpotMaskContainer.userInteractionEnabled = NO;
        _textSpotMaskImageView = [UIImageView new];
        _textSpotMaskImageView.contentMode = UIViewContentModeScaleToFill;
        [_textSpotMaskContainer addSubview:_textSpotMaskImageView];
    }

    CGPoint ptInCluster = [_invisibleInkView convertPoint:positionInOverlay toView:_slidingClusterContainer];
    CGPoint ptInText = [_slidingClusterContainer convertPoint:ptInCluster toView:_messageLabel];

    [CATransaction begin];
    [CATransaction setDisableActions:YES];
    _textSpotMaskContainer.frame = _messageLabel.bounds;
    _textSpotMaskImageView.image = textMaskImage;
    _textSpotMaskImageView.alpha = 1.0;
    _textSpotMaskImageView.layer.anchorPoint = CGPointMake(positionInOverlay.x / MAX(1.0, emitterSize.width),
                                                           positionInOverlay.y / MAX(1.0, emitterSize.height));
    _textSpotMaskImageView.bounds = CGRectMake(0.0, 0.0, emitterSize.width * 3.0, emitterSize.height * 3.0);
    _textSpotMaskImageView.layer.position = ptInText;
    _messageLabel.maskView = _textSpotMaskContainer;
    [CATransaction commit];

    CABasicAnimation *alphaAnim = [CABasicAnimation animationWithKeyPath:@"opacity"];
    alphaAnim.fromValue = @(0.0f);
    alphaAnim.toValue = @(1.0f);
    alphaAnim.duration = 0.15;
    MUConfigureProMotionAnimation(alphaAnim);
    [_textSpotMaskImageView.layer addAnimation:alphaAnim forKey:@"tgTextSpotFade"];

    CABasicAnimation *scaleAnim = [CABasicAnimation animationWithKeyPath:@"transform.scale"];
    scaleAnim.fromValue = @(0.3333);
    scaleAnim.toValue = @(targetScale);
    scaleAnim.duration = spotDuration;
    scaleAnim.timingFunction = [CAMediaTimingFunction functionWithName:kCAMediaTimingFunctionEaseInEaseOut];
    scaleAnim.removedOnCompletion = NO;
    scaleAnim.fillMode = kCAFillModeForwards;
    MUConfigureProMotionAnimation(scaleAnim);
    [_textSpotMaskImageView.layer addAnimation:scaleAnim forKey:@"tgTextSpotScale"];

    __weak MUMessageBubbleView *weakSelf = self;
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(spotDuration * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
        MUMessageBubbleView *s2 = weakSelf;
        if (!s2 || s2->_textRevealGen != gen) return;
        s2->_messageLabel.maskView = nil;
        [s2->_textSpotMaskImageView.layer removeAllAnimations];
    });
}

- (void)linkCardTapped:(id)sender {
    if (!_config.primaryLinkURL) return;
    id<MUMessageBubbleTableViewCellDelegate> del = [_cell delegate];
    if ([del respondsToSelector:@selector(messageBubbleTableViewCell:requestedOpenURL:)]) {
        [del messageBubbleTableViewCell:_cell requestedOpenURL:_config.primaryLinkURL];
    }
}

- (void)setSenderIsSpeaking:(BOOL)speaking animated:(BOOL)animated {
    _config.senderIsSpeaking = speaking;
    void (^changes)(void) = ^{
        self->_speakingBadgeView.alpha = (speaking && self->_config.heading.length > 0 && !self->_config.rightSide) ? 1.0 : 0.0;
    };
    if (animated && !UIAccessibilityIsReduceMotionEnabled()) {
        [UIView animateWithDuration:0.20 animations:changes];
    } else {
        changes();
    }
    if (speaking && !UIAccessibilityIsReduceMotionEnabled()) {
        [_speakingBadgeView addSymbolEffect:[NSSymbolVariableColorEffect effect] options:[NSSymbolEffectOptions optionsWithRepeating] animated:YES];
    } else {
        [_speakingBadgeView removeAllSymbolEffectsWithOptions:[NSSymbolEffectOptions optionsWithNonRepeating] animated:NO];
    }
}

- (void)setReplySwipeOffset:(CGFloat)offset {
    if (fabs(_replySwipeOffset - offset) < 0.2) return;
    _replySwipeOffset = MAX(0.0, offset);
    [self updateInteractiveTransforms];
}

- (void)updateInteractiveTransforms {
    if (_extractedForFlight) return;
    _slidingClusterContainer.transform = CGAffineTransformMakeTranslation(_replySwipeOffset, 0);

    CGFloat repProgress = MIN(1.0, _replySwipeOffset / 44.0);
    _replySwipeIconView.alpha = repProgress;
    CGFloat scale = 0.55 + 0.45 * repProgress;
    _replySwipeIconView.transform = CGAffineTransformConcat(CGAffineTransformMakeScale(scale, scale),
                                                            CGAffineTransformMakeTranslation(MIN(28.0, _replySwipeOffset * 0.48), 0));
    _replySwipeIconView.tintColor = repProgress >= 1.0 ? UIColor.systemBlueColor : UIColor.secondaryLabelColor;
}

- (void)setViewportOutgoingColor:(UIColor *)color {
    if (color && [_viewportOutgoingColor isEqual:color]) return;
    _viewportOutgoingColor = color;
    if (_config.rightSide && !_bubbleBackground.hidden) {
        [_bubbleBackground setFillColor:[self resolvedBubbleColor]
                              rightSide:YES
                             groupedTop:_config.hasUpperClusterNeighbor
                          groupedBottom:_config.hasLowerClusterNeighbor
                           animateMorph:NO];
    }
}

- (void)setFlightContentHidden:(BOOL)hidden {
    _flightHidden = hidden;
    if (_extractedForFlight) return;
    [CATransaction begin];
    [CATransaction setDisableActions:YES];
    _slidingClusterContainer.alpha = hidden ? 0.0 : 1.0;
    if (hidden) {
        _timeSeparatorPillView.alpha = 0.0;
        _timeSeparatorLabel.alpha = 0.0;
    } else {
        _timeSeparatorPillView.alpha = 1.0;
        _timeSeparatorLabel.alpha = 1.0;
    }
    [CATransaction commit];
    if (hidden && !_timeSeparatorPillView.hidden && self.window && !UIAccessibilityIsReduceMotionEnabled()) {
        [UIView animateWithDuration:0.26 delay:0.04 options:UIViewAnimationOptionCurveEaseOut animations:^{
            self->_timeSeparatorPillView.alpha = 1.0;
            self->_timeSeparatorLabel.alpha = 1.0;
        } completion:nil];
    }
}

- (BOOL)isFlightContentHidden { return _flightHidden || _extractedForFlight; }

- (BOOL)isInvisibleInkRevealed {
    if (![_config.effectIdentifier isEqualToString:@"invisible_ink"]) return YES;
    return _invisibleInkView ? _invisibleInkView.isRevealed : _config.invisibleInkRevealed;
}

- (void)revealInvisibleInkAtPoint:(CGPoint)pointInView animated:(BOOL)animated {
    if (!_invisibleInkView || _invisibleInkView.isRevealed) return;
    CGPoint ptInOverlay = [self convertPoint:pointInView toView:_invisibleInkView];
    [_invisibleInkView revealFromPoint:ptInOverlay animated:animated];
}

- (void)playBubbleEffect:(NSString *)effectIdentifier {
    if (!effectIdentifier.length || UIAccessibilityIsReduceMotionEnabled()) return;
    if ([effectIdentifier isEqualToString:@"slam"]) {
        CGRect br = _selectionBubbleRect;
        CGPoint bubbleCenter = CGPointMake(CGRectGetMidX(br), CGRectGetMidY(br));
        CGPoint containerCenter = CGPointMake(self.bounds.size.width * 0.5, self.bounds.size.height * 0.5);
        CGFloat dx = bubbleCenter.x - containerCenter.x;
        CGFloat dy = bubbleCenter.y - containerCenter.y;

        NSArray<NSNumber *> *scales = @[@1.52, @0.92, @1.05, @0.99, @1.0];
        NSArray<NSNumber *> *times = @[@0.0, @0.38, @0.62, @0.82, @1.0];
        NSArray<CAMediaTimingFunction *> *funcs = @[
            [CAMediaTimingFunction functionWithName:kCAMediaTimingFunctionEaseIn],
            [CAMediaTimingFunction functionWithName:kCAMediaTimingFunctionEaseOut],
            [CAMediaTimingFunction functionWithName:kCAMediaTimingFunctionEaseInEaseOut],
            [CAMediaTimingFunction functionWithName:kCAMediaTimingFunctionEaseOut]
        ];

        CAKeyframeAnimation *slamScale = [CAKeyframeAnimation animationWithKeyPath:@"transform.scale"];
        slamScale.values = scales;
        slamScale.keyTimes = times;
        slamScale.duration = 0.48;
        slamScale.timingFunctions = funcs;
        MUConfigureProMotionAnimation(slamScale);

        // Compensate container center so the 1.52x slam scales symmetrically around the bubble itself (never clipping off-screen!)
        NSMutableArray<NSValue *> *posOffsets = [NSMutableArray arrayWithCapacity:scales.count];
        for (NSNumber *sNum in scales) {
            CGFloat s = sNum.doubleValue;
            [posOffsets addObject:[NSValue valueWithCGPoint:CGPointMake(dx * (1.0 - s), dy * (1.0 - s))]];
        }
        CAKeyframeAnimation *slamPos = [CAKeyframeAnimation animationWithKeyPath:@"position"];
        slamPos.additive = YES;
        slamPos.values = posOffsets;
        slamPos.keyTimes = times;
        slamPos.duration = 0.48;
        slamPos.timingFunctions = funcs;
        MUConfigureProMotionAnimation(slamPos);

        CAKeyframeAnimation *slamRot = [CAKeyframeAnimation animationWithKeyPath:@"transform.rotation.z"];
        slamRot.values = @[@(_config.rightSide ? -0.06 : 0.06), @(0.02), @(-0.008), @0.0];
        slamRot.keyTimes = @[@0.0, @0.38, @0.68, @1.0];
        slamRot.duration = 0.48;
        MUConfigureProMotionAnimation(slamRot);

        [_slidingClusterContainer.layer addAnimation:slamScale forKey:@"mumbleSlamScale"];
        [_slidingClusterContainer.layer addAnimation:slamPos forKey:@"mumbleSlamPos"];
        [_slidingClusterContainer.layer addAnimation:slamRot forKey:@"mumbleSlamRot"];

        // 120Hz Shockwave dust ring around bubble
        CAShapeLayer *ring = [CAShapeLayer layer];
        CGFloat d = MAX(br.size.width, br.size.height);
        CGRect ringBounds = CGRectMake(0, 0, d, d);
        ring.bounds = ringBounds;
        ring.position = bubbleCenter;
        ring.path = [UIBezierPath bezierPathWithOvalInRect:ringBounds].CGPath;
        ring.fillColor = UIColor.clearColor.CGColor;
        ring.strokeColor = [UIColor.systemBlueColor colorWithAlphaComponent:0.38].CGColor;
        ring.lineWidth = 3.0;
        [self.layer insertSublayer:ring below:_slidingClusterContainer.layer];

        CABasicAnimation *expand = [CABasicAnimation animationWithKeyPath:@"transform.scale"];
        expand.fromValue = @0.5;
        expand.toValue = @1.68;
        CABasicAnimation *fade = [CABasicAnimation animationWithKeyPath:@"opacity"];
        fade.fromValue = @0.85;
        fade.toValue = @0.0;
        CAAnimationGroup *grp = [CAAnimationGroup animation];
        grp.animations = @[expand, fade];
        grp.duration = 0.44;
        grp.beginTime = [ring convertTime:CACurrentMediaTime() fromLayer:nil] + 0.14;
        grp.removedOnCompletion = NO;
        grp.fillMode = kCAFillModeForwards;
        MUConfigureProMotionAnimation(grp);
        [ring addAnimation:grp forKey:@"ring"];
        dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(0.65 * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
            [ring removeFromSuperlayer];
        });
    } else if ([effectIdentifier isEqualToString:@"gentle"]) {
        CASpringAnimation *msgScale = MUTelegramCellSpringAnimation(@"transform.scale", 1.0, 180.0, 24.0, 0.82);
        msgScale.fromValue = @(0.58);
        msgScale.toValue = @(1.0);
        [_messageLabel.layer addAnimation:msgScale forKey:@"tgGentleMsgScale"];

        CABasicAnimation *msgAlpha = [CABasicAnimation animationWithKeyPath:@"opacity"];
        msgAlpha.fromValue = @(0.30);
        msgAlpha.toValue = @(1.0);
        msgAlpha.duration = 0.48;
        MUConfigureProMotionAnimation(msgAlpha);
        [_messageLabel.layer addAnimation:msgAlpha forKey:@"tgGentleMsgAlpha"];

        if (!_bubbleBackground.hidden) {
            CASpringAnimation *bgScale = MUTelegramCellSpringAnimation(@"transform.scale", 1.0, 200.0, 25.0, 0.76);
            bgScale.fromValue = @(0.84);
            bgScale.toValue = @(1.0);
            [_bubbleBackground.layer addAnimation:bgScale forKey:@"tgGentleBgScale"];
        }
    }
}

- (void)layoutSubviews {
    [super layoutSubviews];
    if (!_hasConfiguration) return;
    if (!_extractedForFlight) {
        _slidingClusterContainer.bounds = self.bounds;
        _slidingClusterContainer.center = CGPointMake(self.bounds.size.width * 0.5, self.bounds.size.height * 0.5);
    }

    CGFloat w = self.bounds.size.width;
    UIContentSizeCategory cat = self.traitCollection.preferredContentSizeCategory;
    if (!_cachedLayout || fabs(_cachedLayoutWidth - w) > 0.2 || ![_cachedContentSizeCategory isEqualToString:cat]) {
        _cachedLayoutWidth = w;
        _cachedContentSizeCategory = cat;
        _cachedLayout = MUMessageMeasureWithConfig(_config, w, self.traitCollection);
    }
    MUMessageLayout *layout = _cachedLayout;
    _selectionBubbleRect = layout.bubbleRect;

    // 1. Centered Telegram-Style Translucent Date Pill
    BOOL hasSep = _config.timeSeparatorText.length > 0;
    _timeSeparatorPillView.hidden = !hasSep;
    _timeSeparatorLabel.hidden = !hasSep;
    if (hasSep) {
        _timeSeparatorPillView.frame = layout.timeSeparatorPillRect;
        _timeSeparatorLabel.font = [UIFont systemFontOfSize:[MUMessageFont(UIFontTextStyleCaption2, self.traitCollection) pointSize] weight:UIFontWeightSemibold];
        _timeSeparatorLabel.text = _config.timeSeparatorText;
        _timeSeparatorLabel.frame = layout.timeSeparatorPillRect;
    }

    // 2. Cluster Sender / DM Header + Live Speaking Waveform
    _headingLabel.hidden = _config.heading.length == 0;
    if (!_headingLabel.hidden) {
        UIFont *baseHead = MUMessageFont(UIFontTextStyleCaption1, self.traitCollection);
        _headingLabel.font = _config.isDirectMessage
            ? [UIFont systemFontOfSize:baseHead.pointSize weight:UIFontWeightSemibold]
            : [UIFont systemFontOfSize:baseHead.pointSize weight:UIFontWeightMedium];
        _headingLabel.textColor = _config.isDirectMessage ? UIColor.systemIndigoColor : UIColor.secondaryLabelColor;
        _headingLabel.textAlignment = _config.rightSide ? NSTextAlignmentRight : NSTextAlignmentLeft;
        _headingLabel.text = _config.heading;
        _headingLabel.frame = layout.headingRect;

        if (!_config.rightSide) {
            CGSize fitHead = [_headingLabel sizeThatFits:layout.headingRect.size];
            _speakingBadgeView.frame = CGRectMake(CGRectGetMinX(layout.headingRect) + MIN(fitHead.width, layout.headingRect.size.width - 18.0) + 5.0,
                                                  CGRectGetMidY(layout.headingRect) - 6.0,
                                                  13.0, 12.0);
        }
    } else {
        _speakingBadgeView.alpha = 0.0;
    }

    // 3. Text & Bubble Background
    BOOL isJumboEmoji = layout.jumboEmojiCount > 0;
    _messageLabel.font = MUMessageBodyFont(layout.jumboEmojiCount, self.traitCollection);
    _messageLabel.textColor = (isJumboEmoji || !_config.rightSide) ? UIColor.labelColor : UIColor.whiteColor;
    _messageLabel.linkTextAttributes = @{
        NSForegroundColorAttributeName: _config.rightSide ? UIColor.whiteColor : UIColor.systemBlueColor,
        NSUnderlineStyleAttributeName: @(NSUnderlineStyleSingle)
    };
    if (![_messageLabel.text isEqualToString:_config.message ?: @""]) {
        _messageLabel.text = _config.message;
    }
    _messageLabel.frame = layout.messageRect;

    CGRect backgroundFrame = CGRectZero;
    BOOL hasTextBubble = !CGRectIsEmpty(layout.textBubbleRect);
    if (hasTextBubble) {
        backgroundFrame = CGRectInset(layout.textBubbleRect, -MUMessageTailWidth, 0);
        if (!_config.hasLowerClusterNeighbor && !isJumboEmoji) {
            backgroundFrame.size.height += MUMessageTailDrop;
        }
    }
    _bubbleBackground.frame = backgroundFrame;
    _bubbleBackground.hidden = !hasTextBubble || isJumboEmoji;
    if (!_bubbleBackground.hidden) {
        [_bubbleBackground setFillColor:[self resolvedBubbleColor]
                              rightSide:_config.rightSide
                             groupedTop:_config.hasUpperClusterNeighbor
                          groupedBottom:_config.hasLowerClusterNeighbor
                           animateMorph:NO];
    }
    _bubbleBackground.alpha = _selected ? 0.78 : 1.0;

    // 4. Telegram-iOS Embedded In-Bubble Quoted Reply Block
    BOOL hasReply = _config.replyPreview.length > 0 && !CGRectIsEmpty(layout.replyBlockRect);
    _replyBlockBackground.hidden = !hasReply;
    _replyBarView.hidden = !hasReply;
    _replyAuthorLabel.hidden = !hasReply || _config.replyAuthor.length == 0;
    _replyLabel.hidden = !hasReply;
    if (hasReply) {
        UIFont *replyCap = MUMessageFont(UIFontTextStyleCaption1, self.traitCollection);
        _replyBlockBackground.frame = layout.replyBlockRect;
        _replyBarView.frame = layout.replyBarRect;
        if (_config.rightSide) {
            _replyBlockBackground.backgroundColor = [UIColor colorWithWhite:1.0 alpha:0.15];
            _replyBarView.backgroundColor = UIColor.whiteColor;
            _replyAuthorLabel.textColor = UIColor.whiteColor;
            _replyLabel.textColor = [UIColor colorWithWhite:1.0 alpha:0.86];
        } else {
            _replyBlockBackground.backgroundColor = [UIColor.systemBlueColor colorWithAlphaComponent:0.10];
            _replyBarView.backgroundColor = UIColor.systemBlueColor;
            _replyAuthorLabel.textColor = UIColor.systemBlueColor;
            _replyLabel.textColor = UIColor.secondaryLabelColor;
        }
        if (!_replyAuthorLabel.hidden) {
            _replyAuthorLabel.font = [UIFont systemFontOfSize:replyCap.pointSize weight:UIFontWeightSemibold];
            _replyAuthorLabel.text = _config.replyAuthor;
            _replyAuthorLabel.frame = layout.replyAuthorRect;
        }
        _replyLabel.font = replyCap;
        _replyLabel.text = _config.replyPreview;
        _replyLabel.frame = layout.replyTextRect;
    }

    // 5. Embedded Photos (clean 16pt continuous rounded corners)
    [CATransaction begin];
    [CATransaction setDisableActions:YES];
    for (NSUInteger i = 0; i < _imageViews.count && i < layout.imageRects.count; i++) {
        UIImageView *view = _imageViews[i];
        view.frame = layout.imageRects[i].CGRectValue;
        view.layer.borderColor = [UIColor.separatorColor resolvedColorWithTraitCollection:self.traitCollection].CGColor;
        view.alpha = _selected ? 0.78 : 1.0;
    }
    [CATransaction commit];

    // 6. Telegram-iOS Inline Bottom-Right Timestamp (+ Checkmark on Outgoing)
    NSString *inlineTimeText = MUDisplayInlineTimeString(_config);
    _inlineTimestampLabel.hidden = (inlineTimeText.length == 0 || CGRectIsEmpty(layout.inlineTimeRect));
    if (!_inlineTimestampLabel.hidden) {
        _inlineTimestampLabel.font = MUInlineTimestampFont(self.traitCollection);
        _inlineTimestampLabel.text = inlineTimeText;
        _inlineTimestampLabel.frame = layout.inlineTimeRect;
        if (layout.inlineTimeUsesPill) {
            _inlineTimestampLabel.textAlignment = NSTextAlignmentCenter;
            _inlineTimestampLabel.layer.cornerRadius = layout.inlineTimeRect.size.height * 0.5;
            if (!isJumboEmoji && _imageViews.count > 0) {
                _inlineTimestampLabel.backgroundColor = [UIColor colorWithWhite:0.0 alpha:0.46];
                _inlineTimestampLabel.textColor = UIColor.whiteColor;
            } else {
                _inlineTimestampLabel.backgroundColor = UIColor.tertiarySystemFillColor;
                _inlineTimestampLabel.textColor = UIColor.secondaryLabelColor;
            }
        } else {
            _inlineTimestampLabel.textAlignment = NSTextAlignmentRight;
            _inlineTimestampLabel.backgroundColor = UIColor.clearColor;
            _inlineTimestampLabel.layer.cornerRadius = 0.0;
            _inlineTimestampLabel.textColor = _config.rightSide
                ? [UIColor colorWithWhite:1.0 alpha:0.74]
                : UIColor.tertiaryLabelColor;
        }
        [_slidingClusterContainer bringSubviewToFront:_inlineTimestampLabel];
    }

    // 7. Rich Link Preview Card
    if (_linkCardView && !_linkCardView.hidden) {
        _linkCardView.frame = layout.linkCardRect;
    }

    // 8. Telegram-iOS InvisibleInkDustNode Overlay (Particles strictly over exact text line fragments & media!)
    if (_invisibleInkView && [_config.effectIdentifier isEqualToString:@"invisible_ink"] && !_invisibleInkView.isRevealed) {
        CGRect inkFrame = CGRectNull;
        if (!CGRectIsEmpty(backgroundFrame)) {
            inkFrame = backgroundFrame;
        }
        for (NSValue *imgVal in layout.imageRects) {
            CGRect ir = imgVal.CGRectValue;
            if (!CGRectIsEmpty(ir)) {
                inkFrame = CGRectIsNull(inkFrame) ? ir : CGRectUnion(inkFrame, ir);
            }
        }
        if (CGRectIsNull(inkFrame)) {
            inkFrame = CGRectInset(layout.bubbleRect, -MUMessageTailWidth, 0);
        }
        // Provide airy scatter margin so shockwave-repelled particles disperse freely across and slightly around the bubble
        inkFrame = CGRectInset(inkFrame, -16.0, -14.0);
        _invisibleInkView.frame = inkFrame;

        NSMutableArray<NSValue *> *localLineRects = [NSMutableArray array];
        for (NSValue *lrVal in layout.textLineRectsInMessage) {
            CGRect inCluster = CGRectOffset(lrVal.CGRectValue, layout.messageRect.origin.x, layout.messageRect.origin.y);
            [localLineRects addObject:[NSValue valueWithCGRect:CGRectOffset(inCluster, -inkFrame.origin.x, -inkFrame.origin.y)]];
        }
        NSMutableArray<NSValue *> *localWordRects = [NSMutableArray array];
        for (NSValue *wrVal in (layout.textWordRectsInMessage ?: layout.textLineRectsInMessage)) {
            CGRect inCluster = CGRectOffset(wrVal.CGRectValue, layout.messageRect.origin.x, layout.messageRect.origin.y);
            [localWordRects addObject:[NSValue valueWithCGRect:CGRectOffset(inCluster, -inkFrame.origin.x, -inkFrame.origin.y)]];
        }
        NSMutableArray<NSValue *> *localMediaRects = [NSMutableArray array];
        for (NSValue *imgVal in layout.imageRects) {
            CGRect ir = imgVal.CGRectValue;
            if (!CGRectIsEmpty(ir)) {
                [localMediaRects addObject:[NSValue valueWithCGRect:CGRectOffset(ir, -inkFrame.origin.x, -inkFrame.origin.y)]];
            }
        }
        UIColor *dustColor = (_config.rightSide && !_bubbleBackground.hidden)
            ? UIColor.whiteColor
            : (localMediaRects.count > 0 && _bubbleBackground.hidden ? UIColor.whiteColor : UIColor.labelColor);
        [_invisibleInkView configureWithParticleColor:dustColor
                                   lineRectsInOverlay:localLineRects
                                   wordRectsInOverlay:localWordRects
                                  mediaRectsInOverlay:localMediaRects];
        [_slidingClusterContainer bringSubviewToFront:_invisibleInkView];
        [_slidingClusterContainer bringSubviewToFront:_inlineTimestampLabel];
    }

    // 8. Optional Attachment Footer
    _metadataLabel.hidden = _config.footer.length == 0;
    if (!_metadataLabel.hidden) {
        _metadataLabel.font = MUMessageFont(UIFontTextStyleCaption2, self.traitCollection);
        _metadataLabel.textColor = UIColor.linkColor;
        _metadataLabel.textAlignment = _config.rightSide ? NSTextAlignmentRight : NSTextAlignmentLeft;
        _metadataLabel.text = _config.footer;
        _metadataLabel.frame = layout.metadataRect;
    }

    // 9. Left-Edge Swipe-to-Reply Icon
    _replySwipeIconView.bounds = CGRectMake(0, 0, 26.0, 26.0);
    _replySwipeIconView.center = CGPointMake(-14.0, CGRectGetMidY(layout.bubbleRect));

    // 10. VoiceOver Accessibility Summary
    BOOL spoilerConcealed = ![self isInvisibleInkRevealed];
    NSMutableArray *desc = [NSMutableArray array];
    NSString *accHead = _config.accessibilityHeading ?: _config.heading;
    if (accHead.length) [desc addObject:accHead];
    if (_config.replyPreview.length) [desc addObject:_config.replyPreview];
    if (spoilerConcealed) {
        [desc addObject:NSLocalizedString(@"Invisible Ink", nil)];
    } else if (_config.message.length) {
        [desc addObject:_config.message];
    }
    if (_config.sideTimestampText.length) [desc addObject:_config.sideTimestampText];
    if (_config.footer.length) [desc addObject:_config.footer];
    self.accessibilityLabel = [desc componentsJoinedByString:@", "];
    self.accessibilityTraits = (spoilerConcealed || _config.footer.length || _config.images.count || _config.imageSizes.count || _config.primaryLinkURL)
        ? UIAccessibilityTraitButton
        : UIAccessibilityTraitStaticText;
}

- (CGRect)textBubbleBackgroundFrameInView:(UIView *)targetView {
    if (!CGRectIsEmpty(_bubbleBackground.frame)) {
        return [_slidingClusterContainer convertRect:_bubbleBackground.frame toView:targetView];
    }
    return [_slidingClusterContainer convertRect:CGRectInset(_selectionBubbleRect, -MUMessageTailWidth, 0) toView:targetView];
}

- (BOOL)isJumboEmojiBubble {
    return _bubbleBackground.hidden && _config.message.length > 0 && !_config.images.count && !_config.imageSizes.count && !_config.primaryLinkURL;
}

- (UIView *)extractClusterContainerForFlightTransition {
    [self layoutIfNeeded];
    _extractedForFlight = YES;
    _flightHidden = NO;
    [CATransaction begin];
    [CATransaction setDisableActions:YES];
    _slidingClusterContainer.alpha = 1.0;
    _slidingClusterContainer.transform = CGAffineTransformIdentity;
    if (!_timeSeparatorPillView.hidden) {
        _timeSeparatorPillView.alpha = 0.0;
        _timeSeparatorLabel.alpha = 0.0;
    }
    [CATransaction commit];
    if (!_timeSeparatorPillView.hidden && self.window && !UIAccessibilityIsReduceMotionEnabled()) {
        [UIView animateWithDuration:0.28 delay:0.04 options:UIViewAnimationOptionCurveEaseOut animations:^{
            self->_timeSeparatorPillView.alpha = 1.0;
            self->_timeSeparatorLabel.alpha = 1.0;
        } completion:nil];
    }
    return _slidingClusterContainer;
}

- (void)restoreExtractedClusterContainer {
    if (!_extractedForFlight && _slidingClusterContainer.superview == self) return;
    _extractedForFlight = NO;
    _flightHidden = NO;
    [CATransaction begin];
    [CATransaction setDisableActions:YES];
    [_slidingClusterContainer.layer removeAllAnimations];
    if (_slidingClusterContainer.superview != self) {
        [self insertSubview:_slidingClusterContainer belowSubview:_replySwipeIconView];
    }
    _slidingClusterContainer.bounds = self.bounds;
    _slidingClusterContainer.center = CGPointMake(self.bounds.size.width * 0.5, self.bounds.size.height * 0.5);
    _slidingClusterContainer.alpha = 1.0;
    _timeSeparatorPillView.alpha = 1.0;
    _timeSeparatorLabel.alpha = 1.0;
    [self updateInteractiveTransforms];
    [CATransaction commit];
}

// Direct 120Hz GPU port of ChatMessageBackground.animateFrom(sourceView:transition:) in Telegram-iOS
- (void)animateExtractedMorphFromCapsuleSize:(CGSize)capsuleSize
                     composerContentSnapshot:(UIView *)composerContentSnapshot
                          textFrameInCapsule:(CGRect)textFrameInCapsule
                            initialFillColor:(UIColor *)initialFillColor
                          horizontalDuration:(CFTimeInterval)horizontalDuration
                            verticalDuration:(CFTimeInterval)verticalDuration {
    CGRect bgFrame = !_bubbleBackground.hidden ? _bubbleBackground.frame : CGRectInset(_selectionBubbleRect, -MUMessageTailWidth, 0);
    if (CGRectIsEmpty(bgFrame)) return;

    CGFloat yDelta = bgFrame.size.height - capsuleSize.height;

    if (!_bubbleBackground.hidden) {
        [_bubbleBackground animateFromCapsuleSize:capsuleSize
                                 initialFillColor:initialFillColor
                               horizontalDuration:horizontalDuration
                                 verticalDuration:verticalDuration];
    } else if ([self isJumboEmojiBubble]) {
        CASpringAnimation *emojiPop = MUTelegramCellSpringAnimation(@"transform.scale", 1.0, 300.0, 24.0, verticalDuration);
        emojiPop.fromValue = @(0.42);
        emojiPop.toValue = @(1.0);
        [_messageLabel.layer addAnimation:emojiPop forKey:@"tgJumboEmojiPop"];
    }

    // Cross-fade live GPU composer snapshotView -> live bubble foreground (including live 120Hz InvisibleInk particles!)
    if (composerContentSnapshot) {
        composerContentSnapshot.userInteractionEnabled = NO;
        composerContentSnapshot.frame = CGRectMake(bgFrame.origin.x + MUMessageTailWidth + textFrameInCapsule.origin.x,
                                                   bgFrame.origin.y + yDelta + textFrameInCapsule.origin.y,
                                                   textFrameInCapsule.size.width,
                                                   textFrameInCapsule.size.height);
        [_slidingClusterContainer addSubview:composerContentSnapshot];

        CABasicAnimation *fadeOut = [CABasicAnimation animationWithKeyPath:@"opacity"];
        fadeOut.fromValue = @(1.0f);
        fadeOut.toValue = @(0.0f);
        fadeOut.duration = 0.14;
        fadeOut.fillMode = kCAFillModeForwards;
        fadeOut.removedOnCompletion = NO;
        MUConfigureProMotionAnimation(fadeOut);
        [CATransaction begin];
        [CATransaction setCompletionBlock:^{
            [composerContentSnapshot removeFromSuperview];
        }];
        [composerContentSnapshot.layer addAnimation:fadeOut forKey:@"tgSrcTextFade"];
        [CATransaction commit];
    }

    NSArray<UIView *> *foregroundViews = @[
        _messageLabel,
        _inlineTimestampLabel,
        _replyBlockBackground,
        _replyBarView,
        _replyAuthorLabel,
        _replyLabel
    ];
    for (UIView *fg in foregroundViews) {
        if (!fg || fg.hidden || fg.alpha < 0.01) continue;
        CABasicAnimation *fadeIn = [CABasicAnimation animationWithKeyPath:@"opacity"];
        fadeIn.fromValue = @(0.0f);
        fadeIn.toValue = @(fg.alpha);
        fadeIn.duration = 0.16;
        MUConfigureProMotionAnimation(fadeIn);
        [fg.layer addAnimation:fadeIn forKey:@"tgFgFadeIn"];
    }
    if (_invisibleInkView && !_invisibleInkView.hidden && !_invisibleInkView.isRevealed) {
        CABasicAnimation *dustIn = [CABasicAnimation animationWithKeyPath:@"opacity"];
        dustIn.fromValue = @(0.0f);
        dustIn.toValue = @(1.0f);
        dustIn.duration = 0.18;
        MUConfigureProMotionAnimation(dustIn);
        [_invisibleInkView.layer addAnimation:dustIn forKey:@"tgDustFadeIn"];
    }
}

- (BOOL)attachmentFooterContainsPoint:(CGPoint)point {
    CGPoint local = [self convertPoint:point toView:_slidingClusterContainer];
    return !_metadataLabel.hidden && CGRectContainsPoint(CGRectInset(_metadataLabel.frame, -6, -6), local);
}

- (NSInteger)imageIndexAtPoint:(CGPoint)point {
    CGPoint local = [self convertPoint:point toView:_slidingClusterContainer];
    for (NSUInteger i = 0; i < _imageViews.count; i++) {
        if (CGRectContainsPoint(_imageViews[i].frame, local)) return (NSInteger)i;
    }
    return NSNotFound;
}

- (BOOL)isSelected { return _selected; }
- (void)setSelected:(BOOL)value { _selected = value; [self setNeedsLayout]; }

- (BOOL)isEditMenuVisible {
    return _contextMenuActive || _messageLabel.selectedRange.length > 0;
}

- (void)dismissEditMenu {
    [_contextMenuInteraction dismissMenu];
    _messageLabel.selectedRange = NSMakeRange(0, 0);
    [_messageLabel resignFirstResponder];
}

#pragma mark - UIContextMenuInteractionDelegate (iMessage Blur & Clipped Lift Preview)

- (UITargetedPreview *)targetedBubblePreview {
    UIPreviewParameters *params = [UIPreviewParameters new];
    params.backgroundColor = UIColor.clearColor;
    BOOL textOnlyBubble = !_bubbleBackground.hidden && !CGRectIsEmpty(_bubbleBackground.frame) &&
                          _imageViews.count == 0 && (!_linkCardView || _linkCardView.hidden);
    if (textOnlyBubble) {
        UIBezierPath *shape = [_bubbleBackground currentBubblePath];
        if (shape) {
            UIBezierPath *translated = [shape copy];
            [translated applyTransform:CGAffineTransformMakeTranslation(_bubbleBackground.frame.origin.x, _bubbleBackground.frame.origin.y)];
            params.visiblePath = translated;
        }
    } else if (!CGRectIsEmpty(_selectionBubbleRect)) {
        params.visiblePath = [UIBezierPath bezierPathWithRoundedRect:_selectionBubbleRect cornerRadius:16.0];
    }
    if (_slidingClusterContainer.window != nil) {
        return [[UITargetedPreview alloc] initWithView:_slidingClusterContainer parameters:params];
    }
    CGRect targetFrame = (params.visiblePath && !CGRectIsEmpty(params.visiblePath.bounds))
        ? params.visiblePath.bounds
        : (!CGRectIsEmpty(_selectionBubbleRect) ? _selectionBubbleRect : _slidingClusterContainer.bounds);
    UIPreviewTarget *target = [[UIPreviewTarget alloc] initWithContainer:self center:CGPointMake(CGRectGetMidX(targetFrame), CGRectGetMidY(targetFrame))];
    return [[UITargetedPreview alloc] initWithView:_slidingClusterContainer parameters:params target:target];
}

- (UITargetedPreview *)contextMenuInteraction:(UIContextMenuInteraction *)interaction configuration:(UIContextMenuConfiguration *)configuration highlightPreviewForItemWithIdentifier:(id<NSCopying>)identifier {
    return [self targetedBubblePreview];
}

- (UITargetedPreview *)contextMenuInteraction:(UIContextMenuInteraction *)interaction configuration:(UIContextMenuConfiguration *)configuration dismissalPreviewForItemWithIdentifier:(id<NSCopying>)identifier {
    return [self targetedBubblePreview];
}

- (UIContextMenuConfiguration *)contextMenuInteraction:(UIContextMenuInteraction *)interaction configurationForMenuAtLocation:(CGPoint)location {
    if (!_hasConfiguration || _extractedForFlight) return nil;
    CGRect hitBox = CGRectInset(_selectionBubbleRect, -10.0, -6.0);
    if (!CGRectContainsPoint(hitBox, location)) return nil;

    __weak MUMessageBubbleView *weakSelf = self;
    return [UIContextMenuConfiguration configurationWithIdentifier:nil previewProvider:nil actionProvider:^UIMenu *(NSArray<UIMenuElement *> *suggestedActions) {
        MUMessageBubbleView *strong = weakSelf;
        if (!strong) return nil;
        MUMessageBubbleTableViewCell *cell = strong->_cell;
        id<MUMessageBubbleTableViewCellDelegate> del = [cell delegate];
        NSMutableArray<UIMenuElement *> *actions = [NSMutableArray array];

        if ([del respondsToSelector:@selector(messageBubbleTableViewCellRequestedReply:)]) {
            [actions addObject:[UIAction actionWithTitle:NSLocalizedString(@"Reply", nil)
                                                   image:[UIImage systemImageNamed:@"arrowshape.turn.up.left"]
                                              identifier:nil
                                                 handler:^(__kindof UIAction *action) {
                [del messageBubbleTableViewCellRequestedReply:cell];
            }]];
        }

        if (strong->_config.message.length > 0 && [strong isInvisibleInkRevealed]) {
            [actions addObject:[UIAction actionWithTitle:NSLocalizedString(@"Copy", nil)
                                                   image:[UIImage systemImageNamed:@"doc.on.doc"]
                                              identifier:nil
                                                 handler:^(__kindof UIAction *action) {
                [del messageBubbleTableViewCellRequestedCopy:cell];
            }]];
        }

        if (strong->_config.canDirectMessageSender && [del respondsToSelector:@selector(messageBubbleTableViewCellRequestedDirectMessage:)]) {
            [actions addObject:[UIAction actionWithTitle:NSLocalizedString(@"Direct Message", nil)
                                                   image:[UIImage systemImageNamed:@"bubble.left"]
                                              identifier:nil
                                                 handler:^(__kindof UIAction *action) {
                [del messageBubbleTableViewCellRequestedDirectMessage:cell];
            }]];
        }

        if ((strong->_config.images.count > 0 || strong->_config.imageSizes.count > 0) &&
            [del respondsToSelector:@selector(messageBubbleTableViewCellRequestedImageViewer:)]) {
            [actions addObject:[UIAction actionWithTitle:NSLocalizedString(@"View Image", nil)
                                                   image:[UIImage systemImageNamed:@"photo"]
                                              identifier:nil
                                                 handler:^(__kindof UIAction *action) {
                [del messageBubbleTableViewCellRequestedImageViewer:cell];
            }]];
        }

        if (strong->_config.primaryLinkURL && [del respondsToSelector:@selector(messageBubbleTableViewCell:requestedOpenURL:)]) {
            NSURL *targetURL = strong->_config.primaryLinkURL;
            [actions addObject:[UIAction actionWithTitle:NSLocalizedString(@"Open Link", nil)
                                                   image:[UIImage systemImageNamed:@"safari"]
                                              identifier:nil
                                                 handler:^(__kindof UIAction *action) {
                [del messageBubbleTableViewCell:cell requestedOpenURL:targetURL];
            }]];
        }

        UIAction *delAction = [UIAction actionWithTitle:NSLocalizedString(@"Delete", nil)
                                                  image:[UIImage systemImageNamed:@"trash"]
                                             identifier:nil
                                                handler:^(__kindof UIAction *action) {
            [del messageBubbleTableViewCellRequestedDeletion:cell];
        }];
        delAction.attributes = UIMenuElementAttributesDestructive;
        [actions addObject:delAction];

        return [UIMenu menuWithTitle:@"" children:actions];
    }];
}

- (void)contextMenuInteraction:(UIContextMenuInteraction *)interaction willDisplayMenuForConfiguration:(UIContextMenuConfiguration *)configuration animator:(id<UIContextMenuInteractionAnimating>)animator {
    _contextMenuActive = YES;
}

- (void)contextMenuInteraction:(UIContextMenuInteraction *)interaction willEndForConfiguration:(UIContextMenuConfiguration *)configuration animator:(id<UIContextMenuInteractionAnimating>)animator {
    _contextMenuActive = NO;
    [self setSelected:NO];
}

- (UIMenu *)textView:(UITextView *)textView editMenuForTextInRange:(NSRange)range suggestedActions:(NSArray<UIMenuElement *> *)suggestedActions {
    UIAction *delete = [UIAction actionWithTitle:NSLocalizedString(@"Delete", nil)
                                           image:[UIImage systemImageNamed:@"trash"]
                                      identifier:nil
                                         handler:^(__kindof UIAction *action) {
        [[self->_cell delegate] messageBubbleTableViewCellRequestedDeletion:self->_cell];
    }];
    delete.attributes = UIMenuElementAttributesDestructive;
    return [UIMenu menuWithChildren:[suggestedActions arrayByAddingObject:delete]];
}

- (BOOL)accessibilityActivate {
    if (![self isInvisibleInkRevealed]) {
        [self revealInvisibleInkAtPoint:CGPointMake(CGRectGetMidX(_selectionBubbleRect), CGRectGetMidY(_selectionBubbleRect)) animated:YES];
        return YES;
    }
    if (!_config.footer.length && !_config.images.count && !_config.imageSizes.count && !_config.primaryLinkURL) return NO;
    [[_cell delegate] messageBubbleTableViewCellRequestedAttachmentViewer:_cell];
    return YES;
}

- (NSArray<UIAccessibilityCustomAction *> *)accessibilityCustomActions {
    if (!_hasConfiguration) return @[];
    NSMutableArray *acts = [NSMutableArray array];
    if ([[_cell delegate] respondsToSelector:@selector(messageBubbleTableViewCellRequestedReply:)]) {
        [acts addObject:[[UIAccessibilityCustomAction alloc] initWithName:NSLocalizedString(@"Reply", nil) target:self selector:@selector(accessibilityReply)]];
    }
    if (_config.message.length > 0 && [self isInvisibleInkRevealed]) {
        [acts addObject:[[UIAccessibilityCustomAction alloc] initWithName:NSLocalizedString(@"Copy", nil) target:self selector:@selector(accessibilityCopy)]];
    }
    [acts addObject:[[UIAccessibilityCustomAction alloc] initWithName:NSLocalizedString(@"Delete", nil) target:self selector:@selector(accessibilityDelete)]];
    return acts;
}

- (BOOL)accessibilityReply { [[_cell delegate] messageBubbleTableViewCellRequestedReply:_cell]; return YES; }
- (BOOL)accessibilityCopy { [[_cell delegate] messageBubbleTableViewCellRequestedCopy:_cell]; return YES; }
- (BOOL)accessibilityDelete { [[_cell delegate] messageBubbleTableViewCellRequestedDeletion:_cell]; return YES; }

@end

#pragma mark - Table View Cell Wrapper

@interface MUMessageBubbleTableViewCell () <UIGestureRecognizerDelegate> {
    MUMessageBubbleView *_bubbleView;
    UIPanGestureRecognizer *_replySwipeRecognizer;
    BOOL _replyThresholdCrossed;
    __weak id<MUMessageBubbleTableViewCellDelegate> _delegate;
}
@end

@implementation MUMessageBubbleTableViewCell

+ (UIColor *)outgoingBubbleColorAtViewportProgress:(CGFloat)progress traitCollection:(UITraitCollection *)traits {
    CGFloat t = MIN(1.0, MAX(0.0, progress));
    BOOL dark = (traits.userInterfaceStyle == UIUserInterfaceStyleDark);
    // Authentic iMessage sky-to-royal vertical viewport gradient
    CGFloat rTop = dark ? 0.14 : 0.15, gTop = dark ? 0.60 : 0.65, bTop = 1.00;
    CGFloat rBot = dark ? 0.04 : 0.00, gBot = dark ? 0.39 : 0.43, bBot = dark ? 0.96 : 0.98;
    return [UIColor colorWithRed:(rTop + (rBot - rTop) * t)
                           green:(gTop + (gBot - gTop) * t)
                            blue:(bBot + (bTop - bBot) * (1.0 - t))
                           alpha:1.0];
}

+ (CGFloat)heightForCellWithConfiguration:(MUMessageCellConfiguration *)config width:(CGFloat)width traitCollection:(UITraitCollection *)traits {
    if (!config) return 0.0;
    return MUMessageMeasureWithConfig(config, width, traits).height;
}

- (id)initWithReuseIdentifier:(NSString *)reuseIdentifier {
    if ((self = [super initWithStyle:UITableViewCellStyleDefault reuseIdentifier:reuseIdentifier])) {
        self.selectionStyle = UITableViewCellSelectionStyleNone;
        self.backgroundColor = UIColor.clearColor;
        self.clipsToBounds = NO;
        self.contentView.clipsToBounds = NO;

        _bubbleView = [[MUMessageBubbleView alloc] initWithFrame:self.contentView.bounds andTableViewCell:self];
        _bubbleView.autoresizingMask = UIViewAutoresizingFlexibleWidth | UIViewAutoresizingFlexibleHeight;
        [self.contentView addSubview:_bubbleView];

        UITapGestureRecognizer *tap = [[UITapGestureRecognizer alloc] initWithTarget:self action:@selector(handleBubbleTap:)];
        tap.delegate = self;
        [_bubbleView addGestureRecognizer:tap];

        _replySwipeRecognizer = [[UIPanGestureRecognizer alloc] initWithTarget:self action:@selector(handleReplySwipe:)];
        _replySwipeRecognizer.delegate = self;
        [_bubbleView addGestureRecognizer:_replySwipeRecognizer];
    }
    return self;
}

- (void)prepareForReuse {
    [super prepareForReuse];
    [self.contentView.layer removeAllAnimations];
    self.contentView.transform = CGAffineTransformIdentity;
    self.contentView.alpha = 1.0;
    [_bubbleView restoreExtractedClusterContainer];
    [_bubbleView dismissEditMenu];
    [_bubbleView setSelected:NO];
    [_bubbleView setFlightContentHidden:NO];
    [_bubbleView setReplySwipeOffset:0];
    _delegate = nil;
}

- (BOOL)gestureRecognizerShouldBegin:(UIGestureRecognizer *)gestureRecognizer {
    if (![_bubbleView hasConfiguration]) return NO;
    if (gestureRecognizer == _replySwipeRecognizer) {
        CGPoint v = [_replySwipeRecognizer velocityInView:_bubbleView];
        // Right-swipe on a bubble triggers iMessage quick quote-reply without interfering with vertical scroll
        return v.x > 25.0 && fabs(v.x) > fabs(v.y) * 1.4;
    }
    return YES;
}

- (BOOL)gestureRecognizer:(UIGestureRecognizer *)gestureRecognizer shouldReceiveTouch:(UITouch *)touch {
    if (![_bubbleView hasConfiguration]) return NO;
    if ([gestureRecognizer isKindOfClass:UITapGestureRecognizer.class]) {
        for (UIView *view = touch.view; view && view != self; view = view.superview) {
            if ([view isKindOfClass:UITextView.class] || [view isKindOfClass:UIControl.class] || [view isKindOfClass:MUInvisibleInkOverlayView.class]) {
                return NO;
            }
        }
        CGPoint point = [touch locationInView:_bubbleView];
        return [_bubbleView imageIndexAtPoint:point] != NSNotFound || [_bubbleView attachmentFooterContainsPoint:point];
    }
    return YES;
}

- (void)handleBubbleTap:(UITapGestureRecognizer *)tap {
    if ([_bubbleView isSelected]) return;
    CGPoint pt = [tap locationInView:_bubbleView];
    if ([_bubbleView imageIndexAtPoint:pt] != NSNotFound && [_delegate respondsToSelector:@selector(messageBubbleTableViewCellRequestedImageViewer:)]) {
        [_delegate messageBubbleTableViewCellRequestedImageViewer:self];
        return;
    }
    [_delegate messageBubbleTableViewCellRequestedAttachmentViewer:self];
}

- (void)handleReplySwipe:(UIPanGestureRecognizer *)pan {
    switch (pan.state) {
        case UIGestureRecognizerStateBegan:
            _replyThresholdCrossed = NO;
            break;
        case UIGestureRecognizerStateChanged: {
            CGFloat tx = MAX(0.0, [pan translationInView:_bubbleView].x);
            CGFloat damped = tx <= 48.0 ? tx * 0.85 : 40.8 + (tx - 48.0) * 0.22;
            [_bubbleView setReplySwipeOffset:MIN(68.0, damped)];
            if (damped >= 42.0 && !_replyThresholdCrossed) {
                _replyThresholdCrossed = YES;
                UIImpactFeedbackGenerator *gen = [[UIImpactFeedbackGenerator alloc] initWithStyle:UIImpactFeedbackStyleMedium];
                [gen impactOccurred];
            } else if (damped < 36.0) {
                _replyThresholdCrossed = NO;
            }
            break;
        }
        case UIGestureRecognizerStateEnded:
        case UIGestureRecognizerStateCancelled: {
            BOOL shouldReply = _replyThresholdCrossed && pan.state == UIGestureRecognizerStateEnded;
            _replyThresholdCrossed = NO;
            [UIView animateWithDuration:0.32 delay:0 usingSpringWithDamping:0.78 initialSpringVelocity:0 options:UIViewAnimationOptionBeginFromCurrentState animations:^{
                [self->_bubbleView setReplySwipeOffset:0.0];
            } completion:nil];
            if (shouldReply && [_delegate respondsToSelector:@selector(messageBubbleTableViewCellRequestedReply:)]) {
                [_delegate messageBubbleTableViewCellRequestedReply:self];
            }
            break;
        }
        default:
            break;
    }
}

- (void)applyConfiguration:(MUMessageCellConfiguration *)config animateTailMorph:(BOOL)animateTail {
    [_bubbleView applyConfiguration:config animateTailMorph:animateTail];
}

- (void)updateViewportGradientInScrollView:(UIScrollView *)scrollView {
    if (!scrollView || CGRectIsEmpty(scrollView.bounds)) return;
    CGRect cellInScroll = [self convertRect:self.bounds toView:scrollView];
    CGFloat visibleTop = scrollView.contentOffset.y + scrollView.adjustedContentInset.top;
    CGFloat visibleH = MAX(1.0, scrollView.bounds.size.height - scrollView.adjustedContentInset.top - scrollView.adjustedContentInset.bottom);
    CGFloat rawProgress = (CGRectGetMidY(cellInScroll) - visibleTop) / visibleH;
    CGFloat quantized = round(MIN(1.0, MAX(0.0, rawProgress)) * 32.0) / 32.0;
    UIColor *gradColor = [MUMessageBubbleTableViewCell outgoingBubbleColorAtViewportProgress:quantized traitCollection:self.traitCollection];
    [_bubbleView setViewportOutgoingColor:gradColor];
}

- (void)setSenderIsSpeaking:(BOOL)speaking animated:(BOOL)animated { [_bubbleView setSenderIsSpeaking:speaking animated:animated]; }
- (void)setFlightContentHidden:(BOOL)hidden { [_bubbleView setFlightContentHidden:hidden]; }
- (BOOL)isFlightContentHidden { return [_bubbleView isFlightContentHidden]; }
- (BOOL)isInvisibleInkRevealed { return [_bubbleView isInvisibleInkRevealed]; }
- (void)revealInvisibleInkAtPoint:(CGPoint)pointInCell animated:(BOOL)animated {
    CGPoint pt = [self convertPoint:pointInCell toView:_bubbleView];
    [_bubbleView revealInvisibleInkAtPoint:pt animated:animated];
}
- (void)playBubbleEffect:(NSString *)effectIdentifier { [_bubbleView playBubbleEffect:effectIdentifier]; }

- (void)setDelegate:(id<MUMessageBubbleTableViewCellDelegate>)delegate { _delegate = delegate; }
- (id<MUMessageBubbleTableViewCellDelegate>)delegate { return _delegate; }

- (CGRect)textBubbleBackgroundFrameInView:(UIView *)targetView {
    [self layoutIfNeeded];
    [_bubbleView layoutIfNeeded];
    return [_bubbleView textBubbleBackgroundFrameInView:targetView];
}

- (BOOL)isJumboEmojiBubble { return [_bubbleView isJumboEmojiBubble]; }
- (UIView *)extractClusterContainerForFlightTransition { return [_bubbleView extractClusterContainerForFlightTransition]; }
- (void)restoreExtractedClusterContainer { [_bubbleView restoreExtractedClusterContainer]; }
- (void)animateExtractedMorphFromCapsuleSize:(CGSize)capsuleSize
                     composerContentSnapshot:(UIView *)composerContentSnapshot
                          textFrameInCapsule:(CGRect)textFrameInCapsule
                            initialFillColor:(UIColor *)initialFillColor
                          horizontalDuration:(CFTimeInterval)horizontalDuration
                            verticalDuration:(CFTimeInterval)verticalDuration {
    [_bubbleView animateExtractedMorphFromCapsuleSize:capsuleSize
                              composerContentSnapshot:composerContentSnapshot
                                   textFrameInCapsule:textFrameInCapsule
                                     initialFillColor:initialFillColor
                                   horizontalDuration:horizontalDuration
                                     verticalDuration:verticalDuration];
}

- (BOOL)isEditMenuVisible { return [_bubbleView isEditMenuVisible]; }
- (void)dismissEditMenu { [_bubbleView dismissEditMenu]; }
- (void)setSelected:(BOOL)value { [_bubbleView setSelected:value]; }
- (BOOL)isSelected { return [_bubbleView isSelected]; }

@end
