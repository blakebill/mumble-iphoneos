// Use of this source code is governed by the BSD-style license in LICENSE.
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
@property(nonatomic, copy, nullable) NSString *serviceKey, *serviceType, *serviceDomain;
@end
@implementation MULanServer
- (instancetype)initWithName:(NSString *)name hostName:(NSString *)hostName port:(NSInteger)port {
    if ((self = [super init])) { _name = [name copy] ?: @""; _hostName = [hostName copy]; _port = port; }
    return self;
}
@end

@interface MULanServiceResolver : NSObject
- (instancetype)initWithName:(NSString *)name type:(NSString *)type domain:(NSString *)domain queue:(dispatch_queue_t)queue completion:(void (^)(NSString * _Nullable, NSInteger))completion;
- (void)start;
- (void)cancel;
@end
@implementation MULanServiceResolver {
    NSString *_name, *_type, *_domain; dispatch_queue_t _queue;
    void (^_completion)(NSString * _Nullable, NSInteger);
    DNSServiceRef _sdRef; dispatch_source_t _timer; BOOL _active, _cancelled;
}
static void MULanResolveCallback(DNSServiceRef sd, DNSServiceFlags fl, uint32_t ifi, DNSServiceErrorType err, const char *fn, const char *ht, uint16_t port, uint16_t tl, const unsigned char *txt, void *ctx) {
    (void)sd; (void)fl; (void)ifi; (void)fn; (void)tl; (void)txt;
    MULanServiceResolver *r = (__bridge MULanServiceResolver *)ctx;
    if (err != kDNSServiceErr_NoError || !ht) { [r teardownOnQueueWithHost:nil port:0 notify:YES]; return; }
    NSString *host = [NSString stringWithUTF8String:ht];
    if (host.length > 1 && [host hasSuffix:@"."]) host = [host substringToIndex:host.length - 1];
    NSInteger hp = (NSInteger)ntohs(port);
    [r teardownOnQueueWithHost:(host.length && hp > 0) ? host : nil port:(host.length && hp > 0) ? hp : 0 notify:YES];
}
- (instancetype)initWithName:(NSString *)name type:(NSString *)type domain:(NSString *)domain queue:(dispatch_queue_t)queue completion:(void (^)(NSString * _Nullable, NSInteger))completion {
    if ((self = [super init])) { _name = [name copy]; _type = [type copy]; _domain = [domain copy]; _queue = queue; _completion = [completion copy]; }
    return self;
}
- (void)start {
    dispatch_async(_queue, ^{
        if (self->_cancelled || self->_active) return;
        DNSServiceRef sd = NULL; void *ret = (void *)CFBridgingRetain(self);
        DNSServiceErrorType err = DNSServiceResolve(&sd, 0, kDNSServiceInterfaceIndexAny, self->_name.UTF8String, self->_type.UTF8String, self->_domain.UTF8String, MULanResolveCallback, ret);
        if (err != kDNSServiceErr_NoError || !sd || DNSServiceSetDispatchQueue(sd, self->_queue) != kDNSServiceErr_NoError) {
            if (sd) DNSServiceRefDeallocate(sd);
            void (^cb)(NSString * _Nullable, NSInteger) = self->_completion; self->_completion = nil;
            if (!self->_cancelled && cb) dispatch_async(dispatch_get_main_queue(), ^{ cb(nil, 0); });
            CFRelease((CFTypeRef)ret); return;
        }
        self->_sdRef = sd; self->_active = YES;
        self->_timer = dispatch_source_create(DISPATCH_SOURCE_TYPE_TIMER, 0, 0, self->_queue);
        dispatch_source_set_timer(self->_timer, dispatch_time(DISPATCH_TIME_NOW, 10LL * NSEC_PER_SEC), DISPATCH_TIME_FOREVER, 250LL * NSEC_PER_MSEC);
        dispatch_source_set_event_handler(self->_timer, ^{ [self teardownOnQueueWithHost:nil port:0 notify:YES]; });
        dispatch_resume(self->_timer);
    });
}
- (void)cancel { dispatch_async(_queue, ^{ self->_cancelled = YES; [self teardownOnQueueWithHost:nil port:0 notify:NO]; }); }
- (void)teardownOnQueueWithHost:(NSString *)host port:(NSInteger)port notify:(BOOL)notify {
    if (!_active) return;
    _active = NO; void (^cb)(NSString * _Nullable, NSInteger) = _completion; _completion = nil;
    if (_timer) { dispatch_source_cancel(_timer); _timer = nil; }
    if (_sdRef) { DNSServiceRefDeallocate(_sdRef); _sdRef = NULL; }
    if (notify && !_cancelled && cb) { NSString *h = [host copy]; dispatch_async(dispatch_get_main_queue(), ^{ cb(h, port); }); }
    CFRelease((__bridge CFTypeRef)self);
}
@end

static NSString *MULanParseEndpoint(nw_browse_result_t res, NSString **nameOut, NSString **typeOut, NSString **domainOut) {
    nw_endpoint_t ep = nw_browse_result_copy_endpoint(res);
    if (!ep || nw_endpoint_get_type(ep) != nw_endpoint_type_bonjour_service) return nil;
    const char *rn = nw_endpoint_get_bonjour_service_name(ep), *rt = nw_endpoint_get_bonjour_service_type(ep), *rd = nw_endpoint_get_bonjour_service_domain(ep);
    NSString *name = rn ? [NSString stringWithUTF8String:rn] : @"", *type = rt ? [NSString stringWithUTF8String:rt] : @"_mumble._tcp", *domain = rd ? [NSString stringWithUTF8String:rd] : @"local.";
    if (nameOut) *nameOut = name; if (typeOut) *typeOut = type; if (domainOut) *domainOut = domain;
    return [@[name, type, domain] componentsJoinedByString:@"\x1f"];
}
static NSComparisonResult MULanServerSort(MULanServer *a, MULanServer *b, void *ctx) { (void)ctx; return [a.name localizedStandardCompare:b.name]; }

@interface MULanServerListController () {
    nw_browser_t _browser; dispatch_queue_t _resolveQueue;
    NSMutableArray<MULanServer *> *_servers;
    NSMutableDictionary<NSString *, MULanServer *> *_serversByKey;
    NSMutableDictionary<NSString *, MULanServiceResolver *> *_resolvers;
    BOOL _browsing, _discoveryFailed, _needsSort, _publishScheduled;
    NSUInteger _discoveryGeneration; __weak UIViewController *_actionPresenter;
}
@end
@implementation MULanServerListController
- (id)init {
    if ((self = [super initWithStyle:UITableViewStylePlain])) {
        _servers = [NSMutableArray new]; _serversByKey = [NSMutableDictionary new]; _resolvers = [NSMutableDictionary new];
        _resolveQueue = dispatch_queue_create("com.rubycore.mumble.bonjour-resolve", DISPATCH_QUEUE_SERIAL);
        [NSNotificationCenter.defaultCenter addObserver:self selector:@selector(appEnteredBackground:) name:UIApplicationDidEnterBackgroundNotification object:nil];
        [NSNotificationCenter.defaultCenter addObserver:self selector:@selector(appBecameActive:) name:UIApplicationDidBecomeActiveNotification object:nil];
    }
    return self;
}
- (void)viewWillAppear:(BOOL)animated { [super viewWillAppear:animated]; self.navigationItem.title = NSLocalizedString(@"LAN Servers", nil); self.tableView.separatorStyle = UITableViewCellSeparatorStyleSingleLine; }
- (void)viewDidAppear:(BOOL)animated { [super viewDidAppear:animated]; [self startDiscovery]; }
- (void)viewWillDisappear:(BOOL)animated { [super viewWillDisappear:animated]; [self stopDiscovery]; }
- (void)dealloc { [NSNotificationCenter.defaultCenter removeObserver:self]; ++_discoveryGeneration; [self teardownBrowserAndResolvers]; }
- (void)teardownBrowserAndResolvers {
    if (_browser) { nw_browser_cancel(_browser); _browser = nil; }
    for (MULanServiceResolver *r in _resolvers.allValues) [r cancel];
    [_resolvers removeAllObjects];
}
- (void)sortIfNeeded { if (_needsSort) { [_servers sortUsingFunction:MULanServerSort context:NULL]; _needsSort = NO; } }
- (NSArray<MULanServer *> *)discoveredServers { [self sortIfNeeded]; return [_servers copy]; }
- (BOOL)discoveryFailed { return _discoveryFailed; }
- (void)appEnteredBackground:(NSNotification *)n { [self stopDiscovery]; }
- (void)appBecameActive:(NSNotification *)n { if (self.isViewLoaded && self.view.window) [self startDiscovery]; }
- (void)notifyServersChanged {
    _publishScheduled = NO; [self sortIfNeeded];
    if (self.isViewLoaded && self.view.window) [self.tableView reloadData];
    if (self.serversChangedHandler) self.serversChangedHandler();
}
- (void)scheduleServersChanged {
    if (_publishScheduled) return;
    _publishScheduled = YES; NSUInteger gen = _discoveryGeneration; __weak MULanServerListController *ws = self;
    dispatch_async(dispatch_get_main_queue(), ^{ MULanServerListController *o = ws; if (o && o->_publishScheduled && o->_discoveryGeneration == gen) [o notifyServersChanged]; });
}
- (void)startDiscovery {
    if (_browsing) return;
    BOOL warm = _servers.count > 0;
    _browsing = YES; _discoveryFailed = NO; _publishScheduled = NO; NSUInteger gen = ++_discoveryGeneration;
    [self teardownBrowserAndResolvers];
    if (!warm) { _needsSort = NO; [_servers removeAllObjects]; [_serversByKey removeAllObjects]; [self notifyServersChanged]; }
    NSMutableSet<NSString *> *liveKeys = warm ? [NSMutableSet setWithCapacity:_serversByKey.count] : nil;
    __block BOOL syncedWarm = !warm;
    void (^pruneStale)(MULanServerListController *) = ^(MULanServerListController *o) {
        if (syncedWarm) return;
        syncedWarm = YES;
        for (NSString *k in o->_serversByKey.allKeys) if (![liveKeys containsObject:k]) {
            [o->_resolvers[k] cancel]; [o->_resolvers removeObjectForKey:k];
            MULanServer *s = o->_serversByKey[k]; [o->_serversByKey removeObjectForKey:k]; if (s) [o->_servers removeObjectIdenticalTo:s];
        }
    };
    nw_browse_descriptor_t desc = nw_browse_descriptor_create_bonjour_service("_mumble._tcp", "local.");
    nw_parameters_t params = nw_parameters_create(); nw_parameters_set_include_peer_to_peer(params, true);
    nw_browser_t browser = nw_browser_create(desc, params); _browser = browser; nw_browser_set_queue(browser, dispatch_get_main_queue());
    __weak MULanServerListController *ws = self;
    nw_browser_set_state_changed_handler(browser, ^(nw_browser_state_t state, nw_error_t err) {
        MULanServerListController *o = ws; if (!o || !o->_browsing || o->_discoveryGeneration != gen || o->_browser != browser) return;
        if (state == nw_browser_state_failed) { [o stopDiscovery]; o->_discoveryFailed = YES; [o notifyServersChanged]; }
        else if (state == nw_browser_state_waiting && err && nw_error_get_error_domain(err) == nw_error_domain_dns && nw_error_get_error_code(err) == kDNSServiceErr_PolicyDenied) { [o->_servers removeAllObjects]; [o->_serversByKey removeAllObjects]; o->_discoveryFailed = YES; [o notifyServersChanged]; }
        else if (state == nw_browser_state_ready && o->_discoveryFailed) { o->_discoveryFailed = NO; [o notifyServersChanged]; }
    });
    nw_browser_set_browse_results_changed_handler(browser, ^(nw_browse_result_t oldR, nw_browse_result_t newR, bool batchComplete) {
        MULanServerListController *o = ws; if (!o || !o->_browsing || o->_discoveryGeneration != gen || o->_browser != browser) return;
        nw_browse_result_change_t ch = nw_browse_result_get_changes(oldR, newR);
        if ((ch & nw_browse_result_change_result_added) && newR) {
            if (!syncedWarm) { NSString *k = MULanParseEndpoint(newR, NULL, NULL, NULL); if (k) [liveKeys addObject:k]; }
            [o handleResultAdded:newR generation:gen];
        }
        if ((ch & nw_browse_result_change_result_removed) && oldR) [o handleResultRemoved:oldR];
        if (batchComplete) { pruneStale(o); [o notifyServersChanged]; }
    });
    nw_browser_start(browser);
    if (warm) dispatch_after(dispatch_time(DISPATCH_TIME_NOW, 2LL * NSEC_PER_SEC), dispatch_get_main_queue(), ^{
        MULanServerListController *o = ws; if (!o || !o->_browsing || o->_discoveryGeneration != gen || syncedWarm) return;
        pruneStale(o); [o notifyServersChanged];
    });
}
- (void)pauseDiscovery {
    if (!_browsing) return;
    _browsing = NO; _publishScheduled = NO; ++_discoveryGeneration; [self teardownBrowserAndResolvers];
    BOOL pruned = NO;
    for (NSInteger i = (NSInteger)_servers.count - 1; i >= 0; --i) {
        MULanServer *s = _servers[(NSUInteger)i];
        if (!s.hostName.length || s.port <= 0) { if (s.serviceKey) [_serversByKey removeObjectForKey:s.serviceKey]; [_servers removeObjectAtIndex:(NSUInteger)i]; pruned = YES; }
    }
    if (pruned) [self notifyServersChanged];
}
- (void)stopDiscovery { _browsing = NO; _needsSort = NO; _publishScheduled = NO; ++_discoveryGeneration; [self teardownBrowserAndResolvers]; [_servers removeAllObjects]; [_serversByKey removeAllObjects]; }
- (void)handleResultAdded:(nw_browse_result_t)result generation:(NSUInteger)gen {
    NSString *name = nil, *type = nil, *domain = nil; NSString *key = MULanParseEndpoint(result, &name, &type, &domain);
    if (!key || !name.length || _resolvers[key]) return;
    MULanServer *server = _serversByKey[key];
    if (!server) {
        server = [[MULanServer alloc] initWithName:name hostName:nil port:0];
        server.serviceKey = key; server.serviceType = type; server.serviceDomain = domain;
        _serversByKey[key] = server; [_servers addObject:server]; _needsSort = YES;
    }
    __weak MULanServerListController *ws = self; __weak MULanServer *wSrv = server;
    MULanServiceResolver *r = [[MULanServiceResolver alloc] initWithName:name type:type domain:domain queue:_resolveQueue completion:^(NSString *host, NSInteger port) {
        MULanServerListController *o = ws; MULanServer *t = wSrv; if (!o || !o->_browsing || o->_discoveryGeneration != gen) return;
        [o->_resolvers removeObjectForKey:key]; if (!t) return;
        if (!host.length || port <= 0) { if (o->_serversByKey[key] == t) [o->_serversByKey removeObjectForKey:key]; [o->_servers removeObjectIdenticalTo:t]; }
        else { t.hostName = host; t.port = port; }
        [o scheduleServersChanged];
    }];
    _resolvers[key] = r; [r start];
}
- (void)handleResultRemoved:(nw_browse_result_t)result {
    NSString *key = MULanParseEndpoint(result, NULL, NULL, NULL); if (!key) return;
    [_resolvers[key] cancel]; [_resolvers removeObjectForKey:key];
    MULanServer *s = _serversByKey[key]; if (s) { [_serversByKey removeObjectForKey:key]; [_servers removeObjectIdenticalTo:s]; }
}
- (NSInteger)numberOfSectionsInTableView:(UITableView *)tv { return 1; }
- (NSInteger)tableView:(UITableView *)tv numberOfRowsInSection:(NSInteger)s { return (NSInteger)_servers.count; }
- (UITableViewCell *)tableView:(UITableView *)tv cellForRowAtIndexPath:(NSIndexPath *)ip {
    MULanServer *s = _servers[(NSUInteger)ip.row]; MUServerCell *cell = (MUServerCell *)[tv dequeueReusableCellWithIdentifier:MUServerCell.reuseIdentifier] ?: [MUServerCell new];
    [cell populateFromDisplayName:s.name hostName:s.hostName port:[NSString stringWithFormat:@"%li", (long)s.port]]; cell.selectionStyle = UITableViewCellSelectionStyleDefault; return cell;
}
- (void)tableView:(UITableView *)tv didSelectRowAtIndexPath:(NSIndexPath *)ip {
    MULanServer *s = _servers[(NSUInteger)ip.row]; [tv deselectRowAtIndexPath:ip animated:YES];
    [self presentActionsForServer:s fromViewController:self sourceView:[tv cellForRowAtIndexPath:ip]];
}
- (void)presentActionsForServer:(MULanServer *)s fromViewController:(UIViewController *)parent sourceView:(UIView *)src {
    if (!s.hostName.length || s.port <= 0) return;
    [MUConnectionController presentServerActionsWithName:s.name hostname:s.hostName port:(NSUInteger)s.port fromViewController:parent sourceView:src onAddFavourite:^{ [self presentAddAsFavouriteDialogForServer:s fromViewController:parent]; }];
}
- (void)presentAddAsFavouriteDialogForServer:(MULanServer *)s fromViewController:(UIViewController *)parent {
    _actionPresenter = parent;
    MUFavouriteServer *fav = [[MUFavouriteServer alloc] initWithDisplayName:s.name hostName:s.hostName port:(NSUInteger)s.port userName:[MUDatabase usernameForServerWithHostname:s.hostName port:s.port] password:nil];
    MUFavouriteServerEditViewController *edit = [[MUFavouriteServerEditViewController alloc] initInEditMode:NO withContentOfFavouriteServer:fav];
    edit.target = self; edit.doneAction = @selector(doneButtonClicked:); MUPresentFormSheet(parent, edit);
}
- (void)doneButtonClicked:(id)sender {
    [MUDatabase storeFavourite:[(MUFavouriteServerEditViewController *)sender copyFavouriteFromContent]];
    UINavigationController *nav = (_actionPresenter ?: self).navigationController;
    [nav popToRootViewControllerAnimated:NO]; [nav pushViewController:[MUFavouriteServerListController new] animated:YES];
}
@end
