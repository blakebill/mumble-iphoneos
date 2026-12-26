// Use of this source code is governed by the BSD-style license in LICENSE.
#import <Foundation/Foundation.h>
@class MUFavouriteServer;
@interface MUDatabase : NSObject
+ (void)initializeDatabase;
+ (void)performAsync:(dispatch_block_t)block;
+ (void)migrateLegacyCredentials;
+ (void)storeFavourite:(MUFavouriteServer *)favServ;
+ (void)storePassword:(NSString *)password forFavouriteWithPrimaryKey:(NSInteger)primaryKey;
+ (void)deleteFavourite:(MUFavouriteServer *)favServ;
+ (NSMutableArray *)fetchAllFavourites;
+ (void)recordRecentServerWithHostname:(NSString *)hostname port:(NSUInteger)port displayName:(NSString *)displayName username:(NSString *)username;
+ (NSArray<MUFavouriteServer *> *)recentServers;
+ (void)deleteRecentServer:(MUFavouriteServer *)server;
+ (void)storeDigest:(NSString *)hash forServerWithHostname:(NSString *)hostname port:(NSInteger)port;
+ (NSString *)digestForServerWithHostname:(NSString *)hostname port:(NSInteger)port;
+ (void)storeUsername:(NSString *)username forServerWithHostname:(NSString *)hostname port:(NSInteger)port;
+ (NSString *)usernameForServerWithHostname:(NSString *)hostname port:(NSInteger)port;
+ (void)storeAccessTokens:(NSArray *)tokens forServerWithHostname:(NSString *)hostname port:(NSInteger)port;
+ (NSArray *)accessTokensForServerWithHostname:(NSString *)hostname port:(NSInteger)port;
+ (NSDictionary<NSString *, NSNumber *> *)userVolumesForServerWithHostname:(NSString *)hostname port:(NSInteger)port;
+ (void)storeVolume:(float)volume forUserIdentity:(NSString *)identity hostname:(NSString *)hostname port:(NSInteger)port;
@end
