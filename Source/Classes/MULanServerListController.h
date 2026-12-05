// Copyright 2009-2010 The 'Mumble for iOS' Developers. All rights reserved.
// Use of this source code is governed by a BSD-style
// license that can be found in the LICENSE file.

@import UIKit;

NS_ASSUME_NONNULL_BEGIN

@interface MULanServer : NSObject
@property(nonatomic, copy, readonly) NSString *name;
@property(nonatomic, copy, readonly, nullable) NSString *hostName;
@property(nonatomic, readonly) NSInteger port;
- (instancetype)initWithName:(NSString *)name hostName:(nullable NSString *)hostName port:(NSInteger)port;
@end

@interface MULanServerListController : UITableViewController
- (id) init;
@property(nonatomic, copy, readonly) NSArray<MULanServer *> *discoveredServers;
@property(nonatomic, readonly) BOOL discoveryFailed;
@property(nonatomic, copy, nullable) void (^serversChangedHandler)(void);
- (void)startDiscovery;
- (void)stopDiscovery;
- (void)presentActionsForServer:(MULanServer *)server fromViewController:(UIViewController *)parent sourceView:(UIView *)sourceView;
@end

NS_ASSUME_NONNULL_END
