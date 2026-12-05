// Copyright 2009-2010 The 'Mumble for iOS' Developers. All rights reserved.
// Use of this source code is governed by a BSD-style
// license that can be found in the LICENSE file.

#import "MULanServerListController.h"
#import "MUInterface.h"
#import "MUFavouriteServer.h"
#import "MUFavouriteServerEditViewController.h"
#import "MUServerCell.h"
#import "MUDatabase.h"
#import "MUFavouriteServerListController.h"
#import "MUConnectionController.h"

#import <Network/Network.h>
#import <dns_sd.h>

@interface MULanServer ()
@property(nonatomic, copy, readwrite, nullable) NSString *hostName;
@property(nonatomic, readwrite) NSInteger port;
@property(nonatomic, copy, nullable) NSString *serviceKey;
@property(nonatomic, copy, nullable) NSString *serviceType;
@property(nonatomic, copy, nullable) NSString *serviceDomain;
@end

@implementation MULanServer

- (instancetype)initWithName:(NSString *)name hostName:(NSString *)hostName port:(NSInteger)port {
    if ((self = [super init])) {
        _name = [name copy] ?: @"";
        _hostName = [hostName copy];
        _port = port;
    }
    return self;
}

@end

@interface MULanServiceResolver : NSObject
- (instancetype)initWithName:(NSString *)name
                        type:(NSString *)type
                      domain:(NSString *)domain
                       queue:(dispatch_queue_t)queue
                  completion:(void (^)(NSString * _Nullable hostName, NSInteger port))completion;
- (void)start;
- (void)cancel;
@end

@implementation MULanServiceResolver {
    NSString *_name;
    NSString *_type;
    NSString *_domain;
    dispatch_queue_t _queue;
    void (^_completion)(NSString * _Nullable hostName, NSInteger port);
    DNSServiceRef _sdRef;
    dispatch_source_t _timer;
    BOOL _active;
    BOOL _cancelled;
}

static void MULanResolveCallback(DNSServiceRef sdRef,
                                 DNSServiceFlags flags,
                                 uint32_t interfaceIndex,
                                 DNSServiceErrorType errorCode,
                                 const char *fullname,
                                 const char *hosttarget,
                                 uint16_t port,
                                 uint16_t txtLen,
                                 const unsigned char *txtRecord,
                                 void *context);

- (instancetype)initWithName:(NSString *)name
                        type:(NSString *)type
                      domain:(NSString *)domain
                       queue:(dispatch_queue_t)queue
                  completion:(void (^)(NSString * _Nullable hostName, NSInteger port))completion {
    if ((self = [super init])) {
        _name = [name copy];
        _type = [type copy];
        _domain = [domain copy];
        _queue = queue;
        _completion = [completion copy];
    }
    return self;
}

- (void)start {
    dispatch_async(_queue, ^{
        if (self->_cancelled || self->_active) return;
        DNSServiceRef sdRef = NULL;
        void *retainedSelf = (void *)CFBridgingRetain(self);
        DNSServiceErrorType err = DNSServiceResolve(&sdRef,
                                                    0,
                                                    kDNSServiceInterfaceIndexAny,
                                                    self->_name.UTF8String,
                                                    self->_type.UTF8String,
                                                    self->_domain.UTF8String,
                                                    MULanResolveCallback,
                                                    retainedSelf);
        if (err != kDNSServiceErr_NoError || !sdRef) {
            if (sdRef) DNSServiceRefDeallocate(sdRef);
            void (^completion)(NSString * _Nullable, NSInteger) = self->_completion;
            self->_completion = nil;
            if (!self->_cancelled && completion) {
                dispatch_async(dispatch_get_main_queue(), ^{ completion(nil, 0); });
            }
            CFRelease((CFTypeRef)retainedSelf);
            return;
        }
        if (DNSServiceSetDispatchQueue(sdRef, self->_queue) != kDNSServiceErr_NoError) {
            DNSServiceRefDeallocate(sdRef);
            void (^completion)(NSString * _Nullable, NSInteger) = self->_completion;
            self->_completion = nil;
            if (!self->_cancelled && completion) {
                dispatch_async(dispatch_get_main_queue(), ^{ completion(nil, 0); });
            }
            CFRelease((CFTypeRef)retainedSelf);
            return;
        }
        self->_sdRef = sdRef;
        self->_active = YES;
        self->_timer = dispatch_source_create(DISPATCH_SOURCE_TYPE_TIMER, 0, 0, self->_queue);
        dispatch_source_set_timer(self->_timer, dispatch_time(DISPATCH_TIME_NOW, 10LL * NSEC_PER_SEC), DISPATCH_TIME_FOREVER, 250LL * NSEC_PER_MSEC);
        dispatch_source_set_event_handler(self->_timer, ^{
            [self teardownOnQueueWithHost:nil port:0 notify:YES];
        });
        dispatch_resume(self->_timer);
    });
}

- (void)cancel {
    dispatch_async(_queue, ^{
        self->_cancelled = YES;
        [self teardownOnQueueWithHost:nil port:0 notify:NO];
    });
}

- (void)teardownOnQueueWithHost:(NSString *)host port:(NSInteger)port notify:(BOOL)notify {
    if (!_active) return;
    _active = NO;
    void (^completion)(NSString * _Nullable, NSInteger) = _completion;
    _completion = nil;
    if (_timer) {
        dispatch_source_cancel(_timer);
        _timer = nil;
    }
    if (_sdRef) {
        DNSServiceRefDeallocate(_sdRef);
        _sdRef = NULL;
    }
    if (notify && !_cancelled && completion) {
        NSString *resolvedHost = [host copy];
        dispatch_async(dispatch_get_main_queue(), ^{
            completion(resolvedHost, port);
        });
    }
    CFRelease((__bridge CFTypeRef)self);
}

static void MULanResolveCallback(DNSServiceRef sdRef,
                                 DNSServiceFlags flags,
                                 uint32_t interfaceIndex,
                                 DNSServiceErrorType errorCode,
                                 const char *fullname,
                                 const char *hosttarget,
                                 uint16_t port,
                                 uint16_t txtLen,
                                 const unsigned char *txtRecord,
                                 void *context) {
    (void)sdRef;
    (void)flags;
    (void)interfaceIndex;
    (void)fullname;
    (void)txtLen;
    (void)txtRecord;
    MULanServiceResolver *resolver = (__bridge MULanServiceResolver *)context;
    if (errorCode != kDNSServiceErr_NoError || !hosttarget) {
        [resolver teardownOnQueueWithHost:nil port:0 notify:YES];
        return;
    }
    NSString *host = [NSString stringWithUTF8String:hosttarget];
    if (host.length > 1 && [host hasSuffix:@"."]) {
        host = [host substringToIndex:host.length - 1];
    }
    NSInteger hostPort = (NSInteger)ntohs(port);
    if (host.length && hostPort > 0) {
        [resolver teardownOnQueueWithHost:host port:hostPort notify:YES];
    } else {
        [resolver teardownOnQueueWithHost:nil port:0 notify:YES];
    }
}

@end

static NSString *MULanServiceKey(NSString *name, NSString *type, NSString *domain) {
    return [@[name ?: @"", type ?: @"", domain ?: @""] componentsJoinedByString:@"\x1f"];
}

static NSComparisonResult MULanServerSort(MULanServer *a, MULanServer *b, void *context) {
    (void)context;
    return [a.name localizedStandardCompare:b.name];
}

@interface MULanServerListController () {
    nw_browser_t _browser;
    dispatch_queue_t _resolveQueue;
    NSMutableArray<MULanServer *> *_servers;
    NSMutableDictionary<NSString *, MULanServiceResolver *> *_resolvers;
    BOOL _browsing, _discoveryFailed;
    NSUInteger _discoveryGeneration;
    __weak UIViewController *_actionPresenter;
}
- (void)presentAddAsFavouriteDialogForServer:(MULanServer *)server fromViewController:(UIViewController *)parent;
@end

@implementation MULanServerListController

#pragma mark -
#pragma mark Initialization

- (id) init {
    if ((self = [super initWithStyle:UITableViewStylePlain])) {
        _servers = [[NSMutableArray alloc] init];
        _resolvers = [[NSMutableDictionary alloc] init];
        _resolveQueue = dispatch_queue_create("com.rubycore.mumble.bonjour-resolve", DISPATCH_QUEUE_SERIAL);
        [NSNotificationCenter.defaultCenter addObserver:self selector:@selector(appEnteredBackground:) name:UIApplicationDidEnterBackgroundNotification object:nil];
        [NSNotificationCenter.defaultCenter addObserver:self selector:@selector(appBecameActive:) name:UIApplicationDidBecomeActiveNotification object:nil];
    }
    return self;
}

#pragma mark -

- (void) viewWillAppear:(BOOL)animated {
    [super viewWillAppear:animated];
    [[self navigationItem] setTitle:NSLocalizedString(@"LAN Servers", nil)];
    self.tableView.separatorStyle = UITableViewCellSeparatorStyleSingleLine;
}

- (void) viewDidAppear:(BOOL)animated {
    [super viewDidAppear:animated];
    [self startDiscovery];
}

- (void)viewWillDisappear:(BOOL)animated {
    [super viewWillDisappear:animated];
    [self stopDiscovery];
}

- (void)dealloc {
    [NSNotificationCenter.defaultCenter removeObserver:self];
    ++_discoveryGeneration;
    if (_browser) {
        nw_browser_cancel(_browser);
        _browser = nil;
    }
    for (MULanServiceResolver *resolver in _resolvers.allValues) {
        [resolver cancel];
    }
    [_resolvers removeAllObjects];
}

- (NSArray<MULanServer *> *)discoveredServers { return [_servers copy]; }
- (BOOL)discoveryFailed { return _discoveryFailed; }
- (void)appEnteredBackground:(NSNotification *)notification { [self stopDiscovery]; }
- (void)appBecameActive:(NSNotification *)notification {
    if (self.isViewLoaded && self.view.window) [self startDiscovery];
}

- (void)notifyServersChanged {
    if (self.isViewLoaded && self.view.window) [self.tableView reloadData];
    if (self.serversChangedHandler) self.serversChangedHandler();
}

- (void)startDiscovery {
    if (_browsing) return;
    _browsing = YES;
    _discoveryFailed = NO;
    NSUInteger generation = ++_discoveryGeneration;
    [_servers removeAllObjects];
    for (MULanServiceResolver *resolver in _resolvers.allValues) {
        [resolver cancel];
    }
    [_resolvers removeAllObjects];
    [self notifyServersChanged];

    nw_browse_descriptor_t descriptor = nw_browse_descriptor_create_bonjour_service("_mumble._tcp", "local.");
    nw_parameters_t parameters = nw_parameters_create();
    nw_parameters_set_include_peer_to_peer(parameters, true);
    nw_browser_t browser = nw_browser_create(descriptor, parameters);
    _browser = browser;
    nw_browser_set_queue(browser, dispatch_get_main_queue());

    __weak MULanServerListController *weakSelf = self;
    nw_browser_set_state_changed_handler(browser, ^(nw_browser_state_t state, nw_error_t error) {
        MULanServerListController *owner = weakSelf;
        if (!owner || !owner->_browsing || owner->_discoveryGeneration != generation || owner->_browser != browser) return;
        if (state == nw_browser_state_failed) {
            [owner stopDiscovery];
            owner->_discoveryFailed = YES;
            [owner notifyServersChanged];
        } else if (state == nw_browser_state_waiting && error &&
                   nw_error_get_error_domain(error) == nw_error_domain_dns &&
                   nw_error_get_error_code(error) == kDNSServiceErr_PolicyDenied) {
            owner->_discoveryFailed = YES;
            [owner notifyServersChanged];
        } else if (state == nw_browser_state_ready && owner->_discoveryFailed) {
            owner->_discoveryFailed = NO;
            [owner notifyServersChanged];
        }
    });

    nw_browser_set_browse_results_changed_handler(browser, ^(nw_browse_result_t oldResult, nw_browse_result_t newResult, bool batchComplete) {
        MULanServerListController *owner = weakSelf;
        if (!owner || !owner->_browsing || owner->_discoveryGeneration != generation || owner->_browser != browser) return;
        nw_browse_result_change_t change = nw_browse_result_get_changes(oldResult, newResult);
        if ((change & nw_browse_result_change_result_added) && newResult) {
            [owner handleResultAdded:newResult generation:generation];
        }
        if ((change & nw_browse_result_change_result_removed) && oldResult) {
            [owner handleResultRemoved:oldResult];
        }
        if (batchComplete) {
            [owner notifyServersChanged];
        }
    });

    nw_browser_start(browser);
}

- (void)stopDiscovery {
    _browsing = NO;
    ++_discoveryGeneration;
    if (_browser) {
        nw_browser_cancel(_browser);
        _browser = nil;
    }
    for (MULanServiceResolver *resolver in _resolvers.allValues) {
        [resolver cancel];
    }
    [_resolvers removeAllObjects];
    [_servers removeAllObjects];
}

- (void)handleResultAdded:(nw_browse_result_t)result generation:(NSUInteger)generation {
    nw_endpoint_t endpoint = nw_browse_result_copy_endpoint(result);
    if (!endpoint || nw_endpoint_get_type(endpoint) != nw_endpoint_type_bonjour_service) return;
    const char *rawName = nw_endpoint_get_bonjour_service_name(endpoint);
    const char *rawType = nw_endpoint_get_bonjour_service_type(endpoint);
    const char *rawDomain = nw_endpoint_get_bonjour_service_domain(endpoint);
    NSString *name = rawName ? [NSString stringWithUTF8String:rawName] : nil;
    NSString *type = rawType ? [NSString stringWithUTF8String:rawType] : @"_mumble._tcp";
    NSString *domain = rawDomain ? [NSString stringWithUTF8String:rawDomain] : @"local.";
    if (!name.length) return;

    NSString *key = MULanServiceKey(name, type, domain);
    for (MULanServer *existing in _servers) {
        if ([existing.serviceKey isEqualToString:key]) return;
    }

    MULanServer *server = [[MULanServer alloc] initWithName:name hostName:nil port:0];
    server.serviceKey = key;
    server.serviceType = type;
    server.serviceDomain = domain;
    [_servers addObject:server];
    [_servers sortUsingFunction:MULanServerSort context:NULL];

    __weak MULanServerListController *weakSelf = self;
    __weak MULanServer *weakServer = server;
    MULanServiceResolver *resolver = [[MULanServiceResolver alloc] initWithName:name type:type domain:domain queue:_resolveQueue completion:^(NSString *hostName, NSInteger port) {
        MULanServerListController *owner = weakSelf;
        MULanServer *target = weakServer;
        if (!owner || !owner->_browsing || owner->_discoveryGeneration != generation) return;
        [owner->_resolvers removeObjectForKey:key];
        if (!target) return;
        if (!hostName.length || port <= 0) {
            [owner->_servers removeObjectIdenticalTo:target];
            [owner notifyServersChanged];
            return;
        }
        target.hostName = hostName;
        target.port = port;
        [owner notifyServersChanged];
    }];
    _resolvers[key] = resolver;
    [resolver start];
}

- (void)handleResultRemoved:(nw_browse_result_t)result {
    nw_endpoint_t endpoint = nw_browse_result_copy_endpoint(result);
    if (!endpoint || nw_endpoint_get_type(endpoint) != nw_endpoint_type_bonjour_service) return;
    const char *rawName = nw_endpoint_get_bonjour_service_name(endpoint);
    const char *rawType = nw_endpoint_get_bonjour_service_type(endpoint);
    const char *rawDomain = nw_endpoint_get_bonjour_service_domain(endpoint);
    NSString *name = rawName ? [NSString stringWithUTF8String:rawName] : @"";
    NSString *type = rawType ? [NSString stringWithUTF8String:rawType] : @"_mumble._tcp";
    NSString *domain = rawDomain ? [NSString stringWithUTF8String:rawDomain] : @"local.";
    NSString *key = MULanServiceKey(name, type, domain);

    [_resolvers[key] cancel];
    [_resolvers removeObjectForKey:key];
    for (NSInteger i = (NSInteger)_servers.count - 1; i >= 0; --i) {
        if ([_servers[(NSUInteger)i].serviceKey isEqualToString:key]) {
            [_servers removeObjectAtIndex:(NSUInteger)i];
        }
    }
}

#pragma mark -
#pragma mark Table view data source

- (NSInteger)numberOfSectionsInTableView:(UITableView *)tableView {
    return 1;
}

- (NSInteger)tableView:(UITableView *)tableView numberOfRowsInSection:(NSInteger)section {
    return [_servers count];
}

- (UITableViewCell *)tableView:(UITableView *)tableView cellForRowAtIndexPath:(NSIndexPath *)indexPath {
    MULanServer *server = [_servers objectAtIndex:[indexPath row]];
    MUServerCell *cell = (MUServerCell *)[tableView dequeueReusableCellWithIdentifier:[MUServerCell reuseIdentifier]];
    if (cell == nil) {
        cell = [[MUServerCell alloc] init];
    }
    [cell populateFromDisplayName:server.name hostName:server.hostName port:[NSString stringWithFormat:@"%li", (long)server.port]];
    cell.selectionStyle = UITableViewCellSelectionStyleDefault;
    return (UITableViewCell *) cell;
}

#pragma mark -
#pragma mark Selection

- (void) tableView:(UITableView *)tableView didSelectRowAtIndexPath:(NSIndexPath *)indexPath {
    MULanServer *server = [_servers objectAtIndex:[indexPath row]];
    [tableView deselectRowAtIndexPath:indexPath animated:YES];
    [self presentActionsForServer:server fromViewController:self sourceView:[tableView cellForRowAtIndexPath:indexPath]];
}

- (void)presentActionsForServer:(MULanServer *)server fromViewController:(UIViewController *)parent sourceView:(UIView *)sourceView {
    // Server not yet resolved
    if (server.hostName.length == 0 || server.port <= 0) {
        return;
    }

    UIAlertController* sheetCtrl = [UIAlertController alertControllerWithTitle:server.name
                                                                       message:nil
                                                                preferredStyle:UIAlertControllerStyleActionSheet];

    [sheetCtrl addAction: [UIAlertAction actionWithTitle:NSLocalizedString(@"Cancel", nil)
                                                   style:UIAlertActionStyleCancel
                                                 handler:nil]];
    [sheetCtrl addAction: [UIAlertAction actionWithTitle:NSLocalizedString(@"Add as favourite", nil)
                                                   style:UIAlertActionStyleDefault
                                                 handler:^(UIAlertAction * _Nonnull action) {
        [self presentAddAsFavouriteDialogForServer:server fromViewController:parent];
    }]];
    [sheetCtrl addAction: [UIAlertAction actionWithTitle:NSLocalizedString(@"Connect", nil)
                                                   style:UIAlertActionStyleDefault
                                                 handler:^(UIAlertAction * _Nonnull action) {
        NSString *title = NSLocalizedString(@"Username", nil);
        NSString *msg = NSLocalizedString(@"Please enter the username you wish to use on this server", nil);

        UIAlertController* alertCtrl = [UIAlertController alertControllerWithTitle:title
                                                                           message:msg
                                                                    preferredStyle:UIAlertControllerStyleAlert];
        [alertCtrl addTextFieldWithConfigurationHandler:^(UITextField * _Nonnull textField) {
            NSString *remembered = [MUDatabase usernameForServerWithHostname:server.hostName port:server.port];
            [textField setText:remembered.length ? remembered : [[NSUserDefaults standardUserDefaults] stringForKey:@"DefaultUserName"]];
        }];

        [alertCtrl addAction: [UIAlertAction actionWithTitle:NSLocalizedString(@"Cancel", nil)
                                                       style:UIAlertActionStyleCancel
                                                     handler:nil]];
        [alertCtrl addAction: [UIAlertAction actionWithTitle:NSLocalizedString(@"Connect", nil)
                                                       style:UIAlertActionStyleDefault
                                                     handler:^(UIAlertAction * _Nonnull action) {
            MUConnectionController *connCtrlr = [MUConnectionController sharedController];
            [connCtrlr connectToHostname:server.hostName
                                   port:(NSUInteger)server.port
                           withUsername:[[[alertCtrl textFields] objectAtIndex:0] text]
                            andPassword:nil
                            displayName:server.name
                            channelPath:nil
               withParentViewController:parent];
        }]];

        MUPresentTextFieldAlert(parent, alertCtrl);
    }]];

    MUConfigureServerActionSheet(sheetCtrl, sourceView ?: parent.view);
    [parent presentViewController:sheetCtrl animated:YES completion:nil];
}

- (void)presentAddAsFavouriteDialogForServer:(MULanServer *)server fromViewController:(UIViewController *)parent {
    _actionPresenter = parent;
    MUFavouriteServer *favServ = [[MUFavouriteServer alloc] init];
    [favServ setDisplayName:server.name];
    [favServ setHostName:server.hostName];
    [favServ setPort:(NSUInteger)server.port];
    [favServ setUserName:[MUDatabase usernameForServerWithHostname:server.hostName port:server.port]];

    UINavigationController *modalNav = [[UINavigationController alloc] init];
    modalNav.modalPresentationStyle = UIModalPresentationFormSheet;
    MUFavouriteServerEditViewController *editView = [[MUFavouriteServerEditViewController alloc] initInEditMode:NO withContentOfFavouriteServer:favServ];

    [editView setTarget:self];
    [editView setDoneAction:@selector(doneButtonClicked:)];
    [modalNav pushViewController:editView animated:NO];

    [parent presentViewController:modalNav animated:YES completion:nil];
}

- (void) doneButtonClicked:(id)sender {
    MUFavouriteServerEditViewController *editView = (MUFavouriteServerEditViewController *)sender;
    MUFavouriteServer *favServ = [editView copyFavouriteFromContent];
    [MUDatabase storeFavourite:favServ];

    MUFavouriteServerListController *favController = [[MUFavouriteServerListController alloc] init];
    UINavigationController *navCtrl = (_actionPresenter ?: self).navigationController;
    [navCtrl popToRootViewControllerAnimated:NO];
    [navCtrl pushViewController:favController animated:YES];
}

@end
