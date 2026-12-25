// Use of this source code is governed by the BSD-style license in LICENSE.
@interface MUFavouriteServer : NSObject <NSCopying>
- (id) initWithDisplayName:(NSString *)displayName hostName:(NSString *)hostName port:(NSUInteger)port userName:(NSString *)userName password:(NSString *)passWord;
- (id) init;
@property (nonatomic, assign) NSInteger   primaryKey;
@property (nonatomic, copy)   NSString    *displayName;
@property (nonatomic, copy)   NSString    *hostName;
@property (nonatomic, assign) NSUInteger  port;
@property (nonatomic, copy)   NSString    *userName;
@property (nonatomic, copy)   NSString    *password;
- (BOOL) hasPrimaryKey;
- (NSComparisonResult) compare:(MUFavouriteServer *)favServ;
@end
