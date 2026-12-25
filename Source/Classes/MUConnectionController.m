// Use of this source code is governed by the BSD-style license in LICENSE.
#import "MUConnectionController.h"
#import "MUConnectionPresentation.h"
#import "MUInterface.h"
#import "MUApplicationDelegate.h"
#import "MUServerRootViewController.h"
#import "MUServerCertificateTrustViewController.h"
#import "MUCertificateController.h"
#import "MUCertificateChainBuilder.h"
#import "MUDatabase.h"
#import "MUFavouriteServer.h"
#import "Mumble-Swift.h"
#import "MLClient.h"

NSNotificationName const MUConnectionStateDidChangeNotification = @"MUConnectionStateDidChangeNotification";
static NSString *MUCertificatePinnedDigest(MLCertificate *cert) {
    NSString *sha256 = [cert hexDigestOfKind:@"sha256"].lowercaseString;
    return sha256.length == 64 ? [@"sha256:" stringByAppendingString:sha256] : cert.hexDigest.lowercaseString;
}
static BOOL MUCertificateMatchesStoredDigest(MLCertificate *cert, NSString *stored, BOOL *needsUpgrade) {
    if (needsUpgrade) *needsUpgrade = NO;
    NSString *pin = [stored stringByTrimmingCharactersInSet:NSCharacterSet.whitespaceAndNewlineCharacterSet].lowercaseString;
    if (!pin.length) return NO;
    NSString *s256 = [cert hexDigestOfKind:@"sha256"].lowercaseString, *s1 = [cert hexDigestOfKind:@"sha1"].lowercaseString;
    if ([pin hasPrefix:@"sha256:"]) return s256.length == 64 && [[pin substringFromIndex:7] isEqualToString:s256];
    if ([pin hasPrefix:@"sha1:"]) { BOOL m = s1.length == 40 && [[pin substringFromIndex:5] isEqualToString:s1]; if (m && needsUpgrade && s256.length == 64) *needsUpgrade = YES; return m; }
    if (pin.length == 64 && s256.length == 64 && [pin isEqualToString:s256]) { if (needsUpgrade) *needsUpgrade = YES; return YES; }
    if (pin.length == 40 && s1.length == 40 && [pin isEqualToString:s1]) { if (needsUpgrade && s256.length == 64) *needsUpgrade = YES; return YES; }
    return NO;
}
@interface MUConnectionController () <MLConnectionDelegate, MLServerModelDelegate, MUServerCertificateTrustViewControllerProtocol> {
    MLConnection *_connection; MLServerModel *_serverModel; MUServerRootViewController *_serverRoot;
    __weak UIViewController *_parentViewController; MUConnectionPresentation *_presentation;
    __weak MUServerCertificateTrustViewController *_trustView; MUConnectionState _state;
    BOOL _joinedSession, _stateNotificationScheduled, _savePasswordOnJoin, _activityUpdateScheduled, _lastLAMuted, _lastLADeafened, _lastLAReconnecting;
    UIAlertController *_alertCtrl, *_rejectAlertCtrl;
    NSString *_hostname, *_username, *_password, *_displayName, *_activeServerName, *_lastLAChannel, *_lastLASpeaker;
    NSArray<NSString *> *_targetChannelPath; NSUInteger _port, _connectionAttempt, _activityGeneration; NSInteger _favouritePrimaryKey, _lastLAParticipants;
}
@end
@implementation MUConnectionController
- (instancetype)init {
    if ((self = [super init])) {
        _presentation = [MUConnectionPresentation new];
        [NSNotificationCenter.defaultCenter addObserver:self selector:@selector(systemInputMuteChanged:) name:MLAudioSystemInputMuteDidChangeNotification object:nil];
        [MUCallActivityController.shared cleanupStaleActivities]; __weak MUConnectionController *ws = self;
        [MUCallActivityController.shared registerToggleMuteHandler:^BOOL{
            MUConnectionController *o = ws; MLUser *u = o ? o->_serverModel.connectedUser : nil; if (!u || u.isMuted || u.isSuppressed) return NO;
            BOOL m = !u.isSelfMuted; [o->_serverModel setSelfMuted:m andSelfDeafened:m && u.isSelfDeafened]; return YES;
        }];
        [MUCallActivityController.shared registerToggleDeafenHandler:^BOOL{
            MUConnectionController *o = ws; MLUser *u = o ? o->_serverModel.connectedUser : nil; if (!u || u.isDeafened) return NO;
            [o->_serverModel setSelfMuted:u.isSelfDeafened ? NO : u.isSelfMuted andSelfDeafened:!u.isSelfDeafened]; return YES;
        }];
    }
    return self;
}
- (void)dealloc {
    [NSNotificationCenter.defaultCenter removeObserver:self]; [_serverModel removeDelegate:self]; _connection.delegate = nil;
    MLConnection *c = _connection; if (NSThread.isMainThread) [c disconnect]; else dispatch_async(dispatch_get_main_queue(), ^{ [c disconnect]; });
}
- (MUConnectionState)state { return _state; }
- (BOOL)isConnected { return _state == MUConnectionStateConnected; }
- (BOOL)hasActiveSession { return _state == MUConnectionStateConnected || _state == MUConnectionStateReconnecting; }
- (BOOL)hasPendingConnection { return _state == MUConnectionStateConnecting || _state == MUConnectionStateAuthenticating || _state == MUConnectionStateAwaitingCertificate || _state == MUConnectionStateAwaitingCredentials; }
- (void)transitionToState:(MUConnectionState)state {
    NSAssert(NSThread.isMainThread, @"Connection state belongs to the main thread");
    if (_state == state) return;
    _state = state; if (_stateNotificationScheduled) return;
    _stateNotificationScheduled = YES; __weak MUConnectionController *ws = self;
    dispatch_async(dispatch_get_main_queue(), ^{ MUConnectionController *o = ws; if (!o) return; o->_stateNotificationScheduled = NO; [NSNotificationCenter.defaultCenter postNotificationName:MUConnectionStateDidChangeNotification object:o]; });
}
+ (MUConnectionController *)sharedController { static MUConnectionController *nc; static dispatch_once_t t; dispatch_once(&t, ^{ nc = [MUConnectionController new]; }); return nc; }
+ (void)presentServerActionsWithName:(NSString *)name hostname:(NSString *)hostname port:(NSUInteger)port fromViewController:(UIViewController *)parent sourceView:(UIView *)src onAddFavourite:(dispatch_block_t)onAddFavourite {
    if (!parent || !hostname.length || !port) return;
    UIAlertController *sheet = [UIAlertController alertControllerWithTitle:name message:nil preferredStyle:UIAlertControllerStyleActionSheet];
    MUConfigureServerActionSheet(sheet, src ?: parent.view);
    [sheet addAction:[UIAlertAction actionWithTitle:NSLocalizedString(@"Cancel", nil) style:UIAlertActionStyleCancel handler:nil]];
    [sheet addAction:[UIAlertAction actionWithTitle:NSLocalizedString(@"Add as favourite", nil) style:UIAlertActionStyleDefault handler:^(UIAlertAction *a) { if (onAddFavourite) onAddFavourite(); }]];
    [sheet addAction:[UIAlertAction actionWithTitle:NSLocalizedString(@"Connect", nil) style:UIAlertActionStyleDefault handler:^(UIAlertAction *a) {
        UIAlertController *al = [UIAlertController alertControllerWithTitle:NSLocalizedString(@"Username", nil) message:NSLocalizedString(@"Please enter the username you wish to use on this server", nil) preferredStyle:UIAlertControllerStyleAlert];
        [al addTextFieldWithConfigurationHandler:^(UITextField *tf) { NSString *rem = [MUDatabase usernameForServerWithHostname:hostname port:(NSInteger)port]; tf.text = rem.length ? rem : [NSUserDefaults.standardUserDefaults stringForKey:@"DefaultUserName"]; }];
        [al addAction:[UIAlertAction actionWithTitle:NSLocalizedString(@"Cancel", nil) style:UIAlertActionStyleCancel handler:nil]];
        __weak UIAlertController *wa = al;
        [al addAction:[UIAlertAction actionWithTitle:NSLocalizedString(@"Connect", nil) style:UIAlertActionStyleDefault handler:^(UIAlertAction *b) {
            [MUConnectionController.sharedController connectToHostname:hostname port:port withUsername:wa.textFields.firstObject.text andPassword:nil displayName:name channelPath:nil withParentViewController:parent];
        }]];
        MUPresentTextFieldAlert(parent, al);
    }]];
    [parent presentViewController:sheet animated:YES completion:nil];
}
- (void)connectToHostname:(NSString *)h port:(NSUInteger)p withUsername:(NSString *)u andPassword:(NSString *)pw withParentViewController:(UIViewController *)parent { [self beginConnectionToHostname:h port:p username:u password:pw displayName:nil channelPath:nil favouriteKey:-1 parent:parent]; }
- (void)connectToHostname:(NSString *)h port:(NSUInteger)p withUsername:(NSString *)u andPassword:(NSString *)pw displayName:(NSString *)d channelPath:(NSArray<NSString *> *)cp withParentViewController:(UIViewController *)parent { [self beginConnectionToHostname:h port:p username:u password:pw displayName:d channelPath:cp favouriteKey:-1 parent:parent]; }
- (void)connectToFavouriteServer:(MUFavouriteServer *)s withParentViewController:(UIViewController *)parent { [self beginConnectionToHostname:s.hostName port:s.port username:s.userName.length ? s.userName : [NSUserDefaults.standardUserDefaults stringForKey:@"DefaultUserName"] password:s.password displayName:s.displayName channelPath:nil favouriteKey:s.primaryKey parent:parent]; }
- (void)beginConnectionToHostname:(NSString *)h port:(NSUInteger)p username:(NSString *)u password:(NSString *)pw displayName:(NSString *)d channelPath:(NSArray<NSString *> *)cp favouriteKey:(NSInteger)key parent:(UIViewController *)parent {
    [self disconnectFromServer]; _presentation = [MUConnectionPresentation new]; _presentation.presenter = parent;
    _hostname = [h copy]; _port = p; _username = [u copy]; _password = [pw copy]; _displayName = [d copy]; _targetChannelPath = [cp copy];
    _favouritePrimaryKey = key; _savePasswordOnJoin = NO; _rejectAlertCtrl = nil; _parentViewController = parent;
    [self establishConnection]; [self showConnectingView];
}
- (void)setForceTCP:(BOOL)forceTCP { NSAssert(NSThread.isMainThread, @"Connection state belongs to the main thread"); _connection.forceTCP = forceTCP; }
- (void)disconnectFromServer {
    NSAssert(NSThread.isMainThread, @"Connection state belongs to the main thread");
    ++_connectionAttempt; [_presentation invalidate]; _alertCtrl = nil; _rejectAlertCtrl = nil;
    [self transitionToState:MUConnectionStateDisconnecting]; [(_serverRoot.presentingViewController ?: _serverRoot) dismissViewControllerAnimated:YES completion:nil];
    [self teardownConnection];
    _savePasswordOnJoin = NO; _username = nil; _password = nil; _hostname = nil; _displayName = nil; _targetChannelPath = nil; _parentViewController = nil;
}
- (void)showTerminalErrorWithTitle:(NSString *)title message:(NSString *)msg {
    UIViewController *presenter = _serverRoot.presentingViewController ?: _parentViewController;
    [self disconnectFromServer]; _presentation.presenter = presenter; if (!msg.length) return;
    UIAlertController *al = [UIAlertController alertControllerWithTitle:title message:msg preferredStyle:UIAlertControllerStyleAlert];
    [al addAction:[UIAlertAction actionWithTitle:NSLocalizedString(@"OK", nil) style:UIAlertActionStyleCancel handler:nil]];
    NSUInteger attempt = _connectionAttempt; __weak MUConnectionController *ws = self;
    [_presentation presentAlert:al whileCurrent:^BOOL{ MUConnectionController *o = ws; return o && o->_connectionAttempt == attempt && o.state == MUConnectionStateIdle; }];
}
- (void)showConnectingView {
    if (!_connection) return;
    if (_state != MUConnectionStateAuthenticating) [self transitionToState:MUConnectionStateConnecting];
    NSUInteger attempt = _connectionAttempt;
    _alertCtrl = [UIAlertController alertControllerWithTitle:[NSString stringWithFormat:@"%@...", NSLocalizedString(@"Connecting", nil)] message:[NSString stringWithFormat:NSLocalizedString(@"Connecting to %@:%lu", @"Connecting to hostname:port"), _hostname, (unsigned long)_port] preferredStyle:UIAlertControllerStyleAlert];
    __weak MUConnectionController *ws = self;
    [_alertCtrl addAction:[UIAlertAction actionWithTitle:NSLocalizedString(@"Cancel", nil) style:UIAlertActionStyleCancel handler:^(UIAlertAction *a) { MUConnectionController *o = ws; if (o && attempt == o->_connectionAttempt) [o disconnectFromServer]; }]];
    [self presentConnectionAlert:_alertCtrl forAttempt:_connectionAttempt];
}
- (void)presentConnectionAlert:(UIAlertController *)alert forAttempt:(NSUInteger)attempt {
    __weak MUConnectionController *ws = self;
    [_presentation presentAlert:alert whileCurrent:^BOOL{ MUConnectionController *o = ws; return o && attempt == o->_connectionAttempt && (alert == o->_alertCtrl || alert == o->_rejectAlertCtrl); }];
}
- (void)hideConnectingViewWithCompletion:(dispatch_block_t)done { UIAlertController *c = _alertCtrl; _alertCtrl = nil; [_presentation dismissAlert:c completion:done]; }
- (void)establishConnection {
    [self teardownConnection]; _connectionAttempt++; _joinedSession = NO; [self transitionToState:MUConnectionStateConnecting];
    _connection = [MLConnection new]; _connection.delegate = self; _connection.forceTCP = [NSUserDefaults.standardUserDefaults boolForKey:@"NetworkForceTCP"];
    _serverModel = [[MLServerModel alloc] initWithConnection:_connection]; [_serverModel addDelegate:self];
    _serverRoot = [[MUServerRootViewController alloc] initWithConnection:_connection andServerModel:_serverModel];
    __weak MUConnectionController *ws = self; __weak MLConnection *owned = _connection;
    _serverRoot.disconnectHandler = ^(NSString *title, NSString *msg) { MUConnectionController *o = ws; if (!o || o->_connection != owned || !owned) return; if (msg.length) [o showTerminalErrorWithTitle:title message:msg]; else [o disconnectFromServer]; };
    NSData *certRef = [NSUserDefaults.standardUserDefaults objectForKey:@"DefaultCertificate"];
    if (certRef) _connection.certificateChain = [MUCertificateChainBuilder buildChainFromPersistentRef:certRef];
    [_connection connectToHost:_hostname port:_port];
}
- (void)teardownConnection {
    _activityUpdateScheduled = NO; ++_activityGeneration; _lastLAChannel = nil; _lastLASpeaker = nil; _lastLAParticipants = 0; [_serverModel removeDelegate:self]; _serverModel = nil;
    _connection.delegate = nil; [_connection disconnect]; _connection = nil; _serverRoot = nil; _trustView = nil; _activeServerName = nil;
    [MUCallActivityController.shared end]; [MUApplicationDelegate setApplicationBadgeCount:0]; _joinedSession = NO; [self transitionToState:MUConnectionStateIdle];
}
- (void)systemInputMuteChanged:(NSNotification *)n {
    MLUser *u = _serverModel.connectedUser; if (!u || !_joinedSession) return;
    BOOL muted = [n.userInfo[MLAudioSystemInputMutedKey] boolValue];
    if (u.isMuted || u.isSuppressed) { if (!muted) [MLAudio.sharedAudio syncSystemInputMute:YES]; return; }
    if (u.isSelfMuted != muted) [_serverModel setSelfMuted:muted andSelfDeafened:muted ? u.isSelfDeafened : NO];
}
- (void)updateCallLiveActivity {
    _activityUpdateScheduled = NO; ++_activityGeneration; MLUser *me = _serverModel.connectedUser; if (!_joinedSession || !me) return;
    MLChannel *ch = me.channel ?: _serverModel.rootChannel; NSString *first = nil; NSUInteger remote = 0;
    for (MLUser *u in ch.users) if (u != me && u.talkState != MLTalkStatePassive && !u.isLocalMuted) { if (!first) first = u.userName ?: @""; remote++; }
    BOOL selfTalk = me.talkState != MLTalkStatePassive && !me.isSelfMuted && !me.isMuted && !me.isSuppressed;
    NSString *spk = remote == 1 ? first : remote > 1 ? [NSString stringWithFormat:@"%@ +%lu", first, (unsigned long)(remote - 1)] : (selfTalk ? me.userName : nil);
    NSString *chName = ch.channelName.length ? ch.channelName : @"Root";
    BOOL muted = me.isSelfMuted || me.isMuted || me.isSuppressed, deaf = me.isSelfDeafened || me.isDeafened, rec = _state == MUConnectionStateReconnecting;
    NSInteger parts = (NSInteger)MAX((NSUInteger)1, ch.users.count);
    BOOL sameSpk = (_lastLASpeaker == spk) || (_lastLASpeaker && [spk isEqualToString:_lastLASpeaker]);
    if (_lastLAChannel && [_lastLAChannel isEqualToString:chName] && sameSpk && _lastLAMuted == muted && _lastLADeafened == deaf && _lastLAReconnecting == rec && _lastLAParticipants == parts) return;
    _lastLAChannel = [chName copy]; _lastLASpeaker = [spk copy]; _lastLAMuted = muted; _lastLADeafened = deaf; _lastLAReconnecting = rec; _lastLAParticipants = parts;
    [MUCallActivityController.shared updateWithChannelName:chName activeSpeaker:spk muted:muted deafened:deaf reconnecting:rec participantCount:parts];
}
- (void)scheduleCallLiveActivityUpdate {
    if (!_joinedSession || _activityUpdateScheduled) return;
    _activityUpdateScheduled = YES; NSUInteger gen = ++_activityGeneration; __weak MUConnectionController *ws = self;
    int64_t ms = UIApplication.sharedApplication.applicationState == UIApplicationStateBackground ? 500 : 150;
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, ms * NSEC_PER_MSEC), dispatch_get_main_queue(), ^{ MUConnectionController *o = ws; if (o && o->_activityGeneration == gen) [o updateCallLiveActivity]; });
}
- (void)connectionOpened:(MLConnection *)conn {
    if (conn != _connection || _state != MUConnectionStateConnecting) return;
    [self transitionToState:MUConnectionStateAuthenticating];
    NSUInteger attempt = _connectionAttempt; NSString *u = [_username copy], *pw = [_password copy]; __weak MUConnectionController *ws = self;
    dispatch_async(dispatch_get_global_queue(QOS_CLASS_USER_INITIATED, 0), ^{
        NSArray *tokens = [MUDatabase accessTokensForServerWithHostname:conn.hostname port:conn.port];
        dispatch_async(dispatch_get_main_queue(), ^{ MUConnectionController *o = ws; if (o && o->_connection == conn && o->_connectionAttempt == attempt && o.state == MUConnectionStateAuthenticating) [conn authenticateWithUsername:u password:pw accessTokens:tokens]; });
    });
}
- (void)connection:(MLConnection *)c willReconnectAfterDelay:(NSTimeInterval)d attempt:(NSUInteger)a { if (c == _connection && _joinedSession) { [self transitionToState:MUConnectionStateReconnecting]; [(id<MLConnectionDelegate>)_serverRoot connection:c willReconnectAfterDelay:d attempt:a]; [self updateCallLiveActivity]; } }
- (void)connectionDidRestoreSession:(MLConnection *)c { if (c == _connection && _joinedSession) { [self transitionToState:MUConnectionStateConnected]; [(id<MLConnectionDelegate>)_serverRoot connectionDidRestoreSession:c]; [self updateCallLiveActivity]; } }
- (void)connection:(MLConnection *)c closedWithError:(NSError *)e { if (c == _connection) [self showTerminalErrorWithTitle:NSLocalizedString(@"Connection closed", nil) message:e.localizedDescription]; }
- (void)connection:(MLConnection *)c unableToConnectWithError:(NSError *)e { if (c == _connection) [self showTerminalErrorWithTitle:NSLocalizedString(@"Unable to connect", nil) message:e.localizedDescription]; }
- (void)connection:(MLConnection *)conn trustFailureInCertificateChain:(NSArray *)chain {
    if (conn != _connection) return;
    [self transitionToState:MUConnectionStateAwaitingCertificate]; NSUInteger attempt = _connectionAttempt; MLCertificate *cert = conn.peerCertificates.firstObject;
    if (!cert) { [self showTerminalErrorWithTitle:NSLocalizedString(@"Unable to validate server certificate", nil) message:NSLocalizedString(@"Mumble was unable to validate the certificate chain of the server.", nil)]; return; }
    __weak MUConnectionController *ws = self;
    dispatch_async(dispatch_get_global_queue(QOS_CLASS_USER_INITIATED, 0), ^{
        NSString *digest = [MUDatabase digestForServerWithHostname:conn.hostname port:conn.port];
        dispatch_async(dispatch_get_main_queue(), ^{ MUConnectionController *o = ws; if (o && o->_connection == conn && attempt == o->_connectionAttempt && [cert.certificate isEqual:conn.peerCertificates.firstObject.certificate]) [o showTrustDecisionForConnection:conn certificate:cert storedDigest:digest attempt:attempt]; });
    });
}
- (void)showTrustDecisionForConnection:(MLConnection *)conn certificate:(MLCertificate *)cert storedDigest:(NSString *)stored attempt:(NSUInteger)attempt {
    __weak MUConnectionController *ws = self;
    BOOL (^curCert)(void) = ^BOOL{ MUConnectionController *o = ws; return o && o->_connection == conn && attempt == o->_connectionAttempt && [cert.certificate isEqual:conn.peerCertificates.firstObject.certificate]; };
    if (stored) {
        BOOL upg = NO;
        if (MUCertificateMatchesStoredDigest(cert, stored, &upg)) {
            if (upg) { NSString *up = MUCertificatePinnedDigest(cert), *h = [conn.hostname copy]; NSUInteger p = conn.port; dispatch_async(dispatch_get_global_queue(QOS_CLASS_UTILITY, 0), ^{ [MUDatabase storeDigest:up forServerWithHostname:h port:p]; }); }
            conn.ignoreSSLVerification = YES; [self showConnectingView]; [conn reconnect]; return;
        }
    }
    BOOL mismatch = stored != nil;
    UIAlertController *al = [UIAlertController alertControllerWithTitle:mismatch ? NSLocalizedString(@"Certificate Mismatch", nil) : NSLocalizedString(@"Unable to validate server certificate", nil) message:mismatch ? NSLocalizedString(@"The server presented a different certificate than the one stored for this server", nil) : NSLocalizedString(@"Mumble was unable to validate the certificate chain of the server.", nil) preferredStyle:UIAlertControllerStyleAlert];
    [al addAction:[UIAlertAction actionWithTitle:NSLocalizedString(@"Cancel", nil) style:UIAlertActionStyleCancel handler:^(UIAlertAction *a) { if (curCert()) [ws disconnectFromServer]; }]];
    [al addAction:[UIAlertAction actionWithTitle:NSLocalizedString(@"Ignore", nil) style:UIAlertActionStyleDefault handler:^(UIAlertAction *a) { if (!curCert()) return; conn.ignoreSSLVerification = YES; [conn reconnect]; [ws showConnectingView]; }]];
    [al addAction:[UIAlertAction actionWithTitle:mismatch ? NSLocalizedString(@"Trust New Certificate", nil) : NSLocalizedString(@"Trust Certificate", nil) style:UIAlertActionStyleDefault handler:^(UIAlertAction *a) {
        if (!curCert()) return;
        NSString *dig = MUCertificatePinnedDigest(cert), *h = [conn.hostname copy]; NSUInteger p = conn.port; conn.ignoreSSLVerification = YES; [ws showConnectingView];
        dispatch_async(dispatch_get_global_queue(QOS_CLASS_USER_INITIATED, 0), ^{ [MUDatabase storeDigest:dig forServerWithHostname:h port:p]; dispatch_async(dispatch_get_main_queue(), ^{ if (curCert()) [conn reconnect]; }); });
    }]];
    [al addAction:[UIAlertAction actionWithTitle:NSLocalizedString(@"Show Certificates", nil) style:UIAlertActionStyleDefault handler:^(UIAlertAction *a) {
        MUConnectionController *o = ws; if (!curCert() || !o) return;
        MUServerCertificateTrustViewController *tv = [[MUServerCertificateTrustViewController alloc] initWithCertificates:conn.peerCertificates];
        tv.delegate = o; o->_trustView = tv; [o->_presentation presentViewController:[[UINavigationController alloc] initWithRootViewController:tv] whileCurrent:curCert];
    }]];
    [self hideConnectingViewWithCompletion:^{ MUConnectionController *o = ws; if (o) [o->_presentation presentAlert:al whileCurrent:curCert]; }];
}
- (UIAlertController *)passwordAlertForReason:(MLRejectReason)reason attempt:(NSUInteger)attempt {
    BOOL srv = reason == MLRejectReasonWrongServerPassword;
    UIAlertController *al = [UIAlertController alertControllerWithTitle:srv ? (_password.length ? NSLocalizedString(@"Incorrect Password", nil) : NSLocalizedString(@"Password Required", nil)) : NSLocalizedString(@"Authentication Required", nil) message:srv ? [NSString stringWithFormat:NSLocalizedString(@"Enter the server password to connect to %@.", nil), _hostname] : NSLocalizedString(@"Enter the password for this user, or check your certificate.", nil) preferredStyle:UIAlertControllerStyleAlert];
    [al addTextFieldWithConfigurationHandler:^(UITextField *f) { f.secureTextEntry = YES; f.textContentType = UITextContentTypePassword; f.autocorrectionType = UITextAutocorrectionTypeNo; f.autocapitalizationType = UITextAutocapitalizationTypeNone; f.placeholder = NSLocalizedString(@"Password", nil); [f addTarget:self action:@selector(rejectionPasswordChanged:) forControlEvents:UIControlEventEditingChanged]; }];
    __weak MUConnectionController *ws = self; __weak UIAlertController *wa = al;
    [al addAction:[UIAlertAction actionWithTitle:NSLocalizedString(@"Cancel", nil) style:UIAlertActionStyleCancel handler:^(UIAlertAction *a) { MUConnectionController *c = ws; if (c && attempt == c->_connectionAttempt) { c->_savePasswordOnJoin = NO; [c disconnectFromServer]; } }]];
    for (int save = 0; save < 2; save++) {
        UIAlertAction *act = [UIAlertAction actionWithTitle:save ? NSLocalizedString(@"Save and Connect", nil) : NSLocalizedString(@"Connect Once", nil) style:UIAlertActionStyleDefault handler:^(UIAlertAction *a) {
            MUConnectionController *c = ws; NSString *pw = [wa.textFields.firstObject.text copy]; if (!c || attempt != c->_connectionAttempt || !pw.length) return;
            c->_password = pw; c->_savePasswordOnJoin = (BOOL)save; c->_rejectAlertCtrl = nil; [c establishConnection]; [c showConnectingView];
        }];
        act.enabled = NO; [al addAction:act];
    }
    return al;
}
- (void)rejectionPasswordChanged:(UITextField *)f { if (f == _rejectAlertCtrl.textFields.firstObject) for (UIAlertAction *a in _rejectAlertCtrl.actions) if (a.style != UIAlertActionStyleCancel) a.enabled = f.text.length > 0; }
- (void)connection:(MLConnection *)conn rejectedWithReason:(MLRejectReason)reason explanation:(NSString *)expl {
    if (conn != _connection) return;
    if (_joinedSession) { [self showTerminalErrorWithTitle:NSLocalizedString(@"Connection Rejected", nil) message:expl.length ? expl : NSLocalizedString(@"Authentication failed", nil)]; return; }
    NSUInteger attempt = _connectionAttempt; _savePasswordOnJoin = NO; NSString *title = NSLocalizedString(@"Connection Rejected", nil), *msg = nil; UIAlertController *al = nil; __weak MUConnectionController *ws = self;
    void (^cancelH)(UIAlertAction *) = ^(UIAlertAction *a) { MUConnectionController *o = ws; if (o && attempt == o->_connectionAttempt) [o disconnectFromServer]; };
    [self teardownConnection]; [self transitionToState:MUConnectionStateAwaitingCredentials];
    if (reason == MLRejectReasonWrongUserPassword || reason == MLRejectReasonWrongServerPassword) al = [self passwordAlertForReason:reason attempt:attempt];
    else if (reason == MLRejectReasonInvalidUsername || reason == MLRejectReasonUsernameInUse) {
        al = [UIAlertController alertControllerWithTitle:title message:reason == MLRejectReasonInvalidUsername ? NSLocalizedString(@"Invalid username", nil) : NSLocalizedString(@"Username already in use", nil) preferredStyle:UIAlertControllerStyleAlert];
        [al addTextFieldWithConfigurationHandler:^(UITextField *tf) { MUConnectionController *o = ws; tf.text = o ? o->_username : nil; }];
        [al addAction:[UIAlertAction actionWithTitle:NSLocalizedString(@"Cancel", nil) style:UIAlertActionStyleCancel handler:cancelH]];
        [al addAction:[UIAlertAction actionWithTitle:NSLocalizedString(@"Reconnect", nil) style:UIAlertActionStyleDefault handler:^(UIAlertAction *a) { MUConnectionController *o = ws; if (!o || attempt != o->_connectionAttempt) return; o->_username = [o->_rejectAlertCtrl.textFields.firstObject.text copy]; o->_rejectAlertCtrl = nil; [o establishConnection]; [o showConnectingView]; }]];
    } else {
        switch (reason) {
            case MLRejectReasonAuthenticatorFailure: msg = expl.length ? expl : NSLocalizedString(@"Authentication failed", nil); break;
            case MLRejectReasonWrongVersion: msg = NSLocalizedString(@"Client/server version mismatch", nil); break;
            case MLRejectReasonServerIsFull: msg = NSLocalizedString(@"Server is full", nil); break;
            case MLRejectReasonNoCertificate: msg = NSLocalizedString(@"A certificate is needed to connect to this server", nil); break;
            default: msg = NSLocalizedString(@"No reason", nil); break;
        }
        al = [UIAlertController alertControllerWithTitle:title message:msg preferredStyle:UIAlertControllerStyleAlert];
        [al addAction:[UIAlertAction actionWithTitle:NSLocalizedString(@"OK", nil) style:UIAlertActionStyleCancel handler:cancelH]];
    }
    _rejectAlertCtrl = al; [self hideConnectingViewWithCompletion:^{ [self presentConnectionAlert:al forAttempt:attempt]; }];
}
- (MLChannel *)channelForPath:(NSArray<NSString *> *)path fromRoot:(MLChannel *)root {
    if (!path.count || !root) return nil;
    MLChannel *cur = root;
    for (NSUInteger i = 0; i < path.count; ++i) {
        NSString *seg = path[i]; MLChannel *exact = nil, *ci = nil;
        for (MLChannel *ch in cur.channels) { if ([ch.channelName isEqualToString:seg]) { exact = ch; break; } if (!ci && [ch.channelName caseInsensitiveCompare:seg] == NSOrderedSame) ci = ch; }
        MLChannel *m = exact ?: ci;
        if (!m) { if (i == 0 && [root.channelName caseInsensitiveCompare:seg] == NSOrderedSame) continue; return nil; }
        cur = m;
    }
    return cur;
}
- (void)serverModel:(MLServerModel *)model joinedServerAsUser:(MLUser *)user {
    if (model != _serverModel || _joinedSession || _connection.isRestoringSession) return;
    _joinedSession = YES; _connection.automaticReconnectEnabled = YES; [self transitionToState:MUConnectionStateConnected];
    NSArray<NSString *> *cp = _targetChannelPath; _targetChannelPath = nil;
    if (cp.count) { MLChannel *t = [self channelForPath:cp fromRoot:model.rootChannel]; if (t && t != user.channel) [model joinChannel:t]; }
    BOOL save = _savePasswordOnJoin; NSInteger key = _favouritePrimaryKey; NSUInteger port = _port;
    NSString *h = [_hostname copy], *pw = [_password copy], *dn = [_displayName copy], *un = [user.userName copy];
    _activeServerName = dn.length ? [dn copy] : [h copy]; MLChannel *initCh = user.channel ?: model.rootChannel;
    _lastLAChannel = initCh.channelName.length ? [initCh.channelName copy] : @"Root"; _lastLASpeaker = nil;
    _lastLAMuted = user.isSelfMuted || user.isMuted || user.isSuppressed; _lastLADeafened = user.isSelfDeafened || user.isDeafened;
    _lastLAReconnecting = NO; _lastLAParticipants = (NSInteger)MAX((NSUInteger)1, initCh.users.count);
    [MUCallActivityController.shared startWithServerName:_activeServerName ?: @"Mumble" userName:un ?: @"Mumble" channelName:_lastLAChannel muted:_lastLAMuted deafened:_lastLADeafened participantCount:_lastLAParticipants];
    _savePasswordOnJoin = NO; _password = nil; _username = nil; _hostname = nil; _displayName = nil;
    dispatch_async(dispatch_get_global_queue(QOS_CLASS_UTILITY, 0), ^{
        if (save && pw.length) {
            if (key >= 0) [MUDatabase storePassword:pw forFavouriteWithPrimaryKey:key];
            else [MUDatabase storeFavourite:[[MUFavouriteServer alloc] initWithDisplayName:(dn.length ? dn : h) hostName:h port:port userName:un password:pw]];
        }
        [MUDatabase storeUsername:un forServerWithHostname:h port:port]; [MUDatabase recordRecentServerWithHostname:h port:port displayName:dn username:un];
    });
    NSUInteger attempt = _connectionAttempt; MLConnection *c = _connection; MUServerRootViewController *root = _serverRoot; __weak MUConnectionController *ws = self;
    [self hideConnectingViewWithCompletion:^{
        MUConnectionController *o = ws; if (!o || attempt != o->_connectionAttempt || o->_connection != c || !o.hasActiveSession) return;
        root.modalPresentationStyle = UIModalPresentationFullScreen;
        [o->_presentation presentViewController:root whileCurrent:^BOOL{ MUConnectionController *cur = ws; return cur && attempt == cur->_connectionAttempt && cur->_connection == c && cur.hasActiveSession; }];
        o->_parentViewController = nil;
    }];
}
- (void)serverModel:(MLServerModel *)m userTalkStateChanged:(MLUser *)u { if (m == _serverModel && (u.channel == _serverModel.connectedUser.channel || u == _serverModel.connectedUser)) [self scheduleCallLiveActivityUpdate]; }
- (void)serverModel:(MLServerModel *)m userMoved:(MLUser *)u toChannel:(MLChannel *)ch fromChannel:(MLChannel *)p byUser:(MLUser *)mv { MLChannel *cur = _serverModel.connectedUser.channel; if (m == _serverModel && (u == _serverModel.connectedUser || ch == cur || p == cur)) [self updateCallLiveActivity]; }
- (void)serverModel:(MLServerModel *)m userJoined:(MLUser *)u { if (m == _serverModel && u.channel == _serverModel.connectedUser.channel) [self updateCallLiveActivity]; }
- (void)serverModel:(MLServerModel *)m userLeft:(MLUser *)u { if (m == _serverModel) [self updateCallLiveActivity]; }
- (void)serverModel:(MLServerModel *)m userSelfMuteDeafenStateChanged:(MLUser *)u { if (m == _serverModel && u == _serverModel.connectedUser) [self updateCallLiveActivity]; }
- (void)serverModel:(MLServerModel *)m userMuteStateChanged:(MLUser *)u { if (m == _serverModel && u == _serverModel.connectedUser) [self updateCallLiveActivity]; }
- (void)serverModel:(MLServerModel *)m channelRenamed:(MLChannel *)ch { if (m == _serverModel && ch == _serverModel.connectedUser.channel) [self updateCallLiveActivity]; }
- (void)serverModel:(MLServerModel *)m channelRemoved:(MLChannel *)ch { if (m == _serverModel) [self updateCallLiveActivity]; }
- (void)serverModel:(MLServerModel *)m userRenamed:(MLUser *)u { if (m == _serverModel && (u == _serverModel.connectedUser || u.channel == _serverModel.connectedUser.channel)) [self updateCallLiveActivity]; }
- (void)serverCertificateTrustViewControllerDidDismiss:(MUServerCertificateTrustViewController *)tv {
    if (!_connection || _state != MUConnectionStateAwaitingCertificate || tv != _trustView) return;
    _trustView = nil;
    if (_connection.peerCertificates.count) [self connection:_connection trustFailureInCertificateChain:_connection.peerCertificates]; else { [self showConnectingView]; [_connection reconnect]; }
}
@end
