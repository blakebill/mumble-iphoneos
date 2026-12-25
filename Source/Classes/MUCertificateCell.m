#import "MUCertificateCell.h"

@implementation MUCertificateCell {
    NSString *_subject, *_email, *_issuer, *_expiry;
    BOOL _isCurrentCert, _isExpired, _isIntermediate;
}
+ (MUCertificateCell *)certificateCell { return [[self alloc] initWithStyle:UITableViewCellStyleSubtitle reuseIdentifier:@"CertificateCell"]; }
- (void)updateContent {
    UIListContentConfiguration *c = [UIListContentConfiguration subtitleCellConfiguration];
    c.text = _subject.length ? _subject : NSLocalizedString(@"Certificate", nil); c.textProperties.numberOfLines = 0;
    NSMutableArray *d = [NSMutableArray array];
    if (_isCurrentCert) [d addObject:NSLocalizedString(@"Current Certificate", nil)];
    for (NSString *v in @[_email ?: @"", _issuer ?: @"", _expiry ?: @""]) if (v.length) [d addObject:v];
    c.secondaryText = [d componentsJoinedByString:@"\n"]; c.secondaryTextProperties.numberOfLines = 0;
    c.secondaryTextProperties.color = _isExpired ? UIColor.systemRedColor : UIColor.secondaryLabelColor;
    c.image = [UIImage systemImageNamed:_isCurrentCert ? @"checkmark.seal.fill" : (_isIntermediate ? @"doc.on.doc" : @"checkmark.seal")];
    c.imageProperties.tintColor = _isCurrentCert ? UIColor.systemBlueColor : UIColor.secondaryLabelColor;
    c.imageProperties.preferredSymbolConfiguration = [UIImageSymbolConfiguration configurationWithPointSize:24 weight:UIImageSymbolWeightRegular];
    c.imageProperties.reservedLayoutSize = CGSizeMake(32, 32);
    self.contentConfiguration = c;
}
- (void)setSubjectName:(NSString *)v { _subject = [v copy]; [self updateContent]; }
- (void)setEmail:(NSString *)v { _email = [v copy]; [self updateContent]; }
- (void)setIssuerText:(NSString *)v { _issuer = [v copy]; [self updateContent]; }
- (void)setExpiryText:(NSString *)v { _expiry = [v copy]; [self updateContent]; }
- (void)setIsIntermediate:(BOOL)v { _isIntermediate = v; [self updateContent]; }
- (void)setIsExpired:(BOOL)v { _isExpired = v; [self updateContent]; }
- (void)setIsCurrentCertificate:(BOOL)v { _isCurrentCert = v; [self updateContent]; }
- (void)configureWithSubject:(NSString *)n email:(NSString *)e issuer:(NSString *)i expiry:(NSString *)x isIntermediate:(BOOL)im isExpired:(BOOL)ex isCurrent:(BOOL)cur {
    _subject = [n copy]; _email = [e copy]; _issuer = [i copy]; _expiry = [x copy]; _isIntermediate = im; _isExpired = ex; _isCurrentCert = cur; [self updateContent];
}
@end
