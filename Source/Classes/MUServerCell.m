// Copyright 2009-2011 The 'Mumble for iOS' Developers. All rights reserved.
// Use of this source code is governed by the BSD-style license in LICENSE.
#import "MUServerCell.h"
#import "MUFavouriteServer.h"
static void MUApplyVerifiedBadge(UIListContentConfiguration *c, BOOL verified) {
    if (!verified) { c.image = nil; return; }
    static UIImage *img; static UIImageSymbolConfiguration *cfg; static dispatch_once_t once;
    dispatch_once(&once, ^{ img = [UIImage systemImageNamed:@"checkmark.seal.fill"]; cfg = [UIImageSymbolConfiguration configurationWithPointSize:17 weight:UIImageSymbolWeightRegular]; });
    c.image = img; c.imageProperties.tintColor = UIColor.systemGreenColor; c.imageProperties.preferredSymbolConfiguration = cfg;
}
@implementation MUServerCell {
    NSString *_displayname, *_hostname, *_port, *_username;
    MLServerPinger *_pinger;
    BOOL _hasServer, _verifiedCertificate, _lastFull;
    NSUInteger _lastPing, _lastUserCount;
}
+ (NSString *)reuseIdentifier { return @"ServerCell"; }
- (id)init {
    if ((self = [super initWithStyle:UITableViewCellStyleSubtitle reuseIdentifier:MUServerCell.reuseIdentifier])) {
        [self registerForTraitChanges:@[UITraitPreferredContentSizeCategory.class] withHandler:^(__kindof MUServerCell *cell, UITraitCollection *prev) {
            [cell applyPing:cell->_lastPing userCount:cell->_lastUserCount isFull:cell->_lastFull];
        }];
        [NSNotificationCenter.defaultCenter addObserver:self selector:@selector(updatePinger) name:UIApplicationDidEnterBackgroundNotification object:nil];
        [NSNotificationCenter.defaultCenter addObserver:self selector:@selector(updatePinger) name:UIApplicationDidBecomeActiveNotification object:nil];
    }
    return self;
}
- (void)dealloc { [NSNotificationCenter.defaultCenter removeObserver:self]; }
- (void)didMoveToWindow { [super didMoveToWindow]; [self updatePinger]; }
- (void)updatePinger {
    BOOL vis = _hasServer && self.window && UIApplication.sharedApplication.applicationState != UIApplicationStateBackground;
    if (!vis) { _pinger.delegate = nil; _pinger = nil; }
    else if (!_pinger) { _pinger = [[MLServerPinger alloc] initWithHostname:_hostname port:_port]; _pinger.delegate = self; }
}
- (void)prepareForReuse { [super prepareForReuse]; _pinger.delegate = nil; _pinger = nil; _hasServer = NO; _verifiedCertificate = NO; }
- (void)populateName:(NSString *)name host:(NSString *)host port:(NSString *)port user:(NSString *)user {
    _pinger.delegate = nil; _pinger = nil; _displayname = [name copy]; _port = [port copy]; _username = [user copy];
    NSString *noServer = NSLocalizedString(@"(No Server)", nil);
    _hostname = host.length ? [host copy] : noServer;
    _hasServer = _hostname.length > 0 && ![_hostname isEqualToString:noServer];
    [self applyPing:999 userCount:0 isFull:NO]; [self updatePinger];
}
- (void)populateFromDisplayName:(NSString *)d hostName:(NSString *)h port:(NSString *)p { [self populateName:d host:h port:p user:nil]; }
- (void)populateFromFavouriteServer:(MUFavouriteServer *)f {
    NSString *u = f.userName.length ? f.userName : [NSUserDefaults.standardUserDefaults objectForKey:@"DefaultUserName"];
    [self populateName:f.displayName host:f.hostName port:[NSString stringWithFormat:@"%lu", (unsigned long)f.port] user:u];
}
- (void)applyPing:(NSUInteger)pingMs userCount:(NSUInteger)userCount isFull:(BOOL)isFull {
    _lastPing = pingMs; _lastUserCount = userCount; _lastFull = isFull;
    BOOL ok = pingMs < 999;
    UIColor *pc = !ok ? UIColor.secondaryLabelColor : pingMs <= 125 ? UIColor.systemGreenColor : pingMs <= 250 ? UIColor.systemOrangeColor : UIColor.systemRedColor;
    NSString *pt = ok ? [NSString stringWithFormat:NSLocalizedString(@"%lu ms", @"server ping in milliseconds"), (unsigned long)pingMs] : NSLocalizedString(@"—", @"Ping not measured yet");
    NSString *place = [NSString stringWithFormat:@"%@:%@", _hostname, _port];
    if (_username.length) place = [NSString stringWithFormat:NSLocalizedString(@"%@ on %@", @"username on hostname:port"), _username, place];
    NSString *ppl = [NSString stringWithFormat:isFull ? NSLocalizedString(@"%lu full", @"server is full") : NSLocalizedString(@"%lu online", @"people currently on a server"), (unsigned long)userCount];
    NSString *line = [NSString stringWithFormat:@"%@ · %@ · %@", place, pt, ppl];
    UIFont *fn = [UIFont preferredFontForTextStyle:UIFontTextStyleFootnote compatibleWithTraitCollection:self.traitCollection];
    NSMutableAttributedString *detail = [[NSMutableAttributedString alloc] initWithString:line attributes:@{NSFontAttributeName: fn, NSForegroundColorAttributeName: UIColor.secondaryLabelColor}];
    if (ok) { NSRange r = [line rangeOfString:pt]; if (r.location != NSNotFound) [detail addAttribute:NSForegroundColorAttributeName value:pc range:r]; }
    if (isFull) { NSRange r = [line rangeOfString:ppl]; if (r.location != NSNotFound) [detail addAttribute:NSForegroundColorAttributeName value:UIColor.systemRedColor range:r]; }
    UIListContentConfiguration *c = [UIListContentConfiguration subtitleCellConfiguration];
    c.text = _displayname; c.textProperties.numberOfLines = 0; c.secondaryTextProperties.numberOfLines = 0; c.secondaryAttributedText = detail;
    MUApplyVerifiedBadge(c, _verifiedCertificate);
    self.contentConfiguration = c; self.accessoryType = UITableViewCellAccessoryDisclosureIndicator;
    self.backgroundColor = UIColor.secondarySystemGroupedBackgroundColor;
}
- (void)setShowsVerifiedCertificate:(BOOL)verified {
    _verifiedCertificate = verified;
    UIListContentConfiguration *c = (id)self.contentConfiguration;
    if (![c isKindOfClass:UIListContentConfiguration.class]) { c = [UIListContentConfiguration subtitleCellConfiguration]; c.text = _displayname; }
    MUApplyVerifiedBadge(c, verified);
    self.contentConfiguration = c; self.backgroundColor = UIColor.secondarySystemGroupedBackgroundColor;
}
- (void)serverPingerResult:(MLServerPingerResult *)r {
    [self applyPing:(NSUInteger)(r->ping * 1000.0f) userCount:(NSUInteger)r->cur_users isFull:(r->max_users > 0 && r->cur_users == r->max_users)];
}
@end
