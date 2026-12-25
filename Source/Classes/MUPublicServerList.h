// Use of this source code is governed by the BSD-style license in LICENSE.
extern NSString * const MUPublicServerListDidUpdateNotification;
@interface MUPublicServerListFetcher : NSObject
- (void) attemptUpdate;
@end
@interface MUPublicServerList : NSObject <NSXMLParserDelegate> 
- (void) invalidate;
- (void) parse;
- (BOOL) isParsed;
- (NSInteger) numberOfContinents;
- (NSString *) continentNameAtIndex:(NSInteger)index;
- (NSInteger) numberOfCountriesAtContinentIndex:(NSInteger)index;
- (NSDictionary *) countryAtIndexPath:(NSIndexPath *)indexPath;
@end
