// Copyright 2009-2026 The 'Mumble for iOS' Developers. All rights reserved.
// Use of this source code is governed by the BSD-style license in LICENSE.
// Third-party attributions (see Resources/Legal.txt):
// - `TextSpeckle.png` & CAEmitterLayer spoiler parameters adapted from SpoilerViewExample (MIT, Artem Novichkov).
// - 9-slice bubble transition (`ChatMessageBackground`) & word-segmented dust reveal (`InvisibleInkDustNode`)
//   adapted from Telegram for iOS (Copyright Telegram Messenger Inc.).

#import "MUMessageBubbleTableViewCell.h"
#import "MUInterface.h"
#import <CoreText/CoreText.h>
#import <QuartzCore/QuartzCore.h>
#import <dlfcn.h>
#import <arpa/inet.h>

static const CGFloat MUMessageInset = 12.0, MUMessagePaddingH = 12.0, MUMessagePaddingV = 7.5;
static const CGFloat MUMessageTailWidth = 6.0, MUMessageTailDrop = 1.5, MURichLinkCardHeight = 62.0;

static inline void MUAfter(CFTimeInterval sec, dispatch_block_t b) { dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(sec * NSEC_PER_SEC)), dispatch_get_main_queue(), b); }
static inline void MUAddCellSpring(CALayer *l, NSString *k, NSString *kp, id f, id t, CGFloat st, CGFloat d, CFTimeInterval dur) { [l addAnimation:MUMakeProMotionSpring(kp, f, t, st, d, dur, NO, 0.0, NO) forKey:k]; }
static inline BOOL MUSetFrameVisible(UIView *v, CGRect f, BOOL vis) { v.hidden = !vis; if (vis && !CGRectEqualToRect(v.frame, f)) v.frame = f; return vis; }
static inline CGFloat MUAlignX(BOOL rightSide, CGFloat x, CGFloat boxW, CGFloat itemW) { return rightSide ? (x + boxW - itemW) : x; }
static inline void MUCurve(UIBezierPath *p, CGFloat x, CGFloat y, CGFloat c1x, CGFloat c1y, CGFloat c2x, CGFloat c2y) { [p addCurveToPoint:CGPointMake(x, y) controlPoint1:CGPointMake(c1x, c1y) controlPoint2:CGPointMake(c2x, c2y)]; }

static void MUAddRectMorphSprings(CALayer *l, NSString *pfx, CGRect f, CGRect t, CFTimeInterval hDur, CFTimeInterval vDur) {
    MUAddCellSpring(l, [pfx stringByAppendingString:@"W"], @"bounds.size.width", @(f.size.width), @(t.size.width), 400.0, 40.0, hDur);
    MUAddCellSpring(l, [pfx stringByAppendingString:@"H"], @"bounds.size.height", @(f.size.height), @(t.size.height), 300.0, 26.0, vDur);
    MUAddCellSpring(l, [pfx stringByAppendingString:@"X"], @"position.x", @(CGRectGetMidX(f)), @(CGRectGetMidX(t)), 400.0, 40.0, hDur);
    MUAddCellSpring(l, [pfx stringByAppendingString:@"Y"], @"position.y", @(CGRectGetMidY(f)), @(CGRectGetMidY(t)), 300.0, 26.0, vDur);
}
static CAKeyframeAnimation *MUMakeKeyframe(NSString *kp, NSArray *vals, NSArray<NSNumber *> *times, CFTimeInterval dur, NSArray<CAMediaTimingFunction *> *funcs, BOOL add) {
    CAKeyframeAnimation *a = [CAKeyframeAnimation animationWithKeyPath:kp];
    a.values = vals; a.keyTimes = times; a.duration = dur; a.additive = add; if (funcs) a.timingFunctions = funcs;
    MUConfigureProMotion(a); return a;
}
static void MUStartRadialSpotMask(UIView *host, UIView *maskBox, UIImageView *spot, UIImage *img, CGSize emitSz, CGPoint anchor, CGPoint pos, CGFloat scale, CFTimeInterval dur, NSString *scaleKey, UIView *fadeView, NSString *fadeKey, float f0, float f1) {
    CGSize sz = CGSizeMake(MAX(1.0, emitSz.width), MAX(1.0, emitSz.height));
    MUDisableActions(^{
        maskBox.frame = host.bounds; spot.image = img; spot.alpha = 1.0;
        spot.layer.anchorPoint = CGPointMake(anchor.x / sz.width, anchor.y / sz.height);
        spot.bounds = CGRectMake(0.0, 0.0, sz.width * 3.0, sz.height * 3.0); spot.layer.position = pos;
        if (fadeView != spot) { fadeView.frame = maskBox.bounds; fadeView.alpha = f1; }
        host.maskView = maskBox;
    });
    MUAddBasicAnim(spot.layer, scaleKey, @"transform.scale", @(0.3333), @(scale), dur, kCAMediaTimingFunctionEaseInEaseOut, YES, nil);
    MUAddBasicAnim(fadeView.layer, fadeKey, @"opacity", @(f0), @(f1), 0.15, nil, NO, nil);
}
static inline UIImage *MURenderImage(CGSize sz, CGFloat scale, void (^draw)(UIGraphicsImageRendererContext *ctx)) {
    UIGraphicsImageRendererFormat *f = scale > 0.0 ? [UIGraphicsImageRendererFormat defaultFormat] : [UIGraphicsImageRendererFormat preferredFormat];
    if (scale > 0.0) f.scale = scale; f.opaque = NO;
    return [[[UIGraphicsImageRenderer alloc] initWithSize:sz format:f] imageWithActions:draw];
}
static inline UIImageView *MUSymbolImageView(NSString *sym, CGFloat pt, UIImageSymbolWeight w, UIColor *tint, CGFloat alpha) {
    UIImageView *iv = [[UIImageView alloc] initWithImage:[UIImage systemImageNamed:sym withConfiguration:[UIImageSymbolConfiguration configurationWithPointSize:pt weight:w]]];
    iv.tintColor = tint; iv.alpha = alpha; return iv;
}
static NSArray<NSValue *> *MUOffsetRectValues(NSArray<NSValue *> *rects, CGFloat dx, CGFloat dy) {
    NSMutableArray<NSValue *> *out = [NSMutableArray arrayWithCapacity:rects.count];
    for (NSValue *v in rects) { CGRect r = v.CGRectValue; if (!CGRectIsEmpty(r)) [out addObject:[NSValue valueWithCGRect:CGRectOffset(r, dx, dy)]]; }
    return out;
}

@implementation MUMessageCellConfiguration
@end

// Identical 9-segment Bezier topology whether tailed or grouped-tailless (Telegram-iOS silhouette).
static UIBezierPath *MUMessageBubblePathWithCluster(CGSize sz, BOOL rightSide, BOOL gTop, BOOL gBot) {
    CGFloat l = MUMessageTailWidth, r = MAX(l + 8.0, sz.width - MUMessageTailWidth);
    CGFloat h = MAX(8.0, sz.height - (gBot ? 0.0 : MUMessageTailDrop)), tb = h + MUMessageTailDrop;
    CGFloat rO = MIN(17.0, MIN((r - l) * 0.5, h * 0.5)), rT = gTop ? MIN(5.5, rO) : rO, rB = gBot ? MIN(5.5, rO) : rO, ik = 1.0 - 0.55228475;
    UIBezierPath *p = [UIBezierPath bezierPath];
    [p moveToPoint:CGPointMake(l + rO, 0)]; [p addLineToPoint:CGPointMake(r - rT, 0)];
    MUCurve(p, r, rT, r - rT * ik, 0, r, rT * ik);
    if (!gBot) {
        [p addLineToPoint:CGPointMake(r, MAX(rT, h - 13.0))];
        MUCurve(p, r + MUMessageTailWidth, tb - 0.5, r, h - 3.2, r + 2.2, tb - 1.2);
        MUCurve(p, r - 8.5, h - 2.2, r + 1.2, tb + 0.6, r - 4.2, h + 0.6);
        MUCurve(p, r - rO, h, r - 11.5, h - 0.3, r - rO + 3.2, h);
    } else {
        [p addLineToPoint:CGPointMake(r, h - rB)];
        MUCurve(p, r, h - rB * 0.55, r, h - rB * 0.85, r, h - rB * 0.70);
        MUCurve(p, r - rB * 0.45, h, r, h - rB * 0.20, r - rB * 0.20, h);
        MUCurve(p, r - rB, h, r - rB * 0.65, h, r - rB * 0.85, h);
    }
    [p addLineToPoint:CGPointMake(l + rO, h)]; MUCurve(p, l, h - rO, l + rO * ik, h, l, h - rO * ik);
    [p addLineToPoint:CGPointMake(l, rO)]; MUCurve(p, l + rO, 0, l, rO * ik, l + rO * ik, 0);
    [p closePath];
    if (!rightSide) [p applyTransform:CGAffineTransformMake(-1, 0, 0, 1, sz.width, 0)];
    return p;
}

static inline BOOL MUIsEmojiBaseScalar(uint32_t c) {
    return (c >= 0x1F300 && c <= 0x1FAFF) || (c >= 0x2600 && c <= 0x27BF) || (c >= 0x1F000 && c <= 0x1F02F) ||
           (c >= 0x23E9 && c <= 0x23FA) || c == 0x2B50 || c == 0x2B55 || c == 0x231A || c == 0x231B;
}

// Zero-alloc stack scanner returning 1..3 when text consists purely of 1..3 emojis (Jumbo Emoji).
static NSUInteger MUJumboEmojiCount(NSString *text) {
    NSUInteger len = text.length; if (!len || len > 36) return 0;
    unichar buf[36]; [text getCharacters:buf range:NSMakeRange(0, len)];
    if ((buf[0] >= 'A' && buf[0] <= 'Z') || (buf[0] >= 'a' && buf[0] <= 'z')) return 0;
    uint32_t cps[36]; NSUInteger n = 0, count = 0;
    for (NSUInteger i = 0; i < len; ) {
        unichar u = buf[i++];
        cps[n++] = (u >= 0xD800 && u <= 0xDBFF && i < len && buf[i] >= 0xDC00 && buf[i] <= 0xDFFF)
            ? (0x10000u + (((uint32_t)(u - 0xD800) << 10) | (uint32_t)(buf[i++] - 0xDC00))) : u;
    }
    for (NSUInteger i = 0; i < n; ) {
        uint32_t c = cps[i];
        if (c == ' ' || c == '\t' || c == '\n' || c == '\r' || c == 0x00A0 || c == 0x200B) { i++; continue; }
        if ((c >= '0' && c <= '9') || c == '#' || c == '*') {
            NSUInteger j = i + 1 + (i + 1 < n && cps[i + 1] == 0xFE0F ? 1 : 0);
            if (j < n && cps[j] == 0x20E3) { i = j + 1; if (++count > 3) return 0; continue; }
            return 0;
        }
        if (c >= 0x1F1E6 && c <= 0x1F1FF) {
            if (i + 1 < n && cps[i + 1] >= 0x1F1E6 && cps[i + 1] <= 0x1F1FF) { i += 2; if (++count > 3) return 0; continue; }
            return 0;
        }
        if (!MUIsEmojiBaseScalar(c)) {
            if (c >= 0x80 && i + 1 < n && cps[i + 1] == 0xFE0F) { i += 2; if (++count > 3) return 0; continue; }
            return 0;
        }
        for (i++; i < n; ) {
            uint32_t nx = cps[i];
            if (nx == 0xFE0F || nx == 0xFE0E || nx == 0x20E3 || (nx >= 0x1F3FB && nx <= 0x1F3FF) || (nx >= 0xE0020 && nx <= 0xE007F)) i++;
            else if (nx == 0x200D && i + 1 < n && MUIsEmojiBaseScalar(cps[i + 1])) i += 2;
            else break;
        }
        if (++count > 3) return 0;
    }
    return count;
}

static UIColor *MUOutgoingGradientColorForStep(BOOL dark, NSInteger step) {
    static UIColor *sGradientLUT[2][33]; static dispatch_once_t o;
    dispatch_once(&o, ^{
        const CGFloat rT[2] = {0.15, 0.14}, gT[2] = {0.65, 0.60}, bT[2] = {1.00, 1.00}, rB[2] = {0.00, 0.04}, gB[2] = {0.43, 0.39}, bB[2] = {0.98, 0.96};
        for (int d = 0; d < 2; d++) for (int i = 0; i <= 32; i++) {
            CGFloat t = (CGFloat)i / 32.0;
            sGradientLUT[d][i] = [UIColor colorWithRed:rT[d] + (rB[d] - rT[d]) * t green:gT[d] + (gB[d] - gT[d]) * t blue:bB[d] + (bT[d] - bB[d]) * (1.0 - t) alpha:1.0];
        }
    });
    return sGradientLUT[dark ? 1 : 0][step < 0 ? 0 : (step > 32 ? 32 : step)];
}

#pragma mark - 120Hz GPU 9-Slice Bubble Background View

static UIImage *MUBubbleStretchableTemplateImage(BOOL rightSide, BOOL gTop, BOOL gBot) {
    static UIImage *sTpl[8]; static dispatch_once_t o;
    dispatch_once(&o, ^{
        for (int idx = 0; idx < 8; idx++) {
            BOOL rs = (idx & 4) != 0, gt = (idx & 2) != 0, gb = (idx & 1) != 0;
            CGSize sz = CGSizeMake(50.0, gb ? 35.0 : 36.5);
            UIImage *raw = MURenderImage(sz, 3.0, ^(UIGraphicsImageRendererContext *ctx) { [UIColor.whiteColor setFill]; [MUMessageBubblePathWithCluster(sz, rs, gt, gb) fill]; });
            sTpl[idx] = [[raw resizableImageWithCapInsets:UIEdgeInsetsMake(17.0, 24.0, gb ? 17.0 : 18.5, 24.0) resizingMode:UIImageResizingModeStretch] imageWithRenderingMode:UIImageRenderingModeAlwaysTemplate];
        }
    });
    return sTpl[(rightSide ? 4 : 0) | (gTop ? 2 : 0) | (gBot ? 1 : 0)];
}

@interface MUMessageBubbleBackgroundView : UIView
@end
@implementation MUMessageBubbleBackgroundView {
    UIImageView *_imageView; BOOL _hasConfiguredShape, _rightSide, _groupedTop, _groupedBottom;
    UIBezierPath *_cachedPath; CGSize _cachedPathSize;
}
- (instancetype)initWithFrame:(CGRect)frame {
    if ((self = [super initWithFrame:frame])) {
        self.opaque = NO; self.userInteractionEnabled = NO; self.clipsToBounds = NO;
        _imageView = [[UIImageView alloc] initWithFrame:self.bounds];
        _imageView.autoresizingMask = UIViewAutoresizingFlexibleWidth | UIViewAutoresizingFlexibleHeight;
        _imageView.userInteractionEnabled = NO; [self addSubview:_imageView];
    }
    return self;
}
- (UIBezierPath *)currentBubblePath {
    CGSize sz = self.bounds.size; if (sz.width <= 2.0 * MUMessageTailWidth || sz.height <= 4.0) return nil;
    if (!_cachedPath || !CGSizeEqualToSize(_cachedPathSize, sz)) { _cachedPathSize = sz; _cachedPath = MUMessageBubblePathWithCluster(sz, _rightSide, _groupedTop, _groupedBottom); }
    return _cachedPath;
}
- (void)setFillColor:(UIColor *)color rightSide:(BOOL)rs groupedTop:(BOOL)gt groupedBottom:(BOOL)gb animateMorph:(BOOL)morph {
    BOOL changed = (!_hasConfiguredShape || _rightSide != rs || _groupedTop != gt || _groupedBottom != gb);
    UIImage *prev = _imageView.image; UIColor *prevTint = _imageView.tintColor;
    _hasConfiguredShape = YES; _rightSide = rs; _groupedTop = gt; _groupedBottom = gb;
    if (color && ![_imageView.tintColor isEqual:color]) _imageView.tintColor = color;
    if (!changed) return;
    _cachedPath = nil; UIImage *next = MUBubbleStretchableTemplateImage(rs, gt, gb);
    if (morph && prev && prev != next && !CGRectIsEmpty(self.bounds) && !UIAccessibilityIsReduceMotionEnabled()) {
        UIImageView *ghost = [[UIImageView alloc] initWithFrame:_imageView.frame];
        ghost.image = prev; ghost.tintColor = prevTint ?: color; ghost.userInteractionEnabled = NO;
        [self addSubview:ghost]; _imageView.image = next;
        MUAddBasicAnim(_imageView.layer, @"tgTailFadeIn", @"opacity", @0.0f, @1.0f, 0.20, nil, NO, nil);
        MUAddBasicAnim(ghost.layer, @"tgTailFadeOut", @"opacity", @1.0f, @0.0f, 0.22, nil, YES, ^{ [ghost removeFromSuperview]; });
    } else _imageView.image = next;
}
- (void)animateFromCapsuleSize:(CGSize)cap initialFillColor:(UIColor *)fill horizontalDuration:(CFTimeInterval)hDur verticalDuration:(CFTimeInterval)vDur {
    CGSize tgt = self.bounds.size; if (tgt.width <= 2.0 * MUMessageTailWidth || tgt.height <= 4.0) return;
    CGFloat dy = tgt.height - cap.height;
    CGRect srcCap = CGRectMake(MUMessageTailWidth, dy, cap.width, cap.height);
    CGRect dstBody = CGRectMake(MUMessageTailWidth, 0.0, MAX(8.0, tgt.width - 2.0 * MUMessageTailWidth), MAX(8.0, tgt.height - (_groupedBottom ? 0.0 : MUMessageTailDrop)));
    UIView *capV = [[UIView alloc] initWithFrame:srcCap]; capV.userInteractionEnabled = NO;
    MUStyleContinuousLayer(capV, fill ?: UIColor.secondarySystemFillColor, MIN(18.0, cap.height * 0.5), NO); [self addSubview:capV];
    MUAddBasicAnim(_imageView.layer, @"tgBgAlphaIn", @"opacity", @0.0f, @1.0f, 0.10, nil, NO, nil);
    MUAddRectMorphSprings(_imageView.layer, @"tgBg", CGRectMake(0.0, dy, cap.width + 2.0 * MUMessageTailWidth, cap.height), CGRectMake(0.0, 0.0, tgt.width, tgt.height), hDur, vDur);
    MUDisableActions(^{ capV.frame = dstBody; capV.alpha = 0.0; });
    MUAddRectMorphSprings(capV.layer, @"tgSrcCap", srcCap, dstBody, hDur, vDur);
    MUAddBasicAnim(capV.layer, @"tgSrcCapFade", @"opacity", @1.0f, @0.0f, 0.15, nil, YES, ^{ [capV removeFromSuperview]; });
}
@end

#pragma mark - CoreText Fast Path & TextKit Word Extraction

static void MUMeasureTextWithCoreText(NSString *text, UIFont *font, CGFloat maxW, CGFloat *outW, CGFloat *outH, CGFloat *outLastW) {
    if (!text.length || !font || maxW <= 1.0) { *outW = *outH = *outLastW = 0.0; return; }
    CFAttributedStringRef attr = CFAttributedStringCreate(kCFAllocatorDefault, (__bridge CFStringRef)text, (__bridge CFDictionaryRef)@{(__bridge id)kCTFontAttributeName: font});
    CTFramesetterRef fs = attr ? CTFramesetterCreateWithAttributedString(attr) : NULL; if (attr) CFRelease(attr);
    if (!fs) { *outW = *outH = *outLastW = 0.0; return; }
    CGSize fit = CTFramesetterSuggestFrameSizeWithConstraints(fs, CFRangeMake(0, 0), NULL, CGSizeMake(maxW, CGFLOAT_MAX), NULL);
    CGFloat w = ceil(fit.width), h = MAX(ceil(fit.height), ceil(font.lineHeight)), lastW = w;
    if (h > font.lineHeight * 1.35) {
        if ([text hasSuffix:@"\n"]) lastW = 0.0;
        else {
            CGPathRef path = CGPathCreateWithRect(CGRectMake(0, 0, maxW, h + font.lineHeight * 4.0 + 64.0), NULL);
            CTFrameRef frame = CTFramesetterCreateFrame(fs, CFRangeMake(0, 0), path, NULL); CGPathRelease(path);
            if (frame) {
                CFArrayRef lines = CTFrameGetLines(frame); CFIndex cnt = CFArrayGetCount(lines);
                if (cnt > 0) { CTLineRef last = (CTLineRef)CFArrayGetValueAtIndex(lines, cnt - 1); lastW = ceil(CTLineGetTypographicBounds(last, NULL, NULL, NULL) - CTLineGetTrailingWhitespaceWidth(last)); }
                CFRelease(frame);
            }
        }
    }
    CFRelease(fs);
    *outW = MIN(ceil(maxW), w); *outH = h; *outLastW = MAX(0.0, lastW);
}

static void MUTextExtractLineAndWordRects(NSString *text, UIFont *font, CGFloat maxW, NSArray<NSValue *> **outLines, NSArray<NSValue *> **outWords) {
    if (!text.length || !font || maxW <= 1.0) { if (outLines) *outLines = @[]; if (outWords) *outWords = @[]; return; }
    static NSTextStorage *st; static NSLayoutManager *lm; static NSTextContainer *tc; static dispatch_once_t o;
    dispatch_once(&o, ^{
        st = [NSTextStorage new]; lm = [NSLayoutManager new];
        tc = [[NSTextContainer alloc] initWithSize:CGSizeMake(200.0, CGFLOAT_MAX)]; tc.lineFragmentPadding = 0.0;
        [lm addTextContainer:tc]; [st addLayoutManager:lm];
    });
    if (!NSThread.isMainThread) {
        CGRect fb = [text boundingRectWithSize:CGSizeMake(maxW, CGFLOAT_MAX) options:NSStringDrawingUsesLineFragmentOrigin | NSStringDrawingUsesFontLeading attributes:@{NSFontAttributeName: font} context:nil];
        NSArray<NSValue *> *one = @[[NSValue valueWithCGRect:CGRectMake(0, 0, ceil(fb.size.width), ceil(fb.size.height))]];
        if (outLines) *outLines = one; if (outWords) *outWords = one; return;
    }
    tc.size = CGSizeMake(maxW, CGFLOAT_MAX);
    [st beginEditing]; [st replaceCharactersInRange:NSMakeRange(0, st.length) withString:text];
    [st setAttributes:@{NSFontAttributeName: font} range:NSMakeRange(0, st.length)]; [st endEditing];
    [lm ensureLayoutForTextContainer:tc];
    NSMutableArray<NSValue *> *lines = [NSMutableArray array];
    [lm enumerateLineFragmentsForGlyphRange:[lm glyphRangeForTextContainer:tc] usingBlock:^(CGRect r, CGRect u, NSTextContainer *c, NSRange rng, BOOL *s) {
        if (u.size.width > 0.5 && u.size.height > 0.5) [lines addObject:[NSValue valueWithCGRect:u]];
    }];
    if (outWords) {
        NSMutableArray<NSValue *> *words = [NSMutableArray array];
        [text enumerateSubstringsInRange:NSMakeRange(0, text.length) options:NSStringEnumerationByWords usingBlock:^(NSString *sub, NSRange wr, NSRange enc, BOOL *s) {
            [lm enumerateEnclosingRectsForGlyphRange:[lm glyphRangeForCharacterRange:wr actualCharacterRange:NULL] withinSelectedGlyphRange:NSMakeRange(NSNotFound, 0) inTextContainer:tc usingBlock:^(CGRect r, BOOL *is) {
                if (r.size.width > 0.5 && r.size.height > 0.5) [words addObject:[NSValue valueWithCGRect:CGRectInset(r, -0.5, 0.5)]];
            }];
        }];
        if (!words.count) [words addObjectsFromArray:lines];
        *outWords = words;
    }
    if (outLines) *outLines = lines;
}

#pragma mark - Telegram-iOS InvisibleInkDustNode

static UIImage *MUTelegramTextSpeckleImage(void) {
    static UIImage *s; static dispatch_once_t o;
    dispatch_once(&o, ^{
        NSString *p = [NSBundle.mainBundle pathForResource:@"TextSpeckle" ofType:@"png"];
        s = (p.length ? [UIImage imageWithContentsOfFile:p] : nil) ?: [UIImage imageNamed:@"TextSpeckle.png"] ?: [UIImage imageNamed:@"TextSpeckle"];
        if (!s) s = MURenderImage(CGSizeMake(2, 2), 2.0, ^(UIGraphicsImageRendererContext *ctx) { [UIColor.whiteColor setFill]; [[UIBezierPath bezierPathWithOvalInRect:CGRectMake(0, 0, 2, 2)] fill]; });
    });
    return s;
}
static UIImage *MUGenerateTelegramSpotMaskImage(CGSize origSz, CGPoint pos, BOOL inv) {
    if (origSz.width < 1.0 || origSz.height < 1.0) return nil;
    CGSize sz = origSz; CGFloat sc = 1.0;
    if (MAX(sz.width, sz.height) > 640.0) {
        CGFloat f = 640.0 / MAX(sz.width, sz.height);
        sz = CGSizeMake(MAX(1.0, floor(sz.width * f)), MAX(1.0, floor(sz.height * f)));
        sc = sz.width / origSz.width; pos = CGPointMake(pos.x * sc, pos.y * sc);
    }
    return MURenderImage(sz, 0.0, ^(UIGraphicsImageRendererContext *ctx) {
        CGContextClearRect(ctx.CGContext, CGRectMake(0, 0, sz.width, sz.height));
        CGFloat a0 = inv ? 0.0 : 1.0, a1 = inv ? 1.0 : 0.0, locs[4] = {0.0, 0.7, 0.95, 1.0}, comps[16] = {1,1,1,a0, 1,1,1,a0, 1,1,1,a1, 1,1,1,a1};
        CGColorSpaceRef cs = CGColorSpaceCreateDeviceRGB(); CGGradientRef g = CGGradientCreateWithColorComponents(cs, comps, locs, 4);
        CGContextDrawRadialGradient(ctx.CGContext, g, pos, 0.0, pos, MAX(2.0, MIN(10.0, MIN(sz.width, sz.height) * 0.4) * sc), kCGGradientDrawsAfterEndLocation);
        CGGradientRelease(g); CGColorSpaceRelease(cs);
    });
}

@interface MUInvisibleInkOverlayView : UIView
@property(nonatomic,readonly,getter=isRevealed) BOOL revealed;
@property(nonatomic,readonly) NSUInteger activeParticleCount;
@property(nonatomic,copy) void (^onBeginSpotReveal)(UIImage *mask, CGPoint pos, CGSize emitSz, CGFloat scale, CFTimeInterval dur);
@property(nonatomic,copy) void (^onDidReveal)(void);
@end
@implementation MUInvisibleInkOverlayView {
    UIVisualEffectView *_mediaBlurView;
    UIView *_emitterHostView, *_emitterMaskView, *_emitterMaskFillView;
    CAEmitterLayer *_emitterLayer;
    CAEmitterCell *_emitterCell;
    UIImageView *_emitterSpotView, *_staticReduceMotionView;
    NSArray<NSValue *> *_lineRectsInOverlay, *_wordRectsInOverlay, *_mediaRectsInOverlay, *_appliedWordRects;
    UIColor *_particleColor, *_appliedResolvedColor;
    float _currentBirthRate; CGSize _appliedEmitterSize;
    BOOL _appliedReduceMotion, _appliedLowPower, _hasAppliedEmitterParams, _revealed, _isExploding;
    NSUInteger _revealGeneration;
}
- (instancetype)initWithFrame:(CGRect)frame {
    if ((self = [super initWithFrame:frame])) {
        self.opaque = NO; self.backgroundColor = UIColor.clearColor; self.clipsToBounds = NO;
        _mediaBlurView = [[UIVisualEffectView alloc] initWithEffect:[UIBlurEffect effectWithStyle:UIBlurEffectStyleSystemThinMaterial]];
        _mediaBlurView.userInteractionEnabled = NO; _mediaBlurView.hidden = YES; [self addSubview:_mediaBlurView];
        _emitterHostView = [UIView new]; _emitterHostView.userInteractionEnabled = NO; _emitterHostView.clipsToBounds = YES; [self addSubview:_emitterHostView];
        _emitterMaskView = [UIView new]; _emitterMaskView.userInteractionEnabled = NO;
        _emitterSpotView = [UIImageView new]; _emitterSpotView.contentMode = UIViewContentModeScaleToFill;
        _emitterMaskFillView = [UIView new]; _emitterMaskFillView.backgroundColor = UIColor.whiteColor;
        [_emitterMaskView addSubview:_emitterSpotView]; [_emitterMaskView addSubview:_emitterMaskFillView];

        _emitterCell = [CAEmitterCell emitterCell]; _emitterCell.name = @"dustCell";
        _emitterCell.contents = (__bridge id)MUTelegramTextSpeckleImage().CGImage; _emitterCell.contentsScale = 1.8;
        _emitterCell.emissionRange = (CGFloat)(M_PI * 2.0); _emitterCell.lifetime = 1.0f; _emitterCell.scale = 0.5f;
        _emitterCell.velocityRange = 20.0f; _emitterCell.alphaRange = 0.8f; _emitterCell.alphaSpeed = -0.75f;

        _emitterLayer = [CAEmitterLayer layer]; _emitterLayer.masksToBounds = _emitterLayer.allowsGroupOpacity = YES;
        _emitterLayer.lifetime = 1.0f; _emitterLayer.emitterPosition = CGPointZero; _emitterLayer.seed = arc4random();
        _emitterLayer.emitterSize = CGSizeMake(1.0, 1.0); _emitterLayer.emitterShape = (CAEmitterLayerEmitterShape)@"rectangles";
        _emitterLayer.beginTime = CACurrentMediaTime() - 1.2; _emitterLayer.emitterCells = @[_emitterCell];
        [_emitterHostView.layer addSublayer:_emitterLayer];

        [self addGestureRecognizer:[[UITapGestureRecognizer alloc] initWithTarget:self action:@selector(handleTapGesture:)]];
        __weak MUInvisibleInkOverlayView *ws = self;
        [self registerForTraitChanges:@[UITraitUserInterfaceStyle.class] withHandler:^(__kindof MUInvisibleInkOverlayView *v, UITraitCollection *p) { [ws syncEmitterParametersIfNeeded]; }];
        NSNotificationCenter *nc = NSNotificationCenter.defaultCenter;
        for (NSNotificationName n in @[UIApplicationDidEnterBackgroundNotification, UIApplicationWillEnterForegroundNotification, NSProcessInfoPowerStateDidChangeNotification])
            [nc addObserver:self selector:@selector(onPowerOrAppStateChanged:) name:n object:nil];
    }
    return self;
}
- (void)dealloc { [NSNotificationCenter.defaultCenter removeObserver:self]; }
- (void)onPowerOrAppStateChanged:(NSNotification *)n { [self syncEmitterParametersIfNeeded]; [self updateEmitterPlaybackState]; }
- (BOOL)isRevealed { return _revealed; }
- (NSUInteger)activeParticleCount { return (NSUInteger)lrintf(_currentBirthRate); }
- (BOOL)pointInside:(CGPoint)pt withEvent:(UIEvent *)ev {
    if (_revealed || !self.userInteractionEnabled || self.hidden) return NO;
    for (NSValue *v in _lineRectsInOverlay) if (CGRectContainsPoint(CGRectInset(v.CGRectValue, -12.0, -8.0), pt)) return YES;
    for (NSValue *v in _mediaRectsInOverlay) if (CGRectContainsPoint(v.CGRectValue, pt)) return YES;
    return CGRectContainsPoint(CGRectInset(self.bounds, 12.0, 10.0), pt);
}
- (void)configureWithParticleColor:(UIColor *)color lineRectsInOverlay:(NSArray<NSValue *> *)lines wordRectsInOverlay:(NSArray<NSValue *> *)words mediaRectsInOverlay:(NSArray<NSValue *> *)media {
    _particleColor = color ?: UIColor.whiteColor; _lineRectsInOverlay = [lines copy] ?: @[]; _mediaRectsInOverlay = [media copy] ?: @[];
    NSMutableArray<NSValue *> *comb = [NSMutableArray arrayWithArray:words ?: @[]]; [comb addObjectsFromArray:_mediaRectsInOverlay];
    if (!comb.count && _lineRectsInOverlay.count) [comb addObjectsFromArray:_lineRectsInOverlay];
    _wordRectsInOverlay = comb;
    if (MUSetFrameVisible(_mediaBlurView, self.bounds, _mediaRectsInOverlay.count > 0)) {
        UIBezierPath *mp = [UIBezierPath bezierPath];
        for (NSValue *v in _mediaRectsInOverlay) [mp appendPath:[UIBezierPath bezierPathWithRoundedRect:v.CGRectValue cornerRadius:15.0]];
        CAShapeLayer *m = [CAShapeLayer layer]; m.path = mp.CGPath; _mediaBlurView.layer.mask = m; _mediaBlurView.alpha = _revealed ? 0.0 : 1.0;
    }
    [self syncEmitterParametersIfNeeded]; [self updateEmitterPlaybackState];
}
- (void)updateEmitterPlaybackState {
    BOOL bg = UIApplication.sharedApplication.applicationState == UIApplicationStateBackground;
    BOOL emit = (!bg && !UIAccessibilityIsReduceMotionEnabled() && self.window != nil && !self.hidden && (!_revealed || _isExploding) && _currentBirthRate > 0.0f);
    float r = emit ? 1.0f : 0.0f;
    if (fabsf(_emitterLayer.birthRate - r) > 0.01f || fabsf(_emitterLayer.lifetime - r) > 0.01f)
        MUDisableActions(^{ self->_emitterLayer.lifetime = r; self->_emitterLayer.birthRate = r; });
    static NSString * const kKey = @"tgProMotionEmitterPacing";
    if (emit && ![_emitterLayer animationForKey:kKey]) {
        CABasicAnimation *p = [CABasicAnimation animationWithKeyPath:@"opacity"];
        p.fromValue = @1.0f; p.toValue = @1.0f; p.duration = 1.5; p.repeatCount = HUGE_VALF; p.removedOnCompletion = NO;
        if (NSProcessInfo.processInfo.isLowPowerModeEnabled) p.preferredFrameRateRange = CAFrameRateRangeMake(15.f, 30.f, 30.f);
        else MUConfigureProMotion(p);
        [_emitterLayer addAnimation:p forKey:kKey];
    } else if (!emit && [_emitterLayer animationForKey:kKey]) [_emitterLayer removeAnimationForKey:kKey];
}
- (void)syncEmitterParametersIfNeeded {
    CGSize sz = self.bounds.size; if (sz.width < 2.0 || sz.height < 2.0) return;
    UIColor *res = [(_particleColor ?: UIColor.whiteColor) resolvedColorWithTraitCollection:self.traitCollection];
    BOOL rm = UIAccessibilityIsReduceMotionEnabled(), lpm = NSProcessInfo.processInfo.isLowPowerModeEnabled;
    if (_hasAppliedEmitterParams && CGSizeEqualToSize(sz, _appliedEmitterSize) && _appliedReduceMotion == rm && _appliedLowPower == lpm &&
        [_appliedResolvedColor isEqual:res] && [_appliedWordRects isEqualToArray:_wordRectsInOverlay]) return;
    _hasAppliedEmitterParams = YES; _appliedEmitterSize = sz; _appliedReduceMotion = rm; _appliedLowPower = lpm; _appliedResolvedColor = res; _appliedWordRects = [_wordRectsInOverlay copy];
    float area = 0.0f; for (NSValue *v in _wordRectsInOverlay) { CGRect r = v.CGRectValue; area += (float)(MAX(0.0, r.size.width) * MAX(0.0, r.size.height)); }
    float rate = _wordRectsInOverlay.count > 0 ? (lpm ? fminf(600.0f, fmaxf(120.0f, area * 0.12f)) : fminf(100000.0f, fmaxf(120.0f, area * 0.35f))) : 0.0f;
    _currentBirthRate = rate;
    if (rm) {
        _emitterHostView.hidden = YES; [self updateEmitterPlaybackState];
        if (!_staticReduceMotionView) { _staticReduceMotionView = [UIImageView new]; _staticReduceMotionView.userInteractionEnabled = NO; [self addSubview:_staticReduceMotionView]; }
        MUSetFrameVisible(_staticReduceMotionView, self.bounds, !_revealed);
        _staticReduceMotionView.image = MURenderImage(sz, 0.0, ^(UIGraphicsImageRendererContext *ctx) {
            [res setFill]; uint32_t seed = 0x51F39A17u;
            for (NSValue *val in self->_wordRectsInOverlay) {
                CGRect r = val.CGRectValue; NSInteger dots = (NSInteger)(r.size.width * r.size.height * 0.25);
                for (NSInteger i = 0; i < dots; i++) {
                    seed = seed * 1664525u + 1013904223u; CGFloat x = r.origin.x + ((seed & 0xFFFFu) / 65535.0) * r.size.width;
                    seed = seed * 1664525u + 1013904223u; CGFloat y = r.origin.y + ((seed & 0xFFFFu) / 65535.0) * r.size.height;
                    CGContextFillEllipseInRect(ctx.CGContext, CGRectMake(x, y, 1.1, 1.1));
                }
            }
        });
        return;
    }
    if (_staticReduceMotionView) _staticReduceMotionView.hidden = YES;
    _emitterHostView.hidden = NO; CGColorRef cg = res.CGColor;
    MUDisableActions(^{
        CGRect b = self.bounds;
        self->_emitterHostView.frame = self->_emitterMaskView.frame = self->_emitterMaskFillView.frame = self->_emitterLayer.frame = b;
        self->_emitterCell.color = cg; self->_emitterCell.birthRate = rate;
        @try {
            [self->_emitterLayer setValue:self->_wordRectsInOverlay forKey:@"emitterRects"];
            [self->_emitterLayer setValue:(__bridge id)cg forKeyPath:@"emitterCells.dustCell.color"];
            [self->_emitterLayer setValue:@(rate) forKeyPath:@"emitterCells.dustCell.birthRate"];
        } @catch (__unused NSException *e) {}
    });
    [self updateEmitterPlaybackState];
}
- (void)layoutSubviews { [super layoutSubviews]; [self syncEmitterParametersIfNeeded]; }
- (void)didMoveToWindow { [super didMoveToWindow]; [self syncEmitterParametersIfNeeded]; [self updateEmitterPlaybackState]; }
- (void)setConcealedState:(BOOL)concealed {
    _revealGeneration++; _isExploding = NO; _revealed = !concealed;
    [_emitterSpotView.layer removeAllAnimations]; [_emitterMaskFillView.layer removeAllAnimations];
    _emitterHostView.maskView = nil; self.hidden = !concealed; self.alpha = concealed ? 1.0 : 0.0; self.userInteractionEnabled = concealed;
    if (concealed && !_mediaBlurView.hidden) _mediaBlurView.alpha = 1.0;
    [self syncEmitterParametersIfNeeded]; [self updateEmitterPlaybackState];
}
- (void)handleTapGesture:(UITapGestureRecognizer *)tap { if (!_revealed) [self revealFromPoint:[tap locationInView:self] animated:!UIAccessibilityIsReduceMotionEnabled()]; }
- (void)revealFromPoint:(CGPoint)pos animated:(BOOL)animated {
    if (_revealed) return;
    _revealed = YES; self.userInteractionEnabled = NO; NSUInteger gen = ++_revealGeneration;
    CGSize sz = self.bounds.size; CGPoint pt = CGPointMake(MIN(MAX(0.0, pos.x), sz.width), MIN(MAX(0.0, pos.y), sz.height));
    if (self.window) [[[UIImpactFeedbackGenerator alloc] initWithStyle:UIImpactFeedbackStyleSoft] impactOccurredWithIntensity:0.85];
    if (self.onDidReveal) self.onDidReveal();
    if (!animated || UIAccessibilityIsReduceMotionEnabled() || sz.width < 4.0 || sz.height < 4.0) {
        _isExploding = NO; self.alpha = 0.0; self.hidden = YES;
        if (self.onBeginSpotReveal) self.onBeginSpotReveal(nil, pt, sz, 1.0, 0.0);
        [self updateEmitterPlaybackState]; return;
    }
    _isExploding = YES; [self updateEmitterPlaybackState];
    CGFloat mf = MAX(fabs((pt.x / sz.width - 0.5) * 2.0), fabs((pt.y / sz.height - 0.5) * 2.0)), sAdd = mf * 4.0; CFTimeInterval dAdd = -mf * 0.2;
    if (sz.height > 0.0 && (sz.width / sz.height) < 0.7) { sAdd *= 5.0; dAdd *= 2.0; }
    CGFloat targetScale = 10.5 + sAdd; CFTimeInterval spotDur = MAX(0.28, 0.55 + dAdd);
    __block UIImage *prepT = nil, *prepE = nil;
    dispatch_async(dispatch_get_global_queue(QOS_CLASS_USER_INTERACTIVE, 0), ^{
        UIImage *t = MUGenerateTelegramSpotMaskImage(sz, pt, NO), *e = MUGenerateTelegramSpotMaskImage(sz, pt, YES);
        dispatch_async(dispatch_get_main_queue(), ^{ prepT = t; prepE = e; });
    });
    __weak MUInvisibleInkOverlayView *ws = self;
    MUAfter(0.10, ^{
        MUInvisibleInkOverlayView *s = ws; if (!s || s->_revealGeneration != gen) return;
        UIImage *tM = prepT ?: MUGenerateTelegramSpotMaskImage(sz, pt, NO), *eM = prepE ?: MUGenerateTelegramSpotMaskImage(sz, pt, YES);
        if (s.onBeginSpotReveal) s.onBeginSpotReveal(tM, pt, sz, targetScale, spotDur);
        if (!s->_mediaBlurView.hidden) [UIView animateWithDuration:0.32 animations:^{ s->_mediaBlurView.alpha = 0.0; }];
        MUStartRadialSpotMask(s->_emitterHostView, s->_emitterMaskView, s->_emitterSpotView, eM, sz, pt, pt, targetScale, spotDur, @"tgEmitterSpotScale", s->_emitterMaskFillView, @"tgEmitterFillFade", 1.0f, 0.0f);
        MUAfter(spotDur, ^{ MUInvisibleInkOverlayView *s2 = ws; if (s2 && s2->_revealGeneration == gen) { s2.alpha = 0.0; s2.hidden = YES; s2->_emitterHostView.maskView = nil; [s2 updateEmitterPlaybackState]; } });
    });
    MUAfter(0.80, ^{
        MUInvisibleInkOverlayView *s = ws; if (!s || s->_revealGeneration != gen) return;
        s->_isExploding = NO; [s->_emitterSpotView.layer removeAllAnimations]; [s->_emitterMaskFillView.layer removeAllAnimations]; [s updateEmitterPlaybackState];
    });
}
@end

#pragma mark - Rich Link Preview Card (Backed by LinkPresentation Cache)

@interface NSObject (MULPMetadata)
- (void)setTimeout:(NSTimeInterval)timeout;
- (void)startFetchingMetadataForURL:(NSURL *)url completionHandler:(void (^)(id metadata, NSError *error))handler;
@end

static BOOL MUShouldFetchExternalLinkPreview(NSURL *url) {
    NSString *sc = url.scheme.lowercaseString;
    if (![sc isEqualToString:@"http"] && ![sc isEqualToString:@"https"]) return NO;
    NSString *host = MUTrimmedHost(url.host.lowercaseString ?: @"", YES); if (!host.length) return NO;
    static NSArray<NSString *> *blocked; static dispatch_once_t o;
    dispatch_once(&o, ^{ blocked = @[@"localhost", @"example.com", @"example.org", @"example.net", @"example", @"invalid", @"local", @"internal"]; });
    for (NSString *b in blocked) if ([host isEqualToString:b] || ([host hasSuffix:b] && host.length > b.length && [host characterAtIndex:host.length - b.length - 1] == '.')) return NO;
    struct in_addr v4;
    if (inet_pton(AF_INET, host.UTF8String, &v4) == 1) {
        uint32_t ip = ntohl(v4.s_addr); uint8_t a = ip >> 24, b = (ip >> 16) & 0xFF;
        if (a == 0 || a == 10 || a == 127 || (a == 169 && b == 254) || (a == 172 && b >= 16 && b <= 31) || (a == 192 && b == 168) || (a == 100 && b >= 64 && b <= 127) || a >= 224) return NO;
    }
    struct in6_addr v6;
    if (inet_pton(AF_INET6, host.UTF8String, &v6) == 1 && (IN6_IS_ADDR_UNSPECIFIED(&v6) || IN6_IS_ADDR_LOOPBACK(&v6) || IN6_IS_ADDR_LINKLOCAL(&v6) || IN6_IS_ADDR_SITELOCAL(&v6) || IN6_IS_ADDR_MULTICAST(&v6) || (v6.s6_addr[0] & 0xFE) == 0xFC)) return NO;
    return YES;
}

@interface MURichLinkCardView : UIControl
@property(nonatomic,strong,readonly) NSURL *url;
@end
@implementation MURichLinkCardView {
    NSURL *_url; UIImageView *_iconView, *_chevronView; UILabel *_titleLabel, *_domainLabel;
}
- (instancetype)initWithFrame:(CGRect)frame {
    if ((self = [super initWithFrame:frame])) {
        MUStyleContinuousLayer(self, UIColor.secondarySystemGroupedBackgroundColor, 16.0, YES);
        self.layer.borderWidth = 0.5; self.layer.borderColor = UIColor.separatorColor.CGColor;
        _iconView = [UIImageView new]; _iconView.contentMode = UIViewContentModeScaleAspectFill;
        MUStyleContinuousLayer(_iconView, UIColor.tertiarySystemFillColor, 10.0, YES);
        _titleLabel = MUMakeLabel(1, NSTextAlignmentNatural, UIColor.labelColor, NO);
        _domainLabel = MUMakeLabel(1, NSTextAlignmentNatural, UIColor.secondaryLabelColor, NO);
        _chevronView = MUSymbolImageView(@"chevron.right", 12, UIImageSymbolWeightSemibold, UIColor.tertiaryLabelColor, 1.0);
        _chevronView.contentMode = UIViewContentModeScaleAspectFit;
        for (UIView *v in @[_iconView, _titleLabel, _domainLabel, _chevronView]) [self addSubview:v];
        [self registerForTraitChanges:@[UITraitUserInterfaceStyle.class] withHandler:^(__kindof MURichLinkCardView *c, UITraitCollection *p) {
            c.layer.borderColor = [UIColor.separatorColor resolvedColorWithTraitCollection:c.traitCollection].CGColor;
        }];
    }
    return self;
}
- (void)configureWithURL:(NSURL *)url {
    _url = url; if (!url) return;
    static NSCache<NSString *, NSDictionary *> *sCache; static NSMutableSet<NSString *> *sInFlight; static dispatch_once_t co;
    dispatch_once(&co, ^{ sCache = [NSCache new]; sCache.countLimit = 96; sInFlight = [NSMutableSet set]; });
    NSString *key = url.absoluteString ?: @"", *host = url.host ?: key, *fb = host;
    if (url.path.length > 1) { NSString *last = url.lastPathComponent; if (last.length && ![last isEqualToString:@"/"]) fb = [last stringByRemovingPercentEncoding] ?: last; }
    NSDictionary *cached = [sCache objectForKey:key];
    _titleLabel.font = [UIFont systemFontOfSize:[UIFont preferredFontForTextStyle:UIFontTextStyleSubheadline compatibleWithTraitCollection:self.traitCollection].pointSize weight:UIFontWeightSemibold];
    _domainLabel.font = [UIFont preferredFontForTextStyle:UIFontTextStyleCaption1 compatibleWithTraitCollection:self.traitCollection];
    _titleLabel.text = [cached[@"title"] length] ? cached[@"title"] : fb; _domainLabel.text = host.lowercaseString;
    UIImage *icon = cached[@"icon"];
    _iconView.contentMode = icon ? UIViewContentModeScaleAspectFill : UIViewContentModeCenter;
    _iconView.image = icon ?: [UIImage systemImageNamed:@"safari.fill" withConfiguration:[UIImageSymbolConfiguration configurationWithPointSize:19 weight:UIImageSymbolWeightMedium]];
    if (!icon) _iconView.tintColor = UIColor.systemBlueColor;
    [self setNeedsLayout];

    if (!cached && MUShouldFetchExternalLinkPreview(url) && ![sInFlight containsObject:key]) {
        static Class sProviderCls; static dispatch_once_t po;
        dispatch_once(&po, ^{ dlopen("/System/Library/Frameworks/LinkPresentation.framework/LinkPresentation", RTLD_LAZY); sProviderCls = NSClassFromString(@"LPMetadataProvider"); });
        if (sProviderCls && [sProviderCls instancesRespondToSelector:@selector(startFetchingMetadataForURL:completionHandler:)]) {
            [sInFlight addObject:key]; id provider = [sProviderCls new];
            if ([provider respondsToSelector:@selector(setTimeout:)]) [provider setTimeout:5.0];
            __weak MURichLinkCardView *ws = self;
            [provider startFetchingMetadataForURL:url completionHandler:^(id meta, NSError *err) {
                dispatch_async(dispatch_get_main_queue(), ^{
                    [sInFlight removeObject:key]; if (!meta || err) return;
                    NSMutableDictionary *entry = [NSMutableDictionary dictionary];
                    NSString *title = [meta valueForKey:@"title"];
                    if ([title isKindOfClass:NSString.class] && title.length) entry[@"title"] = title;
                    [sCache setObject:[entry copy] forKey:key];
                    MURichLinkCardView *c = ws;
                    if (c && [c->_url.absoluteString isEqualToString:key] && [entry[@"title"] length]) c->_titleLabel.text = entry[@"title"];
                    NSItemProvider *ip = [meta valueForKey:@"iconProvider"];
                    if ([ip isKindOfClass:NSItemProvider.class] && [ip canLoadObjectOfClass:UIImage.class]) {
                        [ip loadObjectOfClass:UIImage.class completionHandler:^(id<NSItemProviderReading> obj, NSError *ie) {
                            if (![obj isKindOfClass:UIImage.class]) return;
                            dispatch_async(dispatch_get_main_queue(), ^{
                                entry[@"icon"] = obj; [sCache setObject:[entry copy] forKey:key];
                                MURichLinkCardView *c2 = ws;
                                if (c2 && [c2->_url.absoluteString isEqualToString:key]) { c2->_iconView.contentMode = UIViewContentModeScaleAspectFill; c2->_iconView.image = (UIImage *)obj; }
                            });
                        }];
                    }
                });
            }];
        }
    }
}
- (void)layoutSubviews {
    [super layoutSubviews]; CGSize sz = self.bounds.size;
    _iconView.frame = CGRectMake(10.0, (sz.height - 42.0) * 0.5, 42.0, 42.0);
    _chevronView.frame = CGRectMake(sz.width - 22.0, (sz.height - 14.0) * 0.5, 10.0, 14.0);
    CGFloat tx = CGRectGetMaxX(_iconView.frame) + 10.0, tw = MAX(0.0, CGRectGetMinX(_chevronView.frame) - tx - 8.0);
    _titleLabel.frame = CGRectMake(tx, 11.0, tw, 20.0); _domainLabel.frame = CGRectMake(tx, 32.0, tw, 17.0);
}
@end

#pragma mark - Layout Measurement & 64-bit FNV-1a Cache

@interface MUMessageLayout : NSObject
@property(nonatomic) CGRect timeSeparatorPillRect, headingRect, replyBlockRect, replyBarRect, replyAuthorRect, replyTextRect, bubbleRect, textBubbleRect, messageRect, inlineTimeRect, linkCardRect, metadataRect;
@property(nonatomic) CGFloat height, headingTextWidth, measuredWidth;
@property(nonatomic) BOOL inlineTimeUsesPill;
@property(nonatomic) NSUInteger jumboEmojiCount;
@property(nonatomic) uint64_t cacheKey;
@property(nonatomic,copy) UIContentSizeCategory measuredCategory;
@property(nonatomic,copy) NSArray<NSValue *> *textLineRectsInMessage, *textWordRectsInMessage, *imageRects;
@end
@implementation MUMessageLayout
@end

static inline UIFont *MUMessageFont(UIFontTextStyle s, UITraitCollection *tc) { return [UIFont preferredFontForTextStyle:s compatibleWithTraitCollection:tc]; }
static inline UIFont *MUSysFont(UIFontTextStyle s, UIFontWeight w, UITraitCollection *tc) { return [UIFont systemFontOfSize:MUMessageFont(s, tc).pointSize weight:w]; }
static inline UIFont *MUInlineTimestampFont(UITraitCollection *tc) { return [UIFont monospacedDigitSystemFontOfSize:MAX(10.5, MIN(13.0, MUMessageFont(UIFontTextStyleCaption2, tc).pointSize - 0.5)) weight:UIFontWeightRegular]; }
static inline NSString *MUDisplayInlineTimeString(MUMessageCellConfiguration *cfg) { return cfg.sideTimestampText.length ? (cfg.rightSide ? [cfg.sideTimestampText stringByAppendingString:@" ✓"] : cfg.sideTimestampText) : nil; }
static inline UIFont *MUMessageBodyFont(NSUInteger jumbo, UITraitCollection *tc) { return jumbo == 1 ? [UIFont systemFontOfSize:46.0] : (jumbo == 2 ? [UIFont systemFontOfSize:36.0] : (jumbo == 3 ? [UIFont systemFontOfSize:30.0] : MUMessageFont(UIFontTextStyleBody, tc))); }
static CGSize MUMessageTextSize(NSString *text, UIFont *font, CGFloat w) {
    if (!text.length) return CGSizeZero;
    CGRect r = [text boundingRectWithSize:CGSizeMake(MAX(1.0, w), CGFLOAT_MAX) options:NSStringDrawingUsesLineFragmentOrigin | NSStringDrawingUsesFontLeading attributes:@{NSFontAttributeName: font} context:nil];
    return CGSizeMake(ceil(r.size.width), ceil(r.size.height));
}
static inline uint64_t MUFNV64Mix(uint64_t h, uint64_t v) { return (h ^ v) * 1099511628211ULL; }
static uint64_t MUFNV64Str(uint64_t h, NSString *s) {
    h = MUFNV64Mix(h, 0x9E3779B97F4A7C15ULL); NSUInteger len = s.length; if (!len) return h;
    h = MUFNV64Mix(h, len);
    const char *cs = CFStringGetCStringPtr((__bridge CFStringRef)s, kCFStringEncodingUTF8);
    if (cs) { for (const unsigned char *p = (const unsigned char *)cs; *p; p++) h = (h ^ *p) * 1099511628211ULL; return h; }
    unichar buf[128];
    for (NSUInteger pos = 0; pos < len; ) {
        NSUInteger ch = MIN(len - pos, (NSUInteger)128); [s getCharacters:buf range:NSMakeRange(pos, ch)];
        for (NSUInteger i = 0; i < ch; i++) h = (h ^ buf[i]) * 1099511628211ULL;
        pos += ch;
    }
    return h;
}
static NSNumber *MUMessageLayoutCacheKey(MUMessageCellConfiguration *cfg, CGFloat width, UITraitCollection *traits) {
    uint64_t h = MUFNV64Str(MUFNV64Mix(14695981039346656037ULL, (uint64_t)lrint(width * 2.0)), traits.preferredContentSizeCategory);
    if (cfg.cacheToken != 0) return @(MUFNV64Mix(h, cfg.cacheToken));
    h = MUFNV64Mix(h, (cfg.rightSide ? 1 : 0) | (cfg.hasUpperClusterNeighbor ? 2 : 0) | (cfg.hasLowerClusterNeighbor ? 4 : 0) | (cfg.isDirectMessage ? 8 : 0));
    h = MUFNV64Str(MUFNV64Str(MUFNV64Str(MUFNV64Str(h, cfg.effectIdentifier), cfg.timeSeparatorText), cfg.sideTimestampText), cfg.heading);
    h = MUFNV64Str(MUFNV64Str(MUFNV64Str(MUFNV64Str(MUFNV64Str(h, cfg.replyAuthor), cfg.replyPreview), cfg.footer), cfg.primaryLinkURL.absoluteString), cfg.message);
    NSArray *images = (NSArray *)cfg.imageSizes ?: (NSArray *)cfg.images; h = MUFNV64Mix(h, images.count);
    for (id img in images) { CGSize sz = [img isKindOfClass:NSValue.class] ? [img CGSizeValue] : [(UIImage *)img size]; h = MUFNV64Mix(MUFNV64Mix(h, (uint64_t)lrint(sz.width)), (uint64_t)lrint(sz.height)); }
    return @(h);
}

static MUMessageLayout *MUMessageMeasureWithConfig(MUMessageCellConfiguration *cfg, CGFloat width, UITraitCollection *traits) {
    static NSCache<NSNumber *, MUMessageLayout *> *sLayoutCache; static dispatch_once_t lo;
    dispatch_once(&lo, ^{ sLayoutCache = [NSCache new]; sLayoutCache.countLimit = 512; });
    UIContentSizeCategory cat = traits.preferredContentSizeCategory ?: @"";
    NSNumber *cacheKey = MUMessageLayoutCacheKey(cfg, width, traits); uint64_t keyVal = cacheKey.unsignedLongLongValue;
    if ([cfg.precomputedLayout isKindOfClass:MUMessageLayout.class]) {
        MUMessageLayout *pre = (MUMessageLayout *)cfg.precomputedLayout;
        if (pre.cacheKey == keyVal && fabs(pre.measuredWidth - width) <= 0.2 && [pre.measuredCategory isEqualToString:cat]) return pre;
    }
    MUMessageLayout *cached = [sLayoutCache objectForKey:cacheKey];
    if (cached) { cfg.precomputedLayout = cached; return cached; }

    MUMessageLayout *layout = [MUMessageLayout new];
    CGFloat availW = MAX(1.0, width - 2.0 * (MUMessageInset + 6.0)), maxBubbleW = MIN(520.0, availW * 0.80);
    NSArray *images = (NSArray *)cfg.imageSizes ?: (NSArray *)cfg.images;
    BOOL hasReply = cfg.replyPreview.length > 0, hasLinkCard = cfg.primaryLinkURL != nil;
    NSUInteger jumbo = (!images.count && !hasReply && !hasLinkCard) ? MUJumboEmojiCount(cfg.message) : 0;
    layout.jumboEmojiCount = jumbo;

    UIFont *bodyFont = MUMessageBodyFont(jumbo, traits);
    CGFloat padH = jumbo ? 2.0 : MUMessagePaddingH, padV = jumbo ? 2.0 : MUMessagePaddingV, maxTextW = MAX(1.0, maxBubbleW - 2.0 * padH);
    CGFloat textW = 0.0, textH = 0.0, lastLineW = 0.0;
    if ([cfg.effectIdentifier isEqualToString:@"invisible_ink"]) {
        NSArray<NSValue *> *lines = nil, *words = nil;
        MUTextExtractLineAndWordRects(cfg.message, bodyFont, maxTextW, &lines, &words);
        layout.textLineRectsInMessage = lines; layout.textWordRectsInMessage = words;
        for (NSValue *v in lines) { CGRect lr = v.CGRectValue; textW = MAX(textW, ceil(CGRectGetMaxX(lr))); textH = MAX(textH, ceil(CGRectGetMaxY(lr))); }
        if (!lines.count && cfg.message.length) { CGSize fb = MUMessageTextSize(cfg.message, bodyFont, maxTextW); textW = fb.width; textH = fb.height; }
        lastLineW = lines.count ? ceil(lines.lastObject.CGRectValue.size.width) : textW;
    } else if (cfg.message.length) MUMeasureTextWithCoreText(cfg.message, bodyFont, maxTextW, &textW, &textH, &lastLineW);

    NSString *inlineTime = MUDisplayInlineTimeString(cfg);
    CGSize timeSz = inlineTime.length ? MUMessageTextSize(inlineTime, MUInlineTimestampFont(traits), 120.0) : CGSizeZero;
    CGFloat replyInnerW = 0.0, replyH = 0.0;
    UIFont *replyCap = hasReply ? MUMessageFont(UIFontTextStyleCaption1, traits) : nil;
    UIFont *replyAuth = hasReply ? MUSysFont(UIFontTextStyleCaption1, UIFontWeightSemibold, traits) : nil;
    if (hasReply) {
        CGFloat maxRW = MAX(40.0, maxTextW - 18.0);
        CGSize aSz = cfg.replyAuthor.length ? MUMessageTextSize(cfg.replyAuthor, replyAuth, maxRW) : CGSizeZero;
        CGSize pSz = MUMessageTextSize(cfg.replyPreview, replyCap, maxRW);
        replyInnerW = MIN(maxTextW, MAX(aSz.width, MIN(maxRW, pSz.width)) + 18.0);
        replyH = (aSz.height > 0 ? aSz.height + 1.0 : 0.0) + MIN(ceil(replyCap.lineHeight), pSz.height) + 10.0;
    }

    BOOL hasTextBubble = (textH > 0 || hasReply || (!images.count && !hasLinkCard));
    CGFloat extraTimeRowH = 0.0, textBubbleW = 44.0;
    if (jumbo > 0) {
        textBubbleW = MAX(44.0, textW + 4.0);
        if (timeSz.width > 0) { extraTimeRowH = timeSz.height + 6.0; textBubbleW = MAX(textBubbleW, timeSz.width + 14.0); }
    } else if (hasTextBubble) {
        CGFloat baseW = MAX(textW, replyInnerW);
        if (timeSz.width > 0) {
            CGFloat sameLineW = lastLineW + 8.0 + timeSz.width;
            if (textH > 0 && sameLineW <= maxTextW) baseW = MAX(baseW, sameLineW);
            else { baseW = MAX(baseW, timeSz.width + 4.0); extraTimeRowH = timeSz.height + 2.0; }
        }
        textBubbleW = MAX(52.0, baseW + 2.0 * padH);
    }

    CGFloat contentW = hasTextBubble ? textBubbleW : 40.0;
    NSMutableArray<NSValue *> *imgSizes = images.count ? [NSMutableArray arrayWithCapacity:images.count] : nil;
    for (id img in images) {
        CGSize s = [img isKindOfClass:NSValue.class] ? [img CGSizeValue] : [(UIImage *)img size];
        if (s.width <= 0 || s.height <= 0) { [imgSizes addObject:[NSValue valueWithCGSize:CGSizeZero]]; continue; }
        CGFloat sc = MIN(1.0, MIN(maxBubbleW / s.width, 300.0 / s.height));
        s = CGSizeMake(MAX(64.0, floor(s.width * sc)), MAX(48.0, floor(s.height * sc)));
        contentW = MAX(contentW, s.width); [imgSizes addObject:[NSValue valueWithCGSize:s]];
    }
    CGFloat linkW = hasLinkCard ? MIN(maxBubbleW, MAX(236.0, contentW)) : 0.0; if (hasLinkCard) contentW = MAX(contentW, linkW);

    CGFloat y = cfg.hasUpperClusterNeighbor ? 1.5 : 5.0;
    if (cfg.timeSeparatorText.length) {
        y = 8.0; CGSize sSz = MUMessageTextSize(cfg.timeSeparatorText, MUSysFont(UIFontTextStyleCaption2, UIFontWeightSemibold, traits), availW - 24.0);
        CGFloat pw = sSz.width + 20.0, ph = MAX(22.0, sSz.height + 6.0);
        layout.timeSeparatorPillRect = CGRectMake((width - pw) * 0.5, y, pw, ph); y += ph + 8.0;
    }
    if (cfg.heading.length) {
        CGSize hSz = MUMessageTextSize(cfg.heading, MUSysFont(UIFontTextStyleCaption1, cfg.isDirectMessage ? UIFontWeightSemibold : UIFontWeightMedium, traits), availW - 28.0);
        CGFloat ind = cfg.rightSide ? MUMessageInset + 6.0 : MUMessageInset + 12.0;
        layout.headingRect = CGRectMake(ind, y, width - 2.0 * ind, hSz.height); layout.headingTextWidth = hSz.width; y += hSz.height + 3.0;
    }

    CGFloat bubbleW = contentW, x = cfg.rightSide ? (width - MUMessageInset - 6.0 - bubbleW) : (MUMessageInset + 6.0), bubbleY = y;
    CGFloat pillW = timeSz.width + 12.0, pillH = timeSz.height + 4.0;
    if (hasTextBubble) {
        CGFloat tx = MUAlignX(cfg.rightSide, x, bubbleW, textBubbleW);
        if (jumbo > 0) {
            CGFloat boxH = textH + 4.0;
            layout.textBubbleRect = CGRectMake(tx, y, textBubbleW, boxH + extraTimeRowH);
            layout.messageRect = CGRectMake(MUAlignX(cfg.rightSide, tx + 2.0, textBubbleW - 4.0, textW), y + 2.0, textW, textH);
            if (timeSz.width > 0) { layout.inlineTimeRect = CGRectMake(MUAlignX(cfg.rightSide, tx, textBubbleW, pillW), y + boxH + 1.0, pillW, pillH); layout.inlineTimeUsesPill = YES; }
            y += boxH + extraTimeRowH;
        } else {
            CGFloat cy = y + padV;
            if (hasReply) {
                CGFloat bw = textBubbleW - 2.0 * (padH - 2.0), bx = tx + (padH - 2.0), rl = bx + 9.0, rw = MAX(10.0, bw - 14.0), ry = cy + 4.5;
                layout.replyBlockRect = CGRectMake(bx, cy, bw, replyH); layout.replyBarRect = CGRectMake(bx, cy, 3.0, replyH);
                if (cfg.replyAuthor.length) { CGFloat ah = ceil(replyAuth.lineHeight); layout.replyAuthorRect = CGRectMake(rl, ry, rw, ah); ry += ah + 1.0; }
                layout.replyTextRect = CGRectMake(rl, ry, rw, ceil(replyCap.lineHeight)); cy += replyH + (textH > 0 ? 5.0 : 0.0);
            }
            if (textH > 0) { layout.messageRect = CGRectMake(tx + padH, cy, textBubbleW - 2.0 * padH, textH); cy += textH; }
            CGFloat th = MAX(35.0, (cy + extraTimeRowH + padV) - y); layout.textBubbleRect = CGRectMake(tx, y, textBubbleW, th);
            if (timeSz.width > 0) { layout.inlineTimeRect = CGRectMake(CGRectGetMaxX(layout.textBubbleRect) - padH + 2.0 - timeSz.width, CGRectGetMaxY(layout.textBubbleRect) - 5.5 - timeSz.height, timeSz.width, timeSz.height); layout.inlineTimeUsesPill = NO; }
            y += th;
        }
    }
    NSMutableArray<NSValue *> *imgRects = imgSizes.count ? [NSMutableArray arrayWithCapacity:imgSizes.count] : nil;
    for (NSValue *v in imgSizes) {
        CGSize s = v.CGSizeValue; if (y > bubbleY && s.height > 0) y += 4.0;
        [imgRects addObject:[NSValue valueWithCGRect:CGRectMake(MUAlignX(cfg.rightSide, x, bubbleW, s.width), y, s.width, s.height)]]; y += s.height;
    }
    if (!hasTextBubble && imgRects.count && timeSz.width > 0) {
        CGRect li = imgRects.lastObject.CGRectValue;
        layout.inlineTimeRect = CGRectMake(CGRectGetMaxX(li) - pillW - 7.0, CGRectGetMaxY(li) - pillH - 6.0, pillW, pillH); layout.inlineTimeUsesPill = YES;
    }
    if (hasLinkCard) { if (y > bubbleY) y += 4.0; layout.linkCardRect = CGRectMake(MUAlignX(cfg.rightSide, x, bubbleW, linkW), y, linkW, MURichLinkCardHeight); y += MURichLinkCardHeight; }
    layout.bubbleRect = CGRectMake(x, bubbleY, bubbleW, y - bubbleY); layout.imageRects = imgRects ?: @[];
    if (cfg.footer.length) {
        CGSize mSz = MUMessageTextSize(cfg.footer, MUMessageFont(UIFontTextStyleCaption2, traits), availW);
        if (mSz.height > 0) { y += 3.0; layout.metadataRect = CGRectMake(MUMessageInset + 10.0, y, width - 2.0 * (MUMessageInset + 10.0), mSz.height); y += mSz.height; }
    }
    layout.height = ceil(y + (cfg.hasLowerClusterNeighbor ? 1.5 : 5.5));
    layout.measuredWidth = width; layout.measuredCategory = cat; layout.cacheKey = keyVal;
    [sLayoutCache setObject:layout forKey:cacheKey]; cfg.precomputedLayout = layout;
    return layout;
}

#pragma mark - Inner Bubble Content View

@interface MUMessageBubbleView : UIView <UIContextMenuInteractionDelegate, UITextViewDelegate>
@property(nonatomic,readonly) BOOL hasConfiguration;
@end
@implementation MUMessageBubbleView {
    MUMessageCellConfiguration *_config; MUMessageLayout *_cachedLayout;
    BOOL _hasConfiguration, _selected, _contextMenuActive, _flightHidden, _extractedForFlight;
    CGFloat _cachedLayoutWidth, _replySwipeOffset; UIContentSizeCategory _cachedContentSizeCategory;
    CGRect _selectionBubbleRect; NSUInteger _textRevealGen;
    UIColor *_viewportOutgoingColor, *_appliedMsgColor; NSString *_appliedMsgText; UIFont *_appliedMsgFont;
    int8_t _appliedGradientBucket, _appliedMsgRightSide;
    __weak MUMessageBubbleTableViewCell *_cell; UIContextMenuInteraction *_contextMenuInteraction;
    UIView *_timeSeparatorPillView, *_slidingClusterContainer, *_replyBlockBackground, *_replyBarView, *_textSpotMaskContainer;
    UILabel *_timeSeparatorLabel, *_headingLabel, *_replyAuthorLabel, *_replyLabel, *_inlineTimestampLabel, *_metadataLabel;
    UIImageView *_speakingBadgeView, *_textSpotMaskImageView, *_replySwipeIconView;
    MUMessageBubbleBackgroundView *_bubbleBackground; UITextView *_messageLabel;
    NSMutableArray<UIImageView *> *_imageViews; MURichLinkCardView *_linkCardView; MUInvisibleInkOverlayView *_invisibleInkView;
}
@synthesize hasConfiguration = _hasConfiguration;

- (instancetype)initWithFrame:(CGRect)frame andTableViewCell:(MUMessageBubbleTableViewCell *)cell {
    if ((self = [super initWithFrame:frame])) {
        self.opaque = NO; _cell = cell; _config = [MUMessageCellConfiguration new]; _appliedGradientBucket = _appliedMsgRightSide = -1;
        _timeSeparatorPillView = [UIView new]; MUStyleContinuousLayer(_timeSeparatorPillView, UIColor.tertiarySystemFillColor, 11.0, YES);
        _timeSeparatorLabel = MUMakeLabel(1, NSTextAlignmentCenter, UIColor.secondaryLabelColor, NO);
        _slidingClusterContainer = [UIView new]; _slidingClusterContainer.opaque = NO; _slidingClusterContainer.backgroundColor = UIColor.clearColor;
        _replySwipeIconView = MUSymbolImageView(@"arrowshape.turn.up.left.circle.fill", 22, UIImageSymbolWeightMedium, UIColor.secondaryLabelColor, 0.0);
        for (UIView *v in @[_timeSeparatorPillView, _timeSeparatorLabel, _slidingClusterContainer, _replySwipeIconView]) [self addSubview:v];

        _headingLabel = MUMakeLabel(1, NSTextAlignmentNatural, nil, NO);
        _speakingBadgeView = MUSymbolImageView(@"waveform", 11, UIImageSymbolWeightBold, UIColor.systemGreenColor, 0.0);
        _bubbleBackground = [MUMessageBubbleBackgroundView new]; _bubbleBackground.opaque = NO; _bubbleBackground.userInteractionEnabled = NO;
        _replyBlockBackground = [UIView new]; MUStyleContinuousLayer(_replyBlockBackground, nil, 7.0, YES); _replyBlockBackground.userInteractionEnabled = NO; _replyBlockBackground.hidden = YES;
        _replyBarView = [UIView new]; _replyBarView.layer.cornerRadius = 1.5; _replyBarView.userInteractionEnabled = NO; _replyBarView.hidden = YES;
        _replyAuthorLabel = MUMakeLabel(1, NSTextAlignmentNatural, nil, YES); _replyAuthorLabel.userInteractionEnabled = NO;
        _replyLabel = MUMakeLabel(1, NSTextAlignmentNatural, nil, YES); _replyLabel.lineBreakMode = NSLineBreakByTruncatingTail; _replyLabel.userInteractionEnabled = NO;

        _messageLabel = [UITextView new]; _messageLabel.backgroundColor = UIColor.clearColor;
        _messageLabel.editable = NO; _messageLabel.selectable = YES; _messageLabel.scrollEnabled = NO;
        _messageLabel.textContainerInset = UIEdgeInsetsZero; _messageLabel.textContainer.lineFragmentPadding = 0.0;
        _messageLabel.contentInsetAdjustmentBehavior = UIScrollViewContentInsetAdjustmentNever;
        _messageLabel.dataDetectorTypes = UIDataDetectorTypeLink; _messageLabel.delegate = self; _messageLabel.adjustsFontForContentSizeCategory = YES;

        _inlineTimestampLabel = MUMakeLabel(1, NSTextAlignmentCenter, nil, NO); _inlineTimestampLabel.userInteractionEnabled = NO;
        MUStyleContinuousLayer(_inlineTimestampLabel, nil, 0.0, YES);
        _imageViews = [NSMutableArray array]; _metadataLabel = MUMakeLabel(1, NSTextAlignmentNatural, UIColor.linkColor, NO);
        for (UIView *v in @[_headingLabel, _speakingBadgeView, _bubbleBackground, _replyBlockBackground, _replyBarView, _replyAuthorLabel, _replyLabel, _messageLabel, _inlineTimestampLabel, _metadataLabel]) [_slidingClusterContainer addSubview:v];

        _contextMenuInteraction = [[UIContextMenuInteraction alloc] initWithDelegate:self];
        [_slidingClusterContainer addInteraction:_contextMenuInteraction]; self.isAccessibilityElement = YES;
        [self registerForTraitChanges:@[UITraitUserInterfaceStyle.class, UITraitPreferredContentSizeCategory.class, UITraitAccessibilityContrast.class] withHandler:^(__kindof MUMessageBubbleView *v, UITraitCollection *p) {
            v->_appliedGradientBucket = -1; v->_viewportOutgoingColor = nil; [v setNeedsLayout];
        }];
    }
    return self;
}
- (UIColor *)resolvedBubbleColor {
    if (_config.rightSide) return _viewportOutgoingColor ?: MUOutgoingGradientColorForStep(self.traitCollection.userInterfaceStyle == UIUserInterfaceStyleDark, 21);
    if (UIAccessibilityDarkerSystemColorsEnabled()) return UIColor.secondarySystemFillColor;
    static UIColor *sIn; static dispatch_once_t o;
    dispatch_once(&o, ^{ sIn = [UIColor colorWithDynamicProvider:^UIColor *(UITraitCollection *tc) { return tc.userInterfaceStyle == UIUserInterfaceStyleDark ? [UIColor colorWithRed:0.152 green:0.152 blue:0.165 alpha:1.0] : [UIColor colorWithRed:0.914 green:0.914 blue:0.924 alpha:1.0]; }]; });
    return sIn;
}
- (void)applyConfiguration:(MUMessageCellConfiguration *)config animateTailMorph:(BOOL)animateTail {
    if (!config) {
        _hasConfiguration = NO; _config = [MUMessageCellConfiguration new]; _cachedLayout = nil;
        _appliedGradientBucket = -1; _viewportOutgoingColor = nil; _selectionBubbleRect = CGRectZero;
        if (_invisibleInkView) [_invisibleInkView setConcealedState:NO];
        _slidingClusterContainer.hidden = _timeSeparatorPillView.hidden = _timeSeparatorLabel.hidden = _replySwipeIconView.hidden = _bubbleBackground.hidden = YES;
        self.isAccessibilityElement = self.userInteractionEnabled = NO; return;
    }
    BOOL wasGB = _hasConfiguration && _config.hasLowerClusterNeighbor;
    _hasConfiguration = YES; _config = config; _appliedGradientBucket = -1; _viewportOutgoingColor = nil;
    MUMessageLayout *pre = [config.precomputedLayout isKindOfClass:MUMessageLayout.class] ? (MUMessageLayout *)config.precomputedLayout : nil;
    _cachedLayout = pre; _cachedLayoutWidth = pre ? pre.measuredWidth : 0.0; _cachedContentSizeCategory = pre.measuredCategory;
    _bubbleBackground.hidden = pre ? (CGRectIsEmpty(pre.textBubbleRect) || pre.jumboEmojiCount > 0) : NO;
    _slidingClusterContainer.hidden = _replySwipeIconView.hidden = NO; self.isAccessibilityElement = self.userInteractionEnabled = YES;
    [self syncImageViews]; [self syncLinkCard]; [self syncInvisibleInk];
    [self setSenderIsSpeaking:_config.senderIsSpeaking animated:NO]; [self setNeedsLayout];
    if (animateTail && wasGB != _config.hasLowerClusterNeighbor) {
        [self layoutIfNeeded];
        [_bubbleBackground setFillColor:[self resolvedBubbleColor] rightSide:_config.rightSide groupedTop:_config.hasUpperClusterNeighbor groupedBottom:_config.hasLowerClusterNeighbor animateMorph:YES];
    }
}
- (void)syncImageViews {
    NSUInteger count = _config.imageSizes ? _config.imageSizes.count : _config.images.count;
    while (_imageViews.count > count) { [_imageViews.lastObject removeFromSuperview]; [_imageViews removeLastObject]; }
    while (_imageViews.count < count) {
        UIImageView *v = [UIImageView new]; v.contentMode = UIViewContentModeScaleAspectFill;
        MUStyleContinuousLayer(v, nil, 16.0, YES); v.layer.borderWidth = 0.5; v.layer.borderColor = UIColor.separatorColor.CGColor;
        [_slidingClusterContainer addSubview:v]; [_imageViews addObject:v];
    }
    for (NSUInteger i = 0; i < count; i++) {
        UIImageView *v = _imageViews[i]; UIImage *img = i < _config.images.count ? _config.images[i] : nil;
        if (v.image != img) v.image = img; v.backgroundColor = img ? UIColor.clearColor : UIColor.tertiarySystemFillColor;
    }
}
- (void)syncLinkCard {
    if (_config.primaryLinkURL) {
        if (!_linkCardView) { _linkCardView = [MURichLinkCardView new]; [_linkCardView addTarget:self action:@selector(linkCardTapped:) forControlEvents:UIControlEventTouchUpInside]; [_slidingClusterContainer addSubview:_linkCardView]; }
        _linkCardView.hidden = NO; [_linkCardView configureWithURL:_config.primaryLinkURL];
    } else if (_linkCardView) _linkCardView.hidden = YES;
}
- (void)syncInvisibleInk {
    BOOL isInk = [_config.effectIdentifier isEqualToString:@"invisible_ink"];
    _textRevealGen++; [_textSpotMaskImageView.layer removeAllAnimations]; _messageLabel.maskView = nil;
    if (isInk) {
        if (!_invisibleInkView) {
            _invisibleInkView = [MUInvisibleInkOverlayView new]; __weak MUMessageBubbleView *ws = self;
            _invisibleInkView.onDidReveal = ^{
                MUMessageBubbleView *s = ws; if (!s) return;
                s->_config.invisibleInkRevealed = YES; s->_messageLabel.selectable = YES; [s setNeedsLayout];
                id<MUMessageBubbleTableViewCellDelegate> d = s->_cell.delegate;
                if ([d respondsToSelector:@selector(messageBubbleTableViewCellDidRevealInvisibleInk:)]) [d messageBubbleTableViewCellDidRevealInvisibleInk:s->_cell];
            };
            _invisibleInkView.onBeginSpotReveal = ^(UIImage *m, CGPoint p, CGSize sz, CGFloat sc, CFTimeInterval d) { [ws startTelegramTextSpotRevealWithMaskImage:m positionInOverlay:p emitterSize:sz targetScale:sc spotDuration:d]; };
            [_slidingClusterContainer addSubview:_invisibleInkView];
        }
        [_slidingClusterContainer bringSubviewToFront:_invisibleInkView]; [_slidingClusterContainer bringSubviewToFront:_inlineTimestampLabel];
        BOOL concealed = !_config.invisibleInkRevealed; [_invisibleInkView setConcealedState:concealed];
        _messageLabel.alpha = concealed ? 0.0 : 1.0; _messageLabel.selectable = !concealed;
    } else {
        if (_invisibleInkView) [_invisibleInkView setConcealedState:NO];
        _messageLabel.alpha = 1.0; _messageLabel.selectable = YES;
    }
    CGFloat a = _selected ? 0.78 : 1.0; for (UIImageView *iv in _imageViews) iv.alpha = a;
}
- (void)startTelegramTextSpotRevealWithMaskImage:(UIImage *)mask positionInOverlay:(CGPoint)pos emitterSize:(CGSize)sz targetScale:(CGFloat)scale spotDuration:(CFTimeInterval)dur {
    NSUInteger gen = ++_textRevealGen; _messageLabel.alpha = 1.0;
    if (!mask || dur <= 0.01 || CGRectIsEmpty(_messageLabel.bounds)) { _messageLabel.maskView = nil; return; }
    if (!_textSpotMaskContainer) {
        _textSpotMaskContainer = [UIView new]; _textSpotMaskContainer.userInteractionEnabled = NO;
        _textSpotMaskImageView = [UIImageView new]; _textSpotMaskImageView.contentMode = UIViewContentModeScaleToFill;
        [_textSpotMaskContainer addSubview:_textSpotMaskImageView];
    }
    CGPoint pt = [_slidingClusterContainer convertPoint:[_invisibleInkView convertPoint:pos toView:_slidingClusterContainer] toView:_messageLabel];
    MUStartRadialSpotMask(_messageLabel, _textSpotMaskContainer, _textSpotMaskImageView, mask, sz, pos, pt, scale, dur, @"tgTextSpotScale", _textSpotMaskImageView, @"tgTextSpotFade", 0.0f, 1.0f);
    __weak MUMessageBubbleView *ws = self;
    MUAfter(dur, ^{ MUMessageBubbleView *s = ws; if (s && s->_textRevealGen == gen) { s->_messageLabel.maskView = nil; [s->_textSpotMaskImageView.layer removeAllAnimations]; } });
}
- (void)linkCardTapped:(id)sender {
    if (_config.primaryLinkURL && [_cell.delegate respondsToSelector:@selector(messageBubbleTableViewCell:requestedOpenURL:)]) [_cell.delegate messageBubbleTableViewCell:_cell requestedOpenURL:_config.primaryLinkURL];
}
- (void)setSenderIsSpeaking:(BOOL)speaking animated:(BOOL)animated {
    _config.senderIsSpeaking = speaking;
    dispatch_block_t ch = ^{ self->_speakingBadgeView.alpha = (speaking && self->_config.heading.length > 0 && !self->_config.rightSide) ? 1.0 : 0.0; };
    if (animated && !UIAccessibilityIsReduceMotionEnabled()) [UIView animateWithDuration:0.20 animations:ch]; else ch();
    if (speaking && !UIAccessibilityIsReduceMotionEnabled()) [_speakingBadgeView addSymbolEffect:[NSSymbolVariableColorEffect effect] options:[NSSymbolEffectOptions optionsWithRepeating] animated:YES];
    else [_speakingBadgeView removeAllSymbolEffectsWithOptions:[NSSymbolEffectOptions optionsWithNonRepeating] animated:NO];
}
- (void)setReplySwipeOffset:(CGFloat)offset { if (fabs(_replySwipeOffset - offset) >= 0.2) { _replySwipeOffset = MAX(0.0, offset); [self updateInteractiveTransforms]; } }
- (void)updateInteractiveTransforms {
    if (_extractedForFlight) return;
    _slidingClusterContainer.transform = CGAffineTransformMakeTranslation(_replySwipeOffset, 0.0);
    CGFloat p = MIN(1.0, _replySwipeOffset / 44.0), s = 0.55 + 0.45 * p;
    _replySwipeIconView.alpha = p;
    _replySwipeIconView.transform = CGAffineTransformConcat(CGAffineTransformMakeScale(s, s), CGAffineTransformMakeTranslation(MIN(28.0, _replySwipeOffset * 0.48), 0.0));
    _replySwipeIconView.tintColor = p >= 1.0 ? UIColor.systemBlueColor : UIColor.secondaryLabelColor;
}
- (void)updateViewportGradientInScrollView:(UIScrollView *)sv {
    if (!_config.rightSide || _bubbleBackground.hidden || !sv || CGRectIsEmpty(sv.bounds)) return;
    CGRect r = [self convertRect:self.bounds toView:sv];
    CGFloat top = sv.contentOffset.y + sv.adjustedContentInset.top, visH = MAX(1.0, sv.bounds.size.height - sv.adjustedContentInset.top - sv.adjustedContentInset.bottom);
    NSInteger step = (NSInteger)lrint(MIN(1.0, MAX(0.0, (CGRectGetMidY(r) - top) / visH)) * 32.0);
    BOOL dark = (self.traitCollection.userInterfaceStyle == UIUserInterfaceStyleDark);
    int8_t bucket = (int8_t)((dark ? 64 : 0) | step);
    if (bucket == _appliedGradientBucket) return;
    _appliedGradientBucket = bucket;
    UIColor *color = MUOutgoingGradientColorForStep(dark, step); _viewportOutgoingColor = color;
    [_bubbleBackground setFillColor:color rightSide:YES groupedTop:_config.hasUpperClusterNeighbor groupedBottom:_config.hasLowerClusterNeighbor animateMorph:NO];
}
- (void)setFlightContentHidden:(BOOL)hidden {
    _flightHidden = hidden; if (_extractedForFlight) return;
    MUDisableActions(^{ self->_slidingClusterContainer.alpha = self->_timeSeparatorPillView.alpha = self->_timeSeparatorLabel.alpha = hidden ? 0.0 : 1.0; });
    if (hidden && !_timeSeparatorPillView.hidden && self.window && !UIAccessibilityIsReduceMotionEnabled())
        [UIView animateWithDuration:0.26 delay:0.04 options:UIViewAnimationOptionCurveEaseOut animations:^{ self->_timeSeparatorPillView.alpha = self->_timeSeparatorLabel.alpha = 1.0; } completion:nil];
}
- (BOOL)isFlightContentHidden { return _flightHidden || _extractedForFlight; }
- (BOOL)isInvisibleInkRevealed { return ![_config.effectIdentifier isEqualToString:@"invisible_ink"] || (_invisibleInkView ? _invisibleInkView.isRevealed : _config.invisibleInkRevealed); }
- (void)revealInvisibleInkAtPoint:(CGPoint)pt animated:(BOOL)a { if (_invisibleInkView && !_invisibleInkView.isRevealed) [_invisibleInkView revealFromPoint:[self convertPoint:pt toView:_invisibleInkView] animated:a]; }

- (void)playBubbleEffect:(NSString *)effectID {
    if (!effectID.length || UIAccessibilityIsReduceMotionEnabled()) return;
    if ([effectID isEqualToString:@"slam"]) {
        CGRect br = _selectionBubbleRect; CGPoint bc = CGPointMake(CGRectGetMidX(br), CGRectGetMidY(br));
        CGFloat dx = bc.x - self.bounds.size.width * 0.5, dy = bc.y - self.bounds.size.height * 0.5;
        NSArray<NSNumber *> *scales = @[@1.52, @0.92, @1.05, @0.99, @1.0], *times = @[@0.0, @0.38, @0.62, @0.82, @1.0];
        NSArray *funcs = @[[CAMediaTimingFunction functionWithName:kCAMediaTimingFunctionEaseIn], [CAMediaTimingFunction functionWithName:kCAMediaTimingFunctionEaseOut],
                           [CAMediaTimingFunction functionWithName:kCAMediaTimingFunctionEaseInEaseOut], [CAMediaTimingFunction functionWithName:kCAMediaTimingFunctionEaseOut]];
        NSMutableArray<NSValue *> *pos = [NSMutableArray arrayWithCapacity:scales.count];
        for (NSNumber *s in scales) [pos addObject:[NSValue valueWithCGPoint:CGPointMake(dx * (1.0 - s.doubleValue), dy * (1.0 - s.doubleValue))]];
        [_slidingClusterContainer.layer addAnimation:MUMakeKeyframe(@"transform.scale", scales, times, 0.48, funcs, NO) forKey:@"mumbleSlamScale"];
        [_slidingClusterContainer.layer addAnimation:MUMakeKeyframe(@"position", pos, times, 0.48, funcs, YES) forKey:@"mumbleSlamPos"];
        [_slidingClusterContainer.layer addAnimation:MUMakeKeyframe(@"transform.rotation.z", @[@(_config.rightSide ? -0.06 : 0.06), @0.02, @(-0.008), @0.0], @[@0.0, @0.38, @0.68, @1.0], 0.48, nil, NO) forKey:@"mumbleSlamRot"];
        CAShapeLayer *ring = [CAShapeLayer layer]; CGFloat d = MAX(br.size.width, br.size.height); CGRect rb = CGRectMake(0, 0, d, d);
        ring.bounds = rb; ring.position = bc; ring.path = [UIBezierPath bezierPathWithOvalInRect:rb].CGPath;
        ring.fillColor = UIColor.clearColor.CGColor; ring.strokeColor = [UIColor.systemBlueColor colorWithAlphaComponent:0.38].CGColor; ring.lineWidth = 3.0;
        [self.layer insertSublayer:ring below:_slidingClusterContainer.layer];
        CABasicAnimation *exp = [CABasicAnimation animationWithKeyPath:@"transform.scale"]; exp.fromValue = @0.5; exp.toValue = @1.68;
        CABasicAnimation *fade = [CABasicAnimation animationWithKeyPath:@"opacity"]; fade.fromValue = @0.85; fade.toValue = @0.0;
        CAAnimationGroup *grp = [CAAnimationGroup animation]; grp.animations = @[exp, fade]; grp.duration = 0.44;
        grp.beginTime = [ring convertTime:CACurrentMediaTime() fromLayer:nil] + 0.14; grp.removedOnCompletion = NO; grp.fillMode = kCAFillModeForwards;
        MUConfigureProMotion(grp); [ring addAnimation:grp forKey:@"ring"]; MUAfter(0.65, ^{ [ring removeFromSuperlayer]; });
    } else if ([effectID isEqualToString:@"gentle"]) {
        MUAddCellSpring(_messageLabel.layer, @"tgGentleMsgScale", @"transform.scale", @0.58, @1.0, 180.0, 24.0, 0.82);
        MUAddBasicAnim(_messageLabel.layer, @"tgGentleMsgAlpha", @"opacity", @0.30f, @1.0f, 0.48, nil, NO, nil);
        if (!_bubbleBackground.hidden) MUAddCellSpring(_bubbleBackground.layer, @"tgGentleBgScale", @"transform.scale", @0.84, @1.0, 200.0, 25.0, 0.76);
    }
}

- (void)layoutSubviews {
    [super layoutSubviews];
    if (!_hasConfiguration) return;
    if (!_extractedForFlight) { _slidingClusterContainer.bounds = self.bounds; _slidingClusterContainer.center = CGPointMake(self.bounds.size.width * 0.5, self.bounds.size.height * 0.5); }
    CGFloat w = self.bounds.size.width; UIContentSizeCategory cat = self.traitCollection.preferredContentSizeCategory ?: @"";
    if (!_cachedLayout || fabs(_cachedLayoutWidth - w) > 0.2 || ![_cachedContentSizeCategory isEqualToString:cat]) {
        _cachedLayoutWidth = w; _cachedContentSizeCategory = cat; _cachedLayout = MUMessageMeasureWithConfig(_config, w, self.traitCollection);
    }
    MUMessageLayout *layout = _cachedLayout; _selectionBubbleRect = layout.bubbleRect;

    BOOL hasSep = _config.timeSeparatorText.length > 0;
    if (MUSetFrameVisible(_timeSeparatorPillView, layout.timeSeparatorPillRect, hasSep)) {
        _timeSeparatorLabel.font = MUSysFont(UIFontTextStyleCaption2, UIFontWeightSemibold, self.traitCollection); _timeSeparatorLabel.text = _config.timeSeparatorText;
    }
    MUSetFrameVisible(_timeSeparatorLabel, layout.timeSeparatorPillRect, hasSep);

    if (MUSetFrameVisible(_headingLabel, layout.headingRect, _config.heading.length > 0)) {
        _headingLabel.font = MUSysFont(UIFontTextStyleCaption1, _config.isDirectMessage ? UIFontWeightSemibold : UIFontWeightMedium, self.traitCollection);
        _headingLabel.textColor = _config.isDirectMessage ? UIColor.systemIndigoColor : UIColor.secondaryLabelColor;
        _headingLabel.textAlignment = _config.rightSide ? NSTextAlignmentRight : NSTextAlignmentLeft; _headingLabel.text = _config.heading;
        if (!_config.rightSide) _speakingBadgeView.frame = CGRectMake(CGRectGetMinX(layout.headingRect) + MIN(layout.headingTextWidth, layout.headingRect.size.width - 18.0) + 5.0, CGRectGetMidY(layout.headingRect) - 6.0, 13.0, 12.0);
    } else _speakingBadgeView.alpha = 0.0;

    BOOL isJumbo = layout.jumboEmojiCount > 0; NSString *msg = _config.message ?: @"";
    BOOL msgChanged = !(_appliedMsgText == msg || [_appliedMsgText isEqualToString:msg]);
    if (msgChanged) { _appliedMsgText = [msg copy]; _messageLabel.text = msg; }
    UIFont *msgFont = MUMessageBodyFont(layout.jumboEmojiCount, self.traitCollection);
    UIColor *msgColor = (isJumbo || !_config.rightSide) ? UIColor.labelColor : UIColor.whiteColor;
    if (msgChanged || ![_appliedMsgFont isEqual:msgFont]) { _appliedMsgFont = msgFont; _messageLabel.font = msgFont; }
    if (msgChanged || ![_appliedMsgColor isEqual:msgColor]) { _appliedMsgColor = msgColor; _messageLabel.textColor = msgColor; }
    int8_t rFlag = _config.rightSide ? 1 : 0;
    if (_appliedMsgRightSide != rFlag) {
        _appliedMsgRightSide = rFlag; static NSDictionary *sLinkAttrs[2]; static dispatch_once_t o;
        dispatch_once(&o, ^{
            sLinkAttrs[0] = @{NSForegroundColorAttributeName: UIColor.systemBlueColor, NSUnderlineStyleAttributeName: @(NSUnderlineStyleSingle)};
            sLinkAttrs[1] = @{NSForegroundColorAttributeName: UIColor.whiteColor, NSUnderlineStyleAttributeName: @(NSUnderlineStyleSingle)};
        });
        _messageLabel.linkTextAttributes = sLinkAttrs[rFlag];
    }
    if (!CGRectEqualToRect(_messageLabel.frame, layout.messageRect)) _messageLabel.frame = layout.messageRect;

    BOOL hasTextBubble = !CGRectIsEmpty(layout.textBubbleRect);
    CGRect bgFrame = hasTextBubble ? CGRectInset(layout.textBubbleRect, -MUMessageTailWidth, 0.0) : CGRectZero;
    if (hasTextBubble && !_config.hasLowerClusterNeighbor && !isJumbo) bgFrame.size.height += MUMessageTailDrop;
    _bubbleBackground.frame = bgFrame; _bubbleBackground.hidden = !hasTextBubble || isJumbo;
    if (!_bubbleBackground.hidden) [_bubbleBackground setFillColor:[self resolvedBubbleColor] rightSide:_config.rightSide groupedTop:_config.hasUpperClusterNeighbor groupedBottom:_config.hasLowerClusterNeighbor animateMorph:NO];
    _bubbleBackground.alpha = _selected ? 0.78 : 1.0;

    BOOL hasReply = _config.replyPreview.length > 0 && !CGRectIsEmpty(layout.replyBlockRect);
    MUSetFrameVisible(_replyBlockBackground, layout.replyBlockRect, hasReply); MUSetFrameVisible(_replyBarView, layout.replyBarRect, hasReply);
    MUSetFrameVisible(_replyAuthorLabel, layout.replyAuthorRect, hasReply && _config.replyAuthor.length > 0);
    if (MUSetFrameVisible(_replyLabel, layout.replyTextRect, hasReply)) {
        _replyBlockBackground.backgroundColor = _config.rightSide ? [UIColor colorWithWhite:1.0 alpha:0.15] : [UIColor.systemBlueColor colorWithAlphaComponent:0.10];
        _replyBarView.backgroundColor = _replyAuthorLabel.textColor = _config.rightSide ? UIColor.whiteColor : UIColor.systemBlueColor;
        _replyLabel.textColor = _config.rightSide ? [UIColor colorWithWhite:1.0 alpha:0.86] : UIColor.secondaryLabelColor;
        if (!_replyAuthorLabel.hidden) { _replyAuthorLabel.font = MUSysFont(UIFontTextStyleCaption1, UIFontWeightSemibold, self.traitCollection); _replyAuthorLabel.text = _config.replyAuthor; }
        _replyLabel.font = MUMessageFont(UIFontTextStyleCaption1, self.traitCollection); _replyLabel.text = _config.replyPreview;
    }

    if (_imageViews.count) {
        CGColorRef sep = [UIColor.separatorColor resolvedColorWithTraitCollection:self.traitCollection].CGColor; CGFloat a = _selected ? 0.78 : 1.0;
        MUDisableActions(^{ for (NSUInteger i = 0; i < self->_imageViews.count && i < layout.imageRects.count; i++) { UIImageView *iv = self->_imageViews[i]; iv.frame = layout.imageRects[i].CGRectValue; iv.layer.borderColor = sep; iv.alpha = a; } });
    }

    NSString *inlineTime = MUDisplayInlineTimeString(_config);
    if (MUSetFrameVisible(_inlineTimestampLabel, layout.inlineTimeRect, inlineTime.length > 0 && !CGRectIsEmpty(layout.inlineTimeRect))) {
        _inlineTimestampLabel.font = MUInlineTimestampFont(self.traitCollection); _inlineTimestampLabel.text = inlineTime;
        if (layout.inlineTimeUsesPill) {
            BOOL onPhoto = (!isJumbo && _imageViews.count > 0);
            _inlineTimestampLabel.textAlignment = NSTextAlignmentCenter; _inlineTimestampLabel.layer.cornerRadius = layout.inlineTimeRect.size.height * 0.5;
            _inlineTimestampLabel.backgroundColor = onPhoto ? [UIColor colorWithWhite:0.0 alpha:0.46] : UIColor.tertiarySystemFillColor;
            _inlineTimestampLabel.textColor = onPhoto ? UIColor.whiteColor : UIColor.secondaryLabelColor;
        } else {
            _inlineTimestampLabel.textAlignment = NSTextAlignmentRight; _inlineTimestampLabel.backgroundColor = UIColor.clearColor;
            _inlineTimestampLabel.layer.cornerRadius = 0.0; _inlineTimestampLabel.textColor = _config.rightSide ? [UIColor colorWithWhite:1.0 alpha:0.74] : UIColor.tertiaryLabelColor;
        }
        [_slidingClusterContainer bringSubviewToFront:_inlineTimestampLabel];
    }
    if (_linkCardView && !_linkCardView.hidden) _linkCardView.frame = layout.linkCardRect;

    if (_invisibleInkView && [_config.effectIdentifier isEqualToString:@"invisible_ink"] && !_invisibleInkView.isRevealed) {
        CGRect inkF = CGRectIsEmpty(bgFrame) ? CGRectNull : bgFrame;
        for (NSValue *v in layout.imageRects) { CGRect ir = v.CGRectValue; if (!CGRectIsEmpty(ir)) inkF = CGRectIsNull(inkF) ? ir : CGRectUnion(inkF, ir); }
        inkF = CGRectInset(CGRectIsNull(inkF) ? CGRectInset(layout.bubbleRect, -MUMessageTailWidth, 0.0) : inkF, -16.0, -14.0);
        _invisibleInkView.frame = inkF;
        CGFloat dx = layout.messageRect.origin.x - inkF.origin.x, dy = layout.messageRect.origin.y - inkF.origin.y;
        NSArray<NSValue *> *media = MUOffsetRectValues(layout.imageRects, -inkF.origin.x, -inkF.origin.y);
        UIColor *dust = ((_config.rightSide && !_bubbleBackground.hidden) || (media.count > 0 && _bubbleBackground.hidden)) ? UIColor.whiteColor : UIColor.labelColor;
        [_invisibleInkView configureWithParticleColor:dust lineRectsInOverlay:MUOffsetRectValues(layout.textLineRectsInMessage, dx, dy) wordRectsInOverlay:MUOffsetRectValues(layout.textWordRectsInMessage ?: layout.textLineRectsInMessage, dx, dy) mediaRectsInOverlay:media];
        [_slidingClusterContainer bringSubviewToFront:_invisibleInkView]; [_slidingClusterContainer bringSubviewToFront:_inlineTimestampLabel];
    }
    if (MUSetFrameVisible(_metadataLabel, layout.metadataRect, _config.footer.length > 0)) {
        _metadataLabel.font = MUMessageFont(UIFontTextStyleCaption2, self.traitCollection);
        _metadataLabel.textAlignment = _config.rightSide ? NSTextAlignmentRight : NSTextAlignmentLeft; _metadataLabel.text = _config.footer;
    }
    _replySwipeIconView.bounds = CGRectMake(0, 0, 26, 26); _replySwipeIconView.center = CGPointMake(-14.0, CGRectGetMidY(layout.bubbleRect));

    BOOL concealed = ![self isInvisibleInkRevealed]; NSMutableArray *desc = [NSMutableArray array];
    NSString *accHead = _config.accessibilityHeading ?: _config.heading;
    if (accHead.length) [desc addObject:accHead]; if (_config.replyPreview.length) [desc addObject:_config.replyPreview];
    if (concealed) [desc addObject:NSLocalizedString(@"Invisible Ink", nil)]; else if (_config.message.length) [desc addObject:_config.message];
    if (_config.sideTimestampText.length) [desc addObject:_config.sideTimestampText]; if (_config.footer.length) [desc addObject:_config.footer];
    self.accessibilityLabel = [desc componentsJoinedByString:@", "];
    self.accessibilityTraits = (concealed || _config.footer.length || _config.images.count || _config.imageSizes.count || _config.primaryLinkURL) ? UIAccessibilityTraitButton : UIAccessibilityTraitStaticText;
}

- (CGRect)textBubbleBackgroundFrameInView:(UIView *)target { return [_slidingClusterContainer convertRect:!CGRectIsEmpty(_bubbleBackground.frame) ? _bubbleBackground.frame : CGRectInset(_selectionBubbleRect, -MUMessageTailWidth, 0.0) toView:target]; }
- (BOOL)isJumboEmojiBubble { return _bubbleBackground.hidden && _config.message.length > 0 && !_config.images.count && !_config.imageSizes.count && !_config.primaryLinkURL; }
- (UIView *)extractClusterContainerForFlightTransition {
    [self layoutIfNeeded]; _extractedForFlight = YES; _flightHidden = NO;
    MUDisableActions(^{
        self->_slidingClusterContainer.alpha = 1.0; self->_slidingClusterContainer.transform = CGAffineTransformIdentity;
        if (!self->_timeSeparatorPillView.hidden) self->_timeSeparatorPillView.alpha = self->_timeSeparatorLabel.alpha = 0.0;
    });
    if (!_timeSeparatorPillView.hidden && self.window && !UIAccessibilityIsReduceMotionEnabled())
        [UIView animateWithDuration:0.28 delay:0.04 options:UIViewAnimationOptionCurveEaseOut animations:^{ self->_timeSeparatorPillView.alpha = self->_timeSeparatorLabel.alpha = 1.0; } completion:nil];
    return _slidingClusterContainer;
}
- (void)restoreExtractedClusterContainer {
    if (!_extractedForFlight && _slidingClusterContainer.superview == self) return;
    _extractedForFlight = _flightHidden = NO;
    MUDisableActions(^{
        [self->_slidingClusterContainer.layer removeAllAnimations];
        if (self->_slidingClusterContainer.superview != self) [self insertSubview:self->_slidingClusterContainer belowSubview:self->_replySwipeIconView];
        self->_slidingClusterContainer.bounds = self.bounds; self->_slidingClusterContainer.center = CGPointMake(self.bounds.size.width * 0.5, self.bounds.size.height * 0.5);
        self->_slidingClusterContainer.alpha = self->_timeSeparatorPillView.alpha = self->_timeSeparatorLabel.alpha = 1.0; [self updateInteractiveTransforms];
    });
}
- (void)animateExtractedMorphFromCapsuleSize:(CGSize)cap composerContentSnapshot:(UIView *)snap textFrameInCapsule:(CGRect)tf initialFillColor:(UIColor *)fill horizontalDuration:(CFTimeInterval)hDur verticalDuration:(CFTimeInterval)vDur {
    CGRect bg = !_bubbleBackground.hidden ? _bubbleBackground.frame : CGRectInset(_selectionBubbleRect, -MUMessageTailWidth, 0.0); if (CGRectIsEmpty(bg)) return;
    if (!_bubbleBackground.hidden) [_bubbleBackground animateFromCapsuleSize:cap initialFillColor:fill horizontalDuration:hDur verticalDuration:vDur];
    else if ([self isJumboEmojiBubble]) MUAddCellSpring(_messageLabel.layer, @"tgJumboEmojiPop", @"transform.scale", @0.42, @1.0, 300.0, 24.0, vDur);
    if (snap) {
        snap.userInteractionEnabled = NO;
        snap.frame = CGRectMake(bg.origin.x + MUMessageTailWidth + tf.origin.x, bg.origin.y + (bg.size.height - cap.height) + tf.origin.y, tf.size.width, tf.size.height);
        [_slidingClusterContainer addSubview:snap]; MUAddBasicAnim(snap.layer, @"tgSrcTextFade", @"opacity", @1.0f, @0.0f, 0.14, nil, YES, ^{ [snap removeFromSuperview]; });
    }
    for (UIView *fg in @[_messageLabel, _inlineTimestampLabel, _replyBlockBackground, _replyBarView, _replyAuthorLabel, _replyLabel])
        if (!fg.hidden && fg.alpha >= 0.01) MUAddBasicAnim(fg.layer, @"tgFgFadeIn", @"opacity", @0.0f, @((float)fg.alpha), 0.16, nil, NO, nil);
    if (_invisibleInkView && !_invisibleInkView.hidden && !_invisibleInkView.isRevealed) MUAddBasicAnim(_invisibleInkView.layer, @"tgDustFadeIn", @"opacity", @0.0f, @1.0f, 0.18, nil, NO, nil);
}
- (BOOL)attachmentFooterContainsPoint:(CGPoint)pt { return !_metadataLabel.hidden && CGRectContainsPoint(CGRectInset(_metadataLabel.frame, -6.0, -6.0), [self convertPoint:pt toView:_slidingClusterContainer]); }
- (NSInteger)imageIndexAtPoint:(CGPoint)pt {
    CGPoint local = [self convertPoint:pt toView:_slidingClusterContainer];
    for (NSUInteger i = 0; i < _imageViews.count; i++) if (CGRectContainsPoint(_imageViews[i].frame, local)) return (NSInteger)i;
    return NSNotFound;
}
- (BOOL)isSelected { return _selected; }
- (void)setSelected:(BOOL)v { _selected = v; [self setNeedsLayout]; }
- (BOOL)isEditMenuVisible { return _contextMenuActive || _messageLabel.selectedRange.length > 0; }
- (void)dismissEditMenu { [_contextMenuInteraction dismissMenu]; _messageLabel.selectedRange = NSMakeRange(0, 0); [_messageLabel resignFirstResponder]; }

#pragma mark - Context Menu & Shared Bubble Actions

- (void)enumerateBubbleActionsFull:(BOOL)full block:(void (^)(NSString *t, NSString *sym, BOOL dest, dispatch_block_t run))emit {
    MUMessageBubbleTableViewCell *cell = _cell; id<MUMessageBubbleTableViewCellDelegate> del = cell.delegate;
    if ([del respondsToSelector:@selector(messageBubbleTableViewCellRequestedReply:)]) emit(NSLocalizedString(@"Reply", nil), @"arrowshape.turn.up.left", NO, ^{ [del messageBubbleTableViewCellRequestedReply:cell]; });
    if (_config.message.length > 0 && [self isInvisibleInkRevealed]) emit(NSLocalizedString(@"Copy", nil), @"doc.on.doc", NO, ^{ [del messageBubbleTableViewCellRequestedCopy:cell]; });
    if (full) {
        if (_config.canDirectMessageSender && [del respondsToSelector:@selector(messageBubbleTableViewCellRequestedDirectMessage:)]) emit(NSLocalizedString(@"Direct Message", nil), @"bubble.left", NO, ^{ [del messageBubbleTableViewCellRequestedDirectMessage:cell]; });
        if ((_config.images.count > 0 || _config.imageSizes.count > 0) && [del respondsToSelector:@selector(messageBubbleTableViewCellRequestedImageViewer:)]) emit(NSLocalizedString(@"View Image", nil), @"photo", NO, ^{ [del messageBubbleTableViewCellRequestedImageViewer:cell]; });
        if (_config.primaryLinkURL && [del respondsToSelector:@selector(messageBubbleTableViewCell:requestedOpenURL:)]) { NSURL *u = _config.primaryLinkURL; emit(NSLocalizedString(@"Open Link", nil), @"safari", NO, ^{ [del messageBubbleTableViewCell:cell requestedOpenURL:u]; }); }
    }
    emit(NSLocalizedString(@"Delete", nil), @"trash", YES, ^{ [del messageBubbleTableViewCellRequestedDeletion:cell]; });
}
- (UITargetedPreview *)targetedBubblePreview {
    UIPreviewParameters *params = [UIPreviewParameters new]; params.backgroundColor = UIColor.clearColor;
    if (!_bubbleBackground.hidden && !CGRectIsEmpty(_bubbleBackground.frame) && !_imageViews.count && (!_linkCardView || _linkCardView.hidden)) {
        UIBezierPath *s = [[_bubbleBackground currentBubblePath] copy];
        if (s) { [s applyTransform:CGAffineTransformMakeTranslation(_bubbleBackground.frame.origin.x, _bubbleBackground.frame.origin.y)]; params.visiblePath = s; }
    } else if (!CGRectIsEmpty(_selectionBubbleRect)) params.visiblePath = [UIBezierPath bezierPathWithRoundedRect:_selectionBubbleRect cornerRadius:16.0];
    if (_slidingClusterContainer.window != nil) return [[UITargetedPreview alloc] initWithView:_slidingClusterContainer parameters:params];
    CGRect tf = (params.visiblePath && !CGRectIsEmpty(params.visiblePath.bounds)) ? params.visiblePath.bounds : (!CGRectIsEmpty(_selectionBubbleRect) ? _selectionBubbleRect : _slidingClusterContainer.bounds);
    return [[UITargetedPreview alloc] initWithView:_slidingClusterContainer parameters:params target:[[UIPreviewTarget alloc] initWithContainer:self center:CGPointMake(CGRectGetMidX(tf), CGRectGetMidY(tf))]];
}
- (UITargetedPreview *)contextMenuInteraction:(UIContextMenuInteraction *)i configuration:(UIContextMenuConfiguration *)c highlightPreviewForItemWithIdentifier:(id<NSCopying>)id { return [self targetedBubblePreview]; }
- (UITargetedPreview *)contextMenuInteraction:(UIContextMenuInteraction *)i configuration:(UIContextMenuConfiguration *)c dismissalPreviewForItemWithIdentifier:(id<NSCopying>)id { return [self targetedBubblePreview]; }
- (void)contextMenuInteraction:(UIContextMenuInteraction *)i willDisplayMenuForConfiguration:(UIContextMenuConfiguration *)c animator:(id<UIContextMenuInteractionAnimating>)a { _contextMenuActive = YES; }
- (void)contextMenuInteraction:(UIContextMenuInteraction *)i willEndForConfiguration:(UIContextMenuConfiguration *)c animator:(id<UIContextMenuInteractionAnimating>)a { _contextMenuActive = NO; [self setSelected:NO]; }
- (UIContextMenuConfiguration *)contextMenuInteraction:(UIContextMenuInteraction *)i configurationForMenuAtLocation:(CGPoint)loc {
    if (!_hasConfiguration || _extractedForFlight || !CGRectContainsPoint(CGRectInset(_selectionBubbleRect, -10.0, -6.0), loc)) return nil;
    __weak MUMessageBubbleView *ws = self;
    return [UIContextMenuConfiguration configurationWithIdentifier:nil previewProvider:nil actionProvider:^UIMenu *(NSArray<UIMenuElement *> *s) {
        MUMessageBubbleView *strong = ws; if (!strong) return nil;
        NSMutableArray<UIMenuElement *> *acts = [NSMutableArray array];
        [strong enumerateBubbleActionsFull:YES block:^(NSString *t, NSString *sym, BOOL dest, dispatch_block_t run) { [acts addObject:MUMakeAction(t, sym, dest ? UIMenuElementAttributesDestructive : 0, UIMenuElementStateOff, run)]; }];
        return [UIMenu menuWithTitle:@"" children:acts];
    }];
}
- (UIMenu *)textView:(UITextView *)tv editMenuForTextInRange:(NSRange)r suggestedActions:(NSArray<UIMenuElement *> *)suggested {
    return [UIMenu menuWithChildren:[suggested arrayByAddingObject:MUMakeAction(NSLocalizedString(@"Delete", nil), @"trash", UIMenuElementAttributesDestructive, UIMenuElementStateOff, ^{ [self->_cell.delegate messageBubbleTableViewCellRequestedDeletion:self->_cell]; })]];
}
- (BOOL)accessibilityActivate {
    if (![self isInvisibleInkRevealed]) { [self revealInvisibleInkAtPoint:CGPointMake(CGRectGetMidX(_selectionBubbleRect), CGRectGetMidY(_selectionBubbleRect)) animated:YES]; return YES; }
    if (!_config.footer.length && !_config.images.count && !_config.imageSizes.count && !_config.primaryLinkURL) return NO;
    [_cell.delegate messageBubbleTableViewCellRequestedAttachmentViewer:_cell]; return YES;
}
- (NSArray<UIAccessibilityCustomAction *> *)accessibilityCustomActions {
    if (!_hasConfiguration) return @[];
    NSMutableArray<UIAccessibilityCustomAction *> *acts = [NSMutableArray array];
    [self enumerateBubbleActionsFull:NO block:^(NSString *t, NSString *sym, BOOL dest, dispatch_block_t run) { [acts addObject:[[UIAccessibilityCustomAction alloc] initWithName:t actionHandler:^BOOL(UIAccessibilityCustomAction *a) { run(); return YES; }]]; }];
    return acts;
}
@end

#pragma mark - Table View Cell Wrapper

@interface MUMessageBubbleTableViewCell () <UIGestureRecognizerDelegate>
@end
@implementation MUMessageBubbleTableViewCell {
    MUMessageBubbleView *_bubbleView; UIPanGestureRecognizer *_replySwipeRecognizer; BOOL _replyThresholdCrossed;
}
+ (UIColor *)outgoingBubbleColorAtViewportProgress:(CGFloat)p traitCollection:(UITraitCollection *)tc { return MUOutgoingGradientColorForStep(tc.userInterfaceStyle == UIUserInterfaceStyleDark, (NSInteger)lrint(MIN(1.0, MAX(0.0, p)) * 32.0)); }
+ (CGFloat)heightForCellWithConfiguration:(MUMessageCellConfiguration *)c width:(CGFloat)w traitCollection:(UITraitCollection *)tc { return c ? MUMessageMeasureWithConfig(c, w, tc).height : 0.0; }
- (id)initWithReuseIdentifier:(NSString *)reuseIdentifier {
    if ((self = [super initWithStyle:UITableViewCellStyleDefault reuseIdentifier:reuseIdentifier])) {
        self.selectionStyle = UITableViewCellSelectionStyleNone; self.backgroundColor = UIColor.clearColor; self.clipsToBounds = self.contentView.clipsToBounds = NO;
        _bubbleView = [[MUMessageBubbleView alloc] initWithFrame:self.contentView.bounds andTableViewCell:self];
        _bubbleView.autoresizingMask = UIViewAutoresizingFlexibleWidth | UIViewAutoresizingFlexibleHeight; [self.contentView addSubview:_bubbleView];
        UITapGestureRecognizer *tap = [[UITapGestureRecognizer alloc] initWithTarget:self action:@selector(handleBubbleTap:)];
        tap.delegate = self; [_bubbleView addGestureRecognizer:tap];
        _replySwipeRecognizer = [[UIPanGestureRecognizer alloc] initWithTarget:self action:@selector(handleReplySwipe:)];
        _replySwipeRecognizer.delegate = self; [_bubbleView addGestureRecognizer:_replySwipeRecognizer];
    }
    return self;
}
- (void)prepareForReuse {
    [super prepareForReuse];
    [self.contentView.layer removeAllAnimations]; self.contentView.transform = CGAffineTransformIdentity; self.contentView.alpha = 1.0;
    [_bubbleView restoreExtractedClusterContainer]; [_bubbleView dismissEditMenu];
    [_bubbleView setSelected:NO]; [_bubbleView setFlightContentHidden:NO]; [_bubbleView setReplySwipeOffset:0.0]; self.delegate = nil;
}
- (BOOL)gestureRecognizerShouldBegin:(UIGestureRecognizer *)g {
    if (!_bubbleView.hasConfiguration) return NO;
    if (g == _replySwipeRecognizer) { CGPoint v = [_replySwipeRecognizer velocityInView:_bubbleView]; return v.x > 25.0 && fabs(v.x) > fabs(v.y) * 1.4; }
    return YES;
}
- (BOOL)gestureRecognizer:(UIGestureRecognizer *)g shouldReceiveTouch:(UITouch *)touch {
    if (!_bubbleView.hasConfiguration) return NO;
    if ([g isKindOfClass:UITapGestureRecognizer.class]) {
        for (UIView *v = touch.view; v && v != self; v = v.superview)
            if ([v isKindOfClass:UITextView.class] || [v isKindOfClass:UIControl.class] || [v isKindOfClass:MUInvisibleInkOverlayView.class]) return NO;
        CGPoint pt = [touch locationInView:_bubbleView]; return [_bubbleView imageIndexAtPoint:pt] != NSNotFound || [_bubbleView attachmentFooterContainsPoint:pt];
    }
    return YES;
}
- (void)handleBubbleTap:(UITapGestureRecognizer *)tap {
    if ([_bubbleView isSelected]) return;
    if ([_bubbleView imageIndexAtPoint:[tap locationInView:_bubbleView]] != NSNotFound && [self.delegate respondsToSelector:@selector(messageBubbleTableViewCellRequestedImageViewer:)]) [self.delegate messageBubbleTableViewCellRequestedImageViewer:self];
    else [self.delegate messageBubbleTableViewCellRequestedAttachmentViewer:self];
}
- (void)handleReplySwipe:(UIPanGestureRecognizer *)pan {
    if (pan.state == UIGestureRecognizerStateBegan) { _replyThresholdCrossed = NO; return; }
    if (pan.state == UIGestureRecognizerStateChanged) {
        CGFloat tx = MAX(0.0, [pan translationInView:_bubbleView].x), d = tx <= 48.0 ? tx * 0.85 : 40.8 + (tx - 48.0) * 0.22;
        [_bubbleView setReplySwipeOffset:MIN(68.0, d)];
        if (d >= 42.0 && !_replyThresholdCrossed) { _replyThresholdCrossed = YES; [[[UIImpactFeedbackGenerator alloc] initWithStyle:UIImpactFeedbackStyleMedium] impactOccurred]; }
        else if (d < 36.0) _replyThresholdCrossed = NO;
    } else if (pan.state == UIGestureRecognizerStateEnded || pan.state == UIGestureRecognizerStateCancelled) {
        BOOL reply = _replyThresholdCrossed && pan.state == UIGestureRecognizerStateEnded; _replyThresholdCrossed = NO;
        [UIView animateWithDuration:0.32 delay:0 usingSpringWithDamping:0.78 initialSpringVelocity:0 options:UIViewAnimationOptionBeginFromCurrentState animations:^{ [self->_bubbleView setReplySwipeOffset:0.0]; } completion:nil];
        if (reply && [self.delegate respondsToSelector:@selector(messageBubbleTableViewCellRequestedReply:)]) [self.delegate messageBubbleTableViewCellRequestedReply:self];
    }
}
- (void)applyConfiguration:(MUMessageCellConfiguration *)c animateTailMorph:(BOOL)a { [_bubbleView applyConfiguration:c animateTailMorph:a]; }
- (void)updateViewportGradientInScrollView:(UIScrollView *)s { [_bubbleView updateViewportGradientInScrollView:s]; }
- (void)setSenderIsSpeaking:(BOOL)s animated:(BOOL)a { [_bubbleView setSenderIsSpeaking:s animated:a]; }
- (void)setFlightContentHidden:(BOOL)h { [_bubbleView setFlightContentHidden:h]; }
- (BOOL)isFlightContentHidden { return [_bubbleView isFlightContentHidden]; }
- (BOOL)isInvisibleInkRevealed { return [_bubbleView isInvisibleInkRevealed]; }
- (void)revealInvisibleInkAtPoint:(CGPoint)pt animated:(BOOL)a { [_bubbleView revealInvisibleInkAtPoint:[self convertPoint:pt toView:_bubbleView] animated:a]; }
- (void)playBubbleEffect:(NSString *)e { [_bubbleView playBubbleEffect:e]; }
- (CGRect)textBubbleBackgroundFrameInView:(UIView *)v { [self layoutIfNeeded]; [_bubbleView layoutIfNeeded]; return [_bubbleView textBubbleBackgroundFrameInView:v]; }
- (BOOL)isJumboEmojiBubble { return [_bubbleView isJumboEmojiBubble]; }
- (UIView *)extractClusterContainerForFlightTransition { return [_bubbleView extractClusterContainerForFlightTransition]; }
- (void)restoreExtractedClusterContainer { [_bubbleView restoreExtractedClusterContainer]; }
- (void)animateExtractedMorphFromCapsuleSize:(CGSize)s composerContentSnapshot:(UIView *)snap textFrameInCapsule:(CGRect)tf initialFillColor:(UIColor *)c horizontalDuration:(CFTimeInterval)hd verticalDuration:(CFTimeInterval)vd { [_bubbleView animateExtractedMorphFromCapsuleSize:s composerContentSnapshot:snap textFrameInCapsule:tf initialFillColor:c horizontalDuration:hd verticalDuration:vd]; }
- (BOOL)isEditMenuVisible { return [_bubbleView isEditMenuVisible]; }
- (void)dismissEditMenu { [_bubbleView dismissEditMenu]; }
- (void)setSelected:(BOOL)v { [_bubbleView setSelected:v]; }
- (BOOL)isSelected { return [_bubbleView isSelected]; }
@end
