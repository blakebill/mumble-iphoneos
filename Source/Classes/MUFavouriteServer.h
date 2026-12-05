// Copyright 2009-2010 The 'Mumble for iOS' Developers. All rights reserved.
// Use of this source code is governed by a BSD-style
// license that can be found in the LICENSE file.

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
