// Use of this source code is governed by the BSD-style license in LICENSE.
#import "MUUserStateAcessoryView.h"
#import "MUImage.h"
#import "MLClient.h"
enum { MUUserBadgeTagBase = 0x555300 };
@implementation MUUserStateAcessoryView
+ (UIView *)updateView:(UIView *)existing forUser:(MLUser *)u {
    static UIImage *imgs[6]; static dispatch_once_t once;
    dispatch_once(&once, ^{ NSString *nm[6] = {@"checkmark.seal.fill", @"speaker.slash.fill", @"mic.badge.xmark", @"mic.slash.fill", @"mic.slash", @"star.fill"}; for (int i = 0; i < 6; i++) imgs[i] = [[MUImage symbolNamed:nm[i] pointSize:16] imageWithRenderingMode:UIImageRenderingModeAlwaysTemplate]; });
    uint8_t s[4], n = 0; NSInteger m = 0;
    if (u.isAuthenticated) { s[n++] = 0; m |= 1; }
    if (u.isSelfDeafened || u.isDeafened) { s[n++] = 1; m |= 2; }
    if (u.isSuppressed) { s[n++] = 2; m |= 4; } else if (u.isSelfMuted || u.isMuted) { s[n++] = 3; m |= 8; } else if (u.isLocalMuted) { s[n++] = 4; m |= 16; }
    if (u.isPrioritySpeaker) { s[n++] = 5; m |= 32; }
    if (!n) return nil;
    NSInteger tag = MUUserBadgeTagBase | m; if (existing && existing.tag == tag) return existing;
    UIView *v = (existing && (existing.tag & ~0x3F) == MUUserBadgeTagBase) ? existing : [[UIView alloc] initWithFrame:CGRectZero];
    v.frame = CGRectMake(0, 0, n * 22, 24); v.tag = tag; v.accessibilityElementsHidden = YES; NSArray<UIView *> *subs = v.subviews;
    for (int i = 0; i < n; i++) {
        UIImageView *iv = (i < (int)subs.count) ? (UIImageView *)subs[(NSUInteger)i] : ({ UIImageView *x = [UIImageView new]; x.contentMode = UIViewContentModeScaleAspectFit; [v addSubview:x]; x; });
        iv.hidden = NO; iv.image = imgs[s[i]]; iv.tintColor = (s[i] >= 1 && s[i] <= 3) ? UIColor.systemRedColor : UIColor.secondaryLabelColor; iv.frame = CGRectMake((n - 1 - i) * 22, 2, 22, 20);
    }
    for (NSUInteger i = n; i < subs.count; i++) subs[i].hidden = YES; return v;
}
+ (UIView *)viewForUser:(MLUser *)u { return [self updateView:nil forUser:u]; } @end
