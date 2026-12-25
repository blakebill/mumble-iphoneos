#import "MUFavouriteServer.h"
@implementation MUFavouriteServer
- (id)initWithDisplayName:(NSString *)d hostName:(NSString *)h port:(NSUInteger)p userName:(NSString *)u password:(NSString *)pw {
    if ((self = [super init])) { _primaryKey = -1; _displayName = [d copy]; _hostName = [h copy]; _port = p; _userName = [u copy]; _password = [pw copy]; }
    return self;
}
- (id)init { return [self initWithDisplayName:nil hostName:nil port:0 userName:nil password:nil]; }
- (id)copyWithZone:(NSZone *)zone {
    MUFavouriteServer *c = [[MUFavouriteServer alloc] initWithDisplayName:_displayName hostName:_hostName port:_port userName:_userName password:_password];
    if (self.hasPrimaryKey) c.primaryKey = _primaryKey;
    return c;
}
- (BOOL)hasPrimaryKey { return _primaryKey != -1; }
- (NSComparisonResult)compare:(MUFavouriteServer *)o { return [(_displayName ?: _hostName ?: @"") localizedCaseInsensitiveCompare:(o.displayName ?: o.hostName ?: @"")]; }
@end
