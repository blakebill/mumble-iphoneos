#import <Network/Network.h>
#import <Security/Security.h>
#import <TargetConditionals.h>
#if TARGET_OS_IPHONE
#import <UIKit/UIKit.h>
#endif
#import "MLInternal.h"
#include "MLVoiceCrypt.h"
#include "MLTransportTiming.h"
#include "MLHappyEyeballs.h"
#include <mumble/Connection.hpp>
#include <mumble/Lib.hpp>
#include <mumble/PacketDataStream.hpp>
#include <openssl/evp.h>
#include <openssl/err.h>
#include <openssl/ssl.h>
#include <netdb.h>
#include <cmath>
#include <deque>
#include <mutex>
#include <unordered_map>
using namespace mumble;
using MLClock = std::chrono::steady_clock;
static std::atomic_bool sNetInBackground{false};
static void MLEnsureNetPowerObservers(void) {
#if TARGET_OS_IPHONE
    static dispatch_once_t o;
    dispatch_once(&o, ^{
        NSNotificationCenter *nc = NSNotificationCenter.defaultCenter;
        [nc addObserverForName:UIApplicationDidEnterBackgroundNotification object:nil queue:nil usingBlock:^(NSNotification *n) { (void)n; sNetInBackground.store(true, std::memory_order_relaxed); }];
        [nc addObserverForName:UIApplicationWillEnterForegroundNotification object:nil queue:nil usingBlock:^(NSNotification *n) { (void)n; sNetInBackground.store(false, std::memory_order_relaxed); }];
    });
#endif
}
#define MLDelegate(sel, ...) do { id<MLConnectionDelegate> _d = self.delegate; if ([_d respondsToSelector:@selector(sel)]) [_d __VA_ARGS__]; } while (0)
struct MLVoiceFrame { Buf data; uint64_t sequence; bool terminator; };
struct MLVoiceActivity { MLTalkState state = MLTalkStatePassive; bool hasAudio = false, terminator = false; };
struct MLNetworkState {
    std::atomic_bool halt{false}, probeUDP{false}; std::mutex mutex;
    int socket = -1, wakeReader = -1, wakeWriter = -1; std::deque<Buf> outgoing; std::deque<MLVoiceFrame> voice;
    std::unordered_map<NSUInteger, MLVoiceActivity> pendingVoiceActivity; bool voiceActivityScheduled = false;
    NSUInteger port = 0; NSData *__strong expectedCertificate = nil;
    MLNetworkState() {
        int p[2]; if (socketpair(AF_UNIX, SOCK_STREAM, 0, p) == 0) {
            wakeReader = p[0]; wakeWriter = p[1];
            for (int fd : p) { fcntl(fd, F_SETFL, fcntl(fd, F_GETFL, 0) | O_NONBLOCK); int one = 1; setsockopt(fd, SOL_SOCKET, SO_NOSIGPIPE, &one, sizeof(one)); }
        }
    }
    ~MLNetworkState() { if (wakeReader >= 0) close(wakeReader); if (wakeWriter >= 0) close(wakeWriter); }
    void wake() { if (wakeWriter >= 0) { char b = 0; send(wakeWriter, &b, 1, 0); } }
    void drainWake() { char b[256]; while (recv(wakeReader, b, sizeof(b), 0) > 0) {} }
    void cancel() { halt = true; std::lock_guard g(mutex); if (socket >= 0) shutdown(socket, SHUT_RDWR); wake(); }
};
struct MLDNSLookupState { std::mutex mutex; bool done = false; std::vector<MLResolvedAddress> addresses; };
static Version MLBundleClientVersion(void) {
    NSString *s = [NSBundle.mainBundle objectForInfoDictionaryKey:@"CFBundleShortVersionString"];
    NSArray<NSString *> *p = [s isKindOfClass:NSString.class] ? [s componentsSeparatedByString:@"."] : nil;
    if (p.count >= 2 && p[0].integerValue > 0)
        return Version((uint16_t)p[0].integerValue, (uint16_t)p[1].integerValue, p.count >= 3 ? (uint16_t)p[2].integerValue : 0);
    return Version(1, 5, 3);
}
static NSError *MLNetworkError(NSString *t, NSInteger c) { return [NSError errorWithDomain:@"Mumble.LibMumble" code:c userInfo:@{NSLocalizedDescriptionKey: t ?: @"Connection failed"}]; }
static std::vector<MLResolvedAddress> MLResolveAddresses(NSString *hostname, NSUInteger port, const std::shared_ptr<MLNetworkState> &state, int timeoutMs = 8000) {
    NSString *clean = MLNormalizeHostString(hostname); if (!clean.length || state->halt) return {};
    std::string host = clean.UTF8String ?: "", svc = std::to_string(port); if (host.empty()) return {};
    auto lookup = std::make_shared<MLDNSLookupState>(); std::weak_ptr<MLNetworkState> ws = state;
    dispatch_async(dispatch_get_global_queue(QOS_CLASS_USER_INITIATED, 0), ^{
        addrinfo hints{}; hints.ai_socktype = SOCK_STREAM; hints.ai_family = AF_UNSPEC; addrinfo *addrs = nullptr; std::vector<MLResolvedAddress> res;
        if (getaddrinfo(host.c_str(), svc.c_str(), &hints, &addrs) == 0 && addrs) {
            for (auto *a = addrs; a; a = a->ai_next)
                if ((a->ai_family == AF_INET || a->ai_family == AF_INET6) && a->ai_addr && a->ai_addrlen <= sizeof(sockaddr_storage)) {
                    MLResolvedAddress it; memcpy(&it.addr, a->ai_addr, a->ai_addrlen); it.length = (socklen_t)a->ai_addrlen; it.family = a->ai_family; res.push_back(it);
                }
            freeaddrinfo(addrs);
        }
        { std::lock_guard g(lookup->mutex); lookup->addresses = std::move(res); lookup->done = true; }
        if (auto o = ws.lock()) o->wake();
    });
    const auto deadline = MLClock::now() + std::chrono::milliseconds(timeoutMs);
    while (!state->halt) {
        { std::lock_guard g(lookup->mutex); if (lookup->done) return std::move(lookup->addresses); }
        auto now = MLClock::now(); if (now >= deadline) break;
        int rem = (int)std::max<int64_t>(1, std::chrono::duration_cast<std::chrono::milliseconds>(deadline - now).count());
        if (state->wakeReader >= 0) { pollfd t{state->wakeReader, POLLIN, 0}; int r = poll(&t, 1, rem); if (r > 0 && (t.revents & POLLIN)) state->drainWake(); else if (r < 0 && errno != EINTR) break; }
        else poll(nullptr, 0, std::min(rem, 20));
    }
    return {};
}
static int MLConnect(NSString *hostname, NSUInteger port, const std::shared_ptr<MLNetworkState> &state, sockaddr_storage &remote, socklen_t &length) {
    auto addrs = MLResolveAddresses(hostname, port, state); if (addrs.empty() || state->halt) return -1;
    int fd = MLConnectHappyEyeballs(addrs, state->wakeReader, state->halt, remote, length); if (fd < 0) return -1;
    std::lock_guard g(state->mutex); if (state->halt) { close(fd); return -1; } state->socket = fd; return fd;
}
static bool MLSetIdentity(Connection &conn, NSArray *identities) {
    if (!identities.count) return true; Cert::Chain chain; NSData *priv = nil;
    for (id item in identities) {
        SecCertificateRef cert = nullptr; CFTypeID tid = CFGetTypeID((__bridge CFTypeRef)item);
        if (tid == SecIdentityGetTypeID()) {
            SecIdentityRef ident = (__bridge SecIdentityRef)item; SecKeyRef k = nullptr; SecIdentityCopyCertificate(ident, &cert);
            if (SecIdentityCopyPrivateKey(ident, &k) == errSecSuccess) { priv = CFBridgingRelease(SecKeyCopyExternalRepresentation(k, nullptr)); CFRelease(k); }
        } else if (tid == SecCertificateGetTypeID()) cert = (SecCertificateRef)CFRetain((__bridge CFTypeRef)item);
        if (cert) { NSData *d = CFBridgingRelease(SecCertificateCopyData(cert)); chain.emplace_back(MLBytes(d)); CFRelease(cert); }
    }
    if (chain.empty() || !priv.length) return false; Key key(MLCreatePrivateKeyFromData(priv)); return key && conn.setCert(chain, key);
}
@implementation MLConnection {
    std::shared_ptr<MLNetworkState> _state; dispatch_queue_t _worker; NSString *_hostname; NSUInteger _port;
    std::atomic_bool _forceTCP; BOOL _connected, _peerCertificateChainTrusted, _automaticReconnectEnabled, _restoringSession, _hasJoinedSession;
    NSString *_authenticationUsername, *_authenticationPassword; NSArray *_authenticationTokens; NSNumber *_resumeChannel;
    BOOL _resumeMuted, _resumeDeafened, _desiredMuted, _desiredDeafened, _hasDesiredMuteState, _hasPathSignature, _networkUnavailable;
    NSUInteger _reconnectAttempt, _reconnectGeneration, _pathSignature; NSTimeInterval _reconnectStarted;
    NSTimer *_reconnectTimer; nw_path_monitor_t _pathMonitor; NSArray<MLCertificate *> *_peerCertificates;
    NSData *_acceptedCertificate, *_sessionCertificate; NSString *_serverVersion, *_serverRelease, *_serverOSName, *_serverOSVersion;
    std::atomic<uint32_t> _tcpPackets, _udpPackets; std::atomic<float> _tcpPingAverage, _tcpPingVariance, _udpPingAverage, _udpPingVariance; std::atomic<bool> _udpActive;
}
- (instancetype)init { if ((self = [super init])) { _worker = dispatch_queue_create("com.rubycore.mumble.libmumble.transport", DISPATCH_QUEUE_SERIAL); lib::init(); } return self; }
- (void)dealloc {
    if (NSTimer *t = _reconnectTimer) { if (NSThread.isMainThread) [t invalidate]; else dispatch_async(dispatch_get_main_queue(), ^{ [t invalidate]; }); }
    if (_pathMonitor) nw_path_monitor_cancel(_pathMonitor); if (_state) _state->cancel(); lib::deinit();
}
- (NSString *)hostname { return _hostname; } - (NSUInteger)port { return _port; } - (BOOL)connected { return _connected; }
- (NSArray *)peerCertificates { return _peerCertificates; } - (BOOL)peerCertificateChainTrusted { return _peerCertificateChainTrusted; }
- (NSString *)serverVersion { return _serverVersion; } - (NSString *)serverRelease { return _serverRelease; } - (NSString *)serverOSName { return _serverOSName; } - (NSString *)serverOSVersion { return _serverOSVersion; }
- (uint32_t)tcpPackets { return _tcpPackets.load(std::memory_order_relaxed); } - (uint32_t)udpPackets { return _udpPackets.load(std::memory_order_relaxed); }
- (float)tcpPingAverage { return _tcpPingAverage.load(std::memory_order_relaxed); } - (float)tcpPingVariance { return _tcpPingVariance.load(std::memory_order_relaxed); }
- (float)udpPingAverage { return _udpPingAverage.load(std::memory_order_relaxed); } - (float)udpPingVariance { return _udpPingVariance.load(std::memory_order_relaxed); }
- (BOOL)udpActive { return _udpActive.load(std::memory_order_relaxed); } - (BOOL)forceTCP { return _forceTCP.load(); }
- (BOOL)automaticReconnectEnabled { return _automaticReconnectEnabled; } - (BOOL)isRestoringSession { return _restoringSession; }
- (std::shared_ptr<MLNetworkState>)networkState { @synchronized(self) { return _state; } }
- (void)deliver:(const std::shared_ptr<MLNetworkState> &)state block:(void (^)(void))block { auto o = state; dispatch_async(dispatch_get_main_queue(), ^{ if ([self networkState] == o && !o->halt) block(); }); }
- (void)setForceTCP:(BOOL)forceTCP { if (_forceTCP.exchange(forceTCP) && !forceTCP) { if (auto s = [self networkState]; s && !s->halt) { s->probeUDP = true; s->wake(); } } }
- (void)setAutomaticReconnectEnabled:(BOOL)enabled {
    NSAssert(NSThread.isMainThread, @"Reconnect state belongs to the main thread"); _automaticReconnectEnabled = enabled;
    if (!enabled) { ++_reconnectGeneration; [_reconnectTimer invalidate]; _reconnectTimer = nil; if (_pathMonitor) { nw_path_monitor_cancel(_pathMonitor); _pathMonitor = nil; } _hasPathSignature = NO; return; }
    [self startPathMonitoring];
}
- (void)startPathMonitoring {
    if (_pathMonitor) return;
    _pathMonitor = nw_path_monitor_create(); __weak MLConnection *weakSelf = self; nw_path_monitor_set_queue(_pathMonitor, dispatch_get_main_queue());
    nw_path_monitor_set_update_handler(_pathMonitor, ^(nw_path_t path) {
        MLConnection *o = weakSelf; if (!o || !o->_automaticReconnectEnabled) return;
        NSUInteger sig = nw_path_get_status(path) == nw_path_status_satisfied ? 1 : 0; o->_networkUnavailable = sig == 0;
        if (nw_path_uses_interface_type(path, nw_interface_type_wifi)) sig |= 2;
        if (nw_path_uses_interface_type(path, nw_interface_type_cellular)) sig |= 4;
        if (nw_path_uses_interface_type(path, nw_interface_type_wired)) sig |= 8;
        [o networkPathDidChangeSignature:sig available:!o->_networkUnavailable];
    }); nw_path_monitor_start(_pathMonitor);
}
- (void)networkPathDidChangeSignature:(NSUInteger)sig available:(BOOL)avail {
    if (!_automaticReconnectEnabled) return;
    BOOL changed = _hasPathSignature && sig != _pathSignature; _pathSignature = sig; _hasPathSignature = YES; _networkUnavailable = !avail;
    if (_hasJoinedSession && (changed || !avail)) { if (_restoringSession) { if (avail) [self scheduleReconnectAfter:.15]; } else [self beginAutomaticReconnect]; }
}
- (void)disconnectTransport {
    if (auto s = [self networkState]) s->cancel(); _connected = NO;
    _tcpPackets.store(0, std::memory_order_relaxed); _udpPackets.store(0, std::memory_order_relaxed); _tcpPingAverage.store(0.f, std::memory_order_relaxed);
    _tcpPingVariance.store(0.f, std::memory_order_relaxed); _udpPingAverage.store(0.f, std::memory_order_relaxed); _udpPingVariance.store(0.f, std::memory_order_relaxed);
    _udpActive.store(false, std::memory_order_relaxed); [[MLAudio sharedAudio] setMainConnectionForAudio:nil];
}
- (void)clearSessionState { self.automaticReconnectEnabled = NO; _restoringSession = NO; _hasJoinedSession = NO; _authenticationUsername = nil; _authenticationPassword = nil; _authenticationTokens = nil; }
- (void)disconnect { [self clearSessionState]; _hasDesiredMuteState = NO; _resumeChannel = nil; _sessionCertificate = nil; [self disconnectTransport]; }
- (void)beginAutomaticReconnect {
    if (!_automaticReconnectEnabled || !_hasJoinedSession || _restoringSession) return;
    MLUser *u = self.model.connectedUser; _resumeChannel = u.channel ? @(u.channel.channelId) : nil;
    _resumeMuted = _hasDesiredMuteState ? _desiredMuted : u.isSelfMuted; _resumeDeafened = _hasDesiredMuteState ? _desiredDeafened : u.isSelfDeafened;
    _restoringSession = YES; _reconnectAttempt = 0; _reconnectStarted = NSProcessInfo.processInfo.systemUptime;
    [MLAudio.sharedAudio setForceTransmit:NO]; [MLAudio.sharedAudio setLocalMuted:YES deafened:YES]; [self disconnectTransport]; [self scheduleReconnectAfter:.5];
}
- (void)scheduleReconnectAfter:(NSTimeInterval)delay {
    if (!_automaticReconnectEnabled || !_restoringSession) return;
    [_reconnectTimer invalidate]; NSUInteger gen = ++_reconnectGeneration;
    MLDelegate(connection:willReconnectAfterDelay:attempt:, connection:self willReconnectAfterDelay:delay attempt:_reconnectAttempt + 1);
    __weak MLConnection *weakSelf = self;
    _reconnectTimer = [NSTimer timerWithTimeInterval:delay repeats:NO block:^(NSTimer *timer) {
        (void)timer; MLConnection *o = weakSelf; if (!o || gen != o->_reconnectGeneration || !o->_automaticReconnectEnabled) return;
        o->_reconnectTimer = nil;
        if (o->_reconnectAttempt >= 6 || NSProcessInfo.processInfo.systemUptime - o->_reconnectStarted > 180) { [o finishReconnectWithError:MLNetworkError(NSLocalizedString(@"The server could not be reached", nil), (NSInteger)Code::Reach)]; return; }
        if (o->_networkUnavailable) { [o scheduleReconnectAfter:15]; return; }
        ++o->_reconnectAttempt; [o openTransportToHost:o->_hostname port:o->_port];
    }]; _reconnectTimer.tolerance = MIN(.25, delay * .1); [NSRunLoop.mainRunLoop addTimer:_reconnectTimer forMode:NSRunLoopCommonModes];
}
- (void)finishReconnectWithError:(NSError *)error { [self clearSessionState]; [self disconnectTransport]; MLDelegate(connection:closedWithError:, connection:self closedWithError:error); }
- (void)transportFailed:(NSError *)error opened:(BOOL)opened retryable:(BOOL)retryable {
    _connected = NO;
    if (retryable && _automaticReconnectEnabled && _hasJoinedSession) { if (!_restoringSession) [self beginAutomaticReconnect]; else [self scheduleReconnectAfter:MIN(15, pow(2.0, MIN(_reconnectAttempt, 4ul)))]; return; }
    if (_restoringSession) { [self finishReconnectWithError:error]; return; }
    if (opened) MLDelegate(connection:closedWithError:, connection:self closedWithError:error); else MLDelegate(connection:unableToConnectWithError:, connection:self unableToConnectWithError:error);
}
- (void)rememberSelfMuted:(BOOL)muted deafened:(BOOL)deafened { _hasDesiredMuteState = YES; _desiredMuted = muted || deafened; _desiredDeafened = deafened; if (_restoringSession) { _resumeMuted = _desiredMuted; _resumeDeafened = _desiredDeafened; } }
- (void)restoreSessionForUser:(MLUser *)user {
    if (!_restoringSession) { _hasJoinedSession = YES; _sessionCertificate = [_peerCertificates.firstObject.certificate copy]; [self rememberSelfMuted:user.isSelfMuted deafened:user.isSelfDeafened]; return; }
    user.selfMuted = _resumeMuted || _resumeDeafened; user.selfDeafened = _resumeDeafened;
    MumbleTCP::UserState st; st.set_session((uint32_t)user.session); st.set_self_mute(user.isSelfMuted); st.set_self_deaf(user.isSelfDeafened);
    if (_resumeChannel && [self.model channelWithId:_resumeChannel.unsignedIntegerValue]) st.set_channel_id(_resumeChannel.unsignedIntValue);
    [self sendProto:st];
}
- (void)didRestoreSession {
    if (!_restoringSession) return;
    _restoringSession = NO; _reconnectAttempt = 0; _hasJoinedSession = YES; [_reconnectTimer invalidate]; _reconnectTimer = nil; ++_reconnectGeneration;
    MLDelegate(connectionDidRestoreSession:, connectionDidRestoreSession:self);
}
- (void)queueReceivedVoice:(NSData *)data session:(NSUInteger)session sequence:(uint64_t)sequence talkState:(MLTalkState)talk terminator:(BOOL)terminator state:(const std::shared_ptr<MLNetworkState> &)state {
    if (state->halt || [self networkState] != state) return;
    [[MLAudio sharedAudio] receiveOpus:data session:session sequence:sequence terminator:terminator fromConnection:self];
    { std::lock_guard g(state->mutex);
      if (state->pendingVoiceActivity.size() >= 1024 && !state->pendingVoiceActivity.contains(session)) return;
      auto &a = state->pendingVoiceActivity[session]; a.state = talk; a.hasAudio = a.hasAudio || data.length > 0; a.terminator = terminator;
      if (state->voiceActivityScheduled) return; state->voiceActivityScheduled = true; }
    MLEnsureNetPowerObservers();
    auto owned = state;
    int64_t delayMs = sNetInBackground.load(std::memory_order_relaxed) ? 250 : 50;
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, delayMs * NSEC_PER_MSEC), dispatch_get_main_queue(), ^{
        std::unordered_map<NSUInteger, MLVoiceActivity> act;
        { std::lock_guard g(owned->mutex); act.swap(owned->pendingVoiceActivity); owned->voiceActivityScheduled = false; }
        if ([self networkState] != owned || owned->halt) return;
        for (const auto &[s, f] : act) [self.model receivedVoiceForSession:s talkState:f.state hasAudio:f.hasAudio terminator:f.terminator];
    });
}
- (void)connectToHost:(NSString *)hostname port:(NSUInteger)port { [self disconnect]; [self openTransportToHost:hostname port:port]; }
- (void)openTransportToHost:(NSString *)hostname port:(NSUInteger)port {
    [self disconnectTransport]; NSString *host = MLNormalizeHostString(hostname);
    if (![_hostname isEqual:host] || _port != port) _acceptedCertificate = nil;
    _hostname = [host copy]; _port = port; _peerCertificates = @[]; _peerCertificateChainTrusted = NO; [self.model reset];
    if (!host.length || !port || port > UINT16_MAX) { MLDelegate(connection:unableToConnectWithError:, connection:self unableToConnectWithError:MLNetworkError(NSLocalizedString(@"Invalid server address or port", nil), (NSInteger)Code::Invalid)); return; }
    auto state = std::make_shared<MLNetworkState>(); state->port = port; state->expectedCertificate = _restoringSession ? [_sessionCertificate copy] : nil;
    @synchronized(self) { _state = state; }
    NSArray *ident = [self.certificateChain copy]; NSData *acc = [_acceptedCertificate copy];
    dispatch_async(_worker, ^{ @autoreleasepool { [self run:state hostname:host identity:ident accepted:acc]; } });
}
- (void)reconnect { [self connectToHost:_hostname port:_port]; } - (void)setIgnoreSSLVerification:(BOOL)ignore { _acceptedCertificate = ignore ? [[_peerCertificates.firstObject certificate] copy] : nil; }
- (void)sendProto:(const google::protobuf::Message &)message { tcp::Pack pkt(message); auto s = [self networkState]; if (!s || s->halt) return; std::lock_guard g(s->mutex); s->outgoing.emplace_back(pkt.buf().begin(), pkt.buf().end()); s->wake(); }
- (void)transportOpened { _connected = YES; if (_restoringSession) [self authenticateWithUsername:_authenticationUsername password:_authenticationPassword accessTokens:_authenticationTokens]; else MLDelegate(connectionOpened:, connectionOpened:self); }
- (void)handleRejectedReason:(MLRejectReason)reason explanation:(NSString *)explanation {
    if (_restoringSession) { [self finishReconnectWithError:MLNetworkError(explanation.length ? explanation : NSLocalizedString(@"Connection Rejected", nil), (NSInteger)reason)]; return; }
    MLDelegate(connection:rejectedWithReason:explanation:, connection:self rejectedWithReason:reason explanation:explanation);
}
- (void)handleUntrustedCertificates:(NSArray *)peer {
    if (_restoringSession) { [self finishReconnectWithError:MLNetworkError(NSLocalizedString(@"Unable to validate server certificate", nil), (NSInteger)Code::Invalid)]; return; }
    MLDelegate(connection:trustFailureInCertificateChain:, connection:self trustFailureInCertificateChain:peer);
}
- (void)authenticateWithUsername:(NSString *)u password:(NSString *)p accessTokens:(NSArray *)tokens {
    _authenticationUsername = [u copy]; _authenticationPassword = [p copy]; _authenticationTokens = [tokens copy];
    MumbleTCP::Authenticate m; m.set_username(MLUTF8(u)); m.set_password(MLUTF8(p)); m.set_opus(true); for (NSString *t in tokens) m.add_tokens(MLUTF8(t)); [self sendProto:m];
}
- (void)updateAccessTokens:(NSArray *)tokens { _authenticationTokens = [tokens copy]; MumbleTCP::Authenticate m; for (NSString *t in tokens) m.add_tokens(MLUTF8(t)); [self sendProto:m]; }
- (void)sendOpus:(NSData *)data sequence:(uint64_t)seq terminator:(BOOL)term {
    auto s = [self networkState]; if (!s || s->halt) return; auto b = MLBytes(data); std::lock_guard g(s->mutex);
    if (s->voice.size() >= 50) s->voice.pop_front(); s->voice.push_back({Buf(b.begin(), b.end()), seq, (bool)term}); s->wake();
}
- (void)run:(std::shared_ptr<MLNetworkState>)state hostname:(NSString *)hostname identity:(NSArray *)identity accepted:(NSData *)accepted {
    if (state->halt) return;
    sockaddr_storage remote{}; socklen_t remoteLength = 0; int fd = MLConnect(hostname, state->port, state, remote, remoteLength);
    if (fd < 0) { [self deliver:state block:^{ [self transportFailed:MLNetworkError(NSLocalizedString(@"The server could not be reached", nil), (NSInteger)Code::Reach) opened:NO retryable:YES]; }]; return; }
    auto conn = std::make_unique<Connection>(fd, false); auto cleanup = [&]() { std::lock_guard g(state->mutex); state->socket = -1; conn.reset(); };
    if (!*conn || !MLSetIdentity(*conn, identity) || !conn->setServerName(MLUTF8(hostname))) { cleanup(); [self deliver:state block:^{ [self transportFailed:MLNetworkError(NSLocalizedString(@"Unable to load the client identity or initialize TLS", nil), (NSInteger)Code::Init) opened:NO retryable:NO]; }]; return; }
    bool modernVoice = false, synchronized = false, rejected = false; uint32_t ownSession = UINT32_MAX, cryptResyncs = 0; int lastLoss = -1, udp = -1;
    MLPingStats tcpPing, udpPing; MLPacketLossEstimator lossEst; MLVoiceCrypt crypt; Code failure = Code::Success;
    std::unordered_map<NSUInteger, std::array<float, 4>> sentPos;
    MLClock::time_point lastUDP{}, lastPacket = MLClock::now(), lastPing = MLClock::now(), lastResync{}, lastVoice{};
    auto nowUs = []() -> uint64_t { return (uint64_t)std::chrono::duration_cast<std::chrono::microseconds>(MLClock::now().time_since_epoch()).count(); };
    auto udpOK = [&]() { return udp >= 0 && crypt.valid && !self.forceTCP && lastUDP != MLClock::time_point{} && (MLClock::now() - lastUDP < std::chrono::seconds(20)); };
    auto publishStats = [&]() {
        if ([self networkState] != state || state->halt) return; bool active = udpOK();
        self->_tcpPackets.store(tcpPing.totalPackets, std::memory_order_relaxed); self->_udpPackets.store(udpPing.totalPackets, std::memory_order_relaxed);
        self->_tcpPingAverage.store(tcpPing.avgMs, std::memory_order_relaxed); self->_tcpPingVariance.store(tcpPing.varMs2, std::memory_order_relaxed);
        self->_udpPingAverage.store(udpPing.avgMs, std::memory_order_relaxed); self->_udpPingVariance.store(udpPing.varMs2, std::memory_order_relaxed);
        self->_udpActive.store(active, std::memory_order_relaxed);
        if (int lp = active ? lossEst.packetLossPercent() : 0; lp != lastLoss) { lastLoss = lp; [self deliver:state block:^{ [[MLAudio sharedAudio] setNetworkPacketLossPercent:lp]; }]; }
    };
    auto write = [&](const google::protobuf::Message &msg) { return conn->write(tcp::Pack(msg).buf(), true, [&]() { return state->halt.load(); }); };
    auto receiveVoice = [&](BufView pkt) {
        if (pkt.empty()) return;
        NSData *opus = nil; NSUInteger ses = 0; uint64_t seq = 0; BOOL end = NO, hasPos = NO; uint32_t ctx = 0; float px = 0.f, py = 0.f, pz = 0.f;
        if (modernVoice) {
            udp::NetHeader h; h.type = std::to_integer<uint8_t>(pkt[0]); udp::Pack wire(h, (uint32_t)pkt.size() - 1); std::copy(pkt.begin() + 1, pkt.end(), wire.data().begin());
            if (udp::Message::type(wire) == udp::Message::Type::Ping) { lastUDP = MLClock::now(); udp::Message::Ping rp; if (wire(rp)) { auto ns = std::chrono::duration_cast<std::chrono::nanoseconds>(mumble::Message::Clock::now() - rp.timestamp).count(); if (ns >= 0) udpPing.recordSampleMs((double)ns / 1.0e6); } publishStats(); return; }
            udp::Message::Audio a; if (!wire(a) || a.direction != udp::Message::Audio::ServerToClient || !a.senderSession || a.opusData.size() > 8192) return;
            opus = MLData(a.opusData); ses = *a.senderSession; seq = a.frameNumber; end = a.isTerminator; ctx = a.context;
            if (a.positionalData.size() >= 3 && std::isfinite(a.positionalData[0]) && std::isfinite(a.positionalData[1]) && std::isfinite(a.positionalData[2])) { hasPos = YES; px = a.positionalData[0]; py = a.positionalData[1]; pz = a.positionalData[2]; }
        } else {
            uint8_t t = std::to_integer<uint8_t>(pkt[0]) >> 5;
            if (t == 1) { lastUDP = MLClock::now(); if (pkt.size() > 1) { PacketDataStream ps(pkt.subspan(1)); uint64_t e = 0; ps >> e; uint64_t c = nowUs(); if (ps && c >= e) udpPing.recordSampleMs((double)(c - e) / 1000.0); } publishStats(); return; }
            if (t != 4 || pkt.size() < 2) return;
            PacketDataStream st(pkt.subspan(1)); uint64_t s64 = 0, sz = 0; st >> s64 >> seq >> sz; end = (sz & (1 << 13)) != 0; sz &= 0x1fff;
            if (!st || sz > st.seek().size() || s64 > UINT32_MAX) return;
            opus = MLData(st.seek().first((size_t)sz)); ses = (NSUInteger)s64; ctx = std::to_integer<uint8_t>(pkt[0]) & 31;
            if (auto rem = st.seek().subspan((size_t)sz); rem.size() >= 12) { PacketDataStream ps(rem); ps >> px >> py >> pz; hasPos = ps && std::isfinite(px) && std::isfinite(py) && std::isfinite(pz); }
        }
        if (opus.length) {
            lastVoice = MLClock::now();
            std::array<float, 4> curPos = {hasPos ? 1.f : 0.f, hasPos ? px : 0.f, hasPos ? py : 0.f, hasPos ? pz : 0.f};
            auto itPos = sentPos.find(ses);
            if (hasPos ? (itPos == sentPos.end() || itPos->second != curPos) : (itPos != sentPos.end() && itPos->second[0] != 0.f)) {
                if (hasPos) sentPos[ses] = curPos; else sentPos.erase(itPos);
                [[MLAudio sharedAudio] setUserPositionX:curPos[1] y:curPos[2] z:curPos[3] active:hasPos session:ses connection:self];
            }
        }
        [self queueReceivedVoice:opus session:ses sequence:seq talkState:ctx == 1 ? MLTalkStateShouting : ctx == 2 ? MLTalkStateWhispering : MLTalkStateTalking terminator:end state:state];
    };
    Connection::Feedback fb; fb.timeout = [] { return 1000; }; fb.timeouts = [] { return 10; }; fb.opened = [] {}; fb.closed = [&] { failure = Code::Disconnect; }; fb.failed = [&](Code c) { failure = c; };
    fb.pack = [&](tcp::Pack &packet) {
        lastPacket = MLClock::now();
        MLConnection *connSelf = self;
        auto ownedState = state;
        uint16_t type = Endian::toHost(packet.header().type);
        auto raw = packet.data();
        switch (static_cast<tcp::Message::Type>(type)) {
            case tcp::Message::Type::Ping: { MumbleTCP::Ping r; if (!r.ParseFromArray(raw.data(), (int)raw.size())) break; if (r.has_timestamp()) { uint64_t cur = nowUs(); if (cur >= r.timestamp()) tcpPing.recordSampleMs((double)(cur - r.timestamp()) / 1000.0); } if (r.has_good() || r.has_lost()) lossEst.recordUplink(r.good(), r.lost()); publishStats(); break; }
            case tcp::Message::Type::Version: {
                MumbleTCP::Version v; if (!v.ParseFromArray(raw.data(), (int)raw.size())) break;
                Version num = v.has_version_v2() ? Version(v.version_v2()) : Version(v.version_v1()); modernVoice = num.major > 1 || (num.major == 1 && num.minor >= 5);
                NSString *txt = [NSString stringWithFormat:@"%u.%u.%u", num.major, num.minor, num.patch], *rel = MLString(v.release()), *os = MLString(v.os()), *osv = MLString(v.os_version());
                [connSelf deliver:ownedState block:^{ connSelf->_serverVersion = txt; connSelf->_serverRelease = rel; connSelf->_serverOSName = os; connSelf->_serverOSVersion = osv; }]; break;
            }
            case tcp::Message::Type::Reject: { MumbleTCP::Reject m; if (!m.ParseFromArray(raw.data(), (int)raw.size())) break; rejected = true; MLRejectReason r = (MLRejectReason)m.type(); NSString *e = MLString(m.reason()); [connSelf deliver:ownedState block:^{ [connSelf handleRejectedReason:r explanation:e]; }]; break; }
            case tcp::Message::Type::CryptSetup: {
                MumbleTCP::CryptSetup m; if (!m.ParseFromArray(raw.data(), (int)raw.size())) break;
                auto view = [](const std::string &v) -> BufViewConst { return {reinterpret_cast<const std::byte *>(v.data()), v.size()}; };
                if (m.key().size() == 16 && m.client_nonce().size() == 16 && m.server_nonce().size() == 16) { if (crypt.setup(view(m.key()), view(m.client_nonce()), view(m.server_nonce())) && !connSelf.forceTCP) ownedState->probeUDP = true; }
                else if (m.server_nonce().size() == 16) { crypt.resync(view(m.server_nonce())); ++cryptResyncs; lastUDP = {}; if (!connSelf.forceTCP) ownedState->probeUDP = true; publishStats(); }
                else if (!m.has_key() && !m.has_server_nonce() && crypt.valid) { MumbleTCP::CryptSetup r; r.set_client_nonce(crypt.sendNonce.data(), crypt.sendNonce.size()); write(r); } break;
            }
            case tcp::Message::Type::UDPTunnel: receiveVoice(raw); break;
            case tcp::Message::Type::UserRemove: {
                MumbleTCP::UserRemove m;
                if (m.ParseFromArray(raw.data(), (int)raw.size()) && m.session() == ownSession) {
                    rejected = true; NSData *d = MLData(raw); NSString *reason = MLString(m.reason());
                    [connSelf deliver:ownedState block:^{ connSelf.automaticReconnectEnabled = NO; connSelf->_restoringSession = NO; connSelf->_hasJoinedSession = NO; [connSelf.model receiveType:type data:d]; if (!ownedState->halt) [connSelf finishReconnectWithError:MLNetworkError(reason.length ? reason : NSLocalizedString(@"Connection closed", nil), (NSInteger)Code::Disconnect)]; }];
                } else { NSData *d = MLData(raw); [connSelf deliver:ownedState block:^{ [connSelf.model receiveType:type data:d]; }]; }
                break;
            }
            case tcp::Message::Type::CodecVersion: { MumbleTCP::CodecVersion m; if (m.ParseFromArray(raw.data(), (int)raw.size()) && !m.opus()) failure = Code::Unsupport; break; }
            case tcp::Message::Type::ServerSync: { MumbleTCP::ServerSync m; if (m.ParseFromArray(raw.data(), (int)raw.size())) { synchronized = true; ownSession = m.session(); uint32_t bw = m.max_bandwidth(); [connSelf deliver:ownedState block:^{ [[MLAudio sharedAudio] setBandwidthLimit:bw]; }]; } [[fallthrough]]; }
            default: { NSData *d = MLData(raw); [connSelf deliver:ownedState block:^{ [connSelf.model receiveType:type data:d]; }]; break; }
        }
    };
    Code hs = (*conn)(fb, [&]() { return state->halt.load(); });
    if (hs != Code::Success) {
        unsigned long tc = ERR_peek_last_error();
#ifdef SSL_R_UNEXPECTED_EOF_WHILE_READING
        bool hasTLSError = tc != 0 && !(ERR_GET_LIB(tc) == ERR_LIB_SSL && ERR_GET_REASON(tc) == SSL_R_UNEXPECTED_EOF_WHILE_READING);
#else
        bool hasTLSError = tc != 0;
#endif
        uint8_t peek[1]{};
        ssize_t pn = !hasTLSError ? recv(fd, peek, sizeof(peek), MSG_PEEK | MSG_DONTWAIT) : 0;
        bool tlsFailed = hasTLSError || (pn > 0 && peek[0] != 0x16);
        if (!state->halt && hs != Code::Cancel) {
            char r[256]{}; if (tc) ERR_error_string_n(tc, r, sizeof(r));
            NSLog(@"%s: transport=%d, OpenSSL=%s", tlsFailed ? "TLS handshake failed" : "Connection closed before TLS response", (int)hs, tc ? r : "no queued TLS error");
        }
        cleanup();
        NSString *msg = tlsFailed ? NSLocalizedString(@"TLS negotiation failed", nil) : NSLocalizedString(@"The server could not be reached", nil);
        NSInteger code = tlsFailed ? (NSInteger)hs : (NSInteger)Code::Reach;
        [self deliver:state block:^{ [self transportFailed:MLNetworkError(msg, code) opened:NO retryable:YES]; }]; return;
    }
    NSMutableArray *peer = [NSMutableArray array], *sysCerts = [NSMutableArray array];
    for (auto &c : conn->peerCert()) { NSData *der = MLData(c.der()); if (MLCertificate *it = [MLCertificate certificateWithCertificate:der privateKey:nil]) [peer addObject:it]; if (SecCertificateRef nat = SecCertificateCreateWithData(nullptr, (__bridge CFDataRef)der)) [sysCerts addObject:CFBridgingRelease(nat)]; }
    SecPolicyRef pol = SecPolicyCreateSSL(true, (__bridge CFStringRef)hostname); SecTrustRef trust = nullptr;
    BOOL trusted = sysCerts.count && SecTrustCreateWithCertificates((__bridge CFArrayRef)sysCerts, pol, &trust) == errSecSuccess && SecTrustEvaluateWithError(trust, nullptr);
    if (trust) CFRelease(trust); CFRelease(pol); BOOL acceptedLeaf = accepted.length && [accepted isEqualToData:[peer.firstObject certificate]];
    [self deliver:state block:^{ self->_peerCertificates = [peer copy]; self->_peerCertificateChainTrusted = trusted; }];
    if (state->expectedCertificate.length && ![state->expectedCertificate isEqualToData:[(MLCertificate *)peer.firstObject certificate]]) { cleanup(); [self deliver:state block:^{ [self finishReconnectWithError:MLNetworkError(NSLocalizedString(@"The server certificate changed. Reconnect manually to review it.", nil), (NSInteger)Code::Invalid)]; }]; return; }
    if (!trusted && !acceptedLeaf) { cleanup(); [self deliver:state block:^{ [self handleUntrustedCertificates:peer]; }]; return; }
    MLVersion *cv = MLVersion.sharedVersion; Version pv = MLBundleClientVersion(); MumbleTCP::Version ver; ver.set_version_v1(pv.blob32()); ver.set_version_v2(pv.blob64()); ver.set_release(MLUTF8(cv.releaseString)); ver.set_os(MLUTF8(cv.osName));
    if (NSString *osv = cv.osVersion; osv.length) ver.set_os_version(MLUTF8(osv));
    if ((failure = write(ver)) != Code::Success) { cleanup(); [self deliver:state block:^{ [self transportFailed:MLNetworkError(NSLocalizedString(@"The connection was interrupted", nil), (NSInteger)failure) opened:NO retryable:YES]; }]; return; }
    [self deliver:state block:^{ [self transportOpened]; }];
    udp = socket(remote.ss_family, SOCK_DGRAM, IPPROTO_UDP);
    if (udp >= 0) { fcntl(udp, F_SETFL, fcntl(udp, F_GETFL, 0) | O_NONBLOCK); if (connect(udp, (sockaddr *)&remote, remoteLength)) { close(udp); udp = -1; } }
    std::array<std::byte, 9216> txPlain, txEnc;
    auto sendVoice = [&](BufViewConst plain) {
        if (udpOK()) {
            if (plain.size() + 4 <= txEnc.size()) { if (size_t n = crypt.encryptInto(txEnc, plain); n && send(udp, txEnc.data(), n, 0) == (ssize_t)n) return; }
            else if (auto p = crypt.encrypt(plain); !p.empty() && send(udp, p.data(), p.size(), 0) == (ssize_t)p.size()) return;
        }
        tcp::NetHeader h{Endian::toNetwork((uint16_t)tcp::Message::Type::UDPTunnel), Endian::toNetwork((uint32_t)plain.size())};
        tcp::Pack p(h); std::copy(plain.begin(), plain.end(), p.data().begin());
        if (auto c = conn->write(p.buf(), true, [&]() { return state->halt.load(); }); c != Code::Success) failure = c;
    };
    auto sendUDPPing = [&](uint64_t ts) {
        if (udp < 0 || !crypt.valid || self.forceTCP) return;
        if (modernVoice) { udp::Message::Ping p; p.timestamp = mumble::Message::Clock::now(); udp::Pack pkt(p); if (size_t n = crypt.encryptInto(txEnc, pkt.buf())) send(udp, txEnc.data(), n, 0); }
        else { std::array<std::byte, 24> pb; pb[0] = std::byte{1 << 5}; PacketDataStream s(BufView(pb).subspan(1)); s << ts; if (size_t n = crypt.encryptInto(txEnc, {pb.data(), 1 + s.data().size()})) send(udp, txEnc.data(), n, 0); }
    };
    std::deque<Buf> outgoing; std::deque<MLVoiceFrame> frames;
    while (!state->halt && !rejected && failure == Code::Success) {
        @autoreleasepool {
            { std::lock_guard g(state->mutex); outgoing.swap(state->outgoing); frames.swap(state->voice); }
            for (auto &pkt : outgoing) { failure = conn->write(pkt, true, [&]() { return state->halt.load(); }); if (failure != Code::Success) break; }
            if (synchronized) for (auto &f : frames) {
                if (!f.data.empty()) lastVoice = MLClock::now();
                if (modernVoice) { udp::Message::Audio a; a.direction = udp::Message::Audio::ClientToServer; a.target = 0; a.frameNumber = f.sequence; a.opusData = std::move(f.data); a.isTerminator = f.terminator; udp::Pack pkt(a); sendVoice(pkt.buf()); }
                else {
                    Buf ov; BufView dst = f.data.size() + 32 <= txPlain.size() ? BufView(txPlain) : (ov.resize(f.data.size() + 32), BufView(ov));
                    dst[0] = std::byte{4 << 5}; PacketDataStream s(dst.subspan(1)); s << f.sequence << (uint64_t)(f.data.size() | (f.terminator ? (1 << 13) : 0));
                    auto used = s.data().size(); std::copy(f.data.begin(), f.data.end(), dst.begin() + 1 + (long)used); sendVoice({dst.data(), 1 + used + f.data.size()});
                }
            }
            outgoing.clear(); frames.clear(); if (failure != Code::Success) break;
            auto now = MLClock::now(); if (state->probeUDP.exchange(false)) sendUDPPing(nowUs());
            auto pingInterval = MLKeepaliveInterval(synchronized, now, lastVoice);
            if (now - lastPing >= pingInterval) {
                uint64_t tsUs = nowUs(); MumbleTCP::Ping ping;
                ping.set_timestamp(tsUs); ping.set_good(crypt.good); ping.set_late(crypt.latePackets); ping.set_lost(crypt.lost); ping.set_resync(cryptResyncs);
                ping.set_udp_packets(udpPing.totalPackets); ping.set_tcp_packets(tcpPing.totalPackets); ping.set_udp_ping_avg(udpPing.avgMs); ping.set_udp_ping_var(udpPing.varMs2); ping.set_tcp_ping_avg(tcpPing.avgMs); ping.set_tcp_ping_var(tcpPing.varMs2);
                if ((failure = write(ping)) != Code::Success) break;
                sendUDPPing(tsUs); lastPing = now; lossEst.recordDownlink(crypt.good, crypt.lost); publishStats();
            }
            if (now - lastPacket > std::chrono::seconds(30)) { failure = Code::Timeout; break; }
            auto nextWake = std::min(lastPing + pingInterval, lastPacket + std::chrono::seconds(30));
            auto remNs = std::chrono::duration_cast<std::chrono::nanoseconds>(nextWake - MLClock::now()).count();
            int timeout = (int)std::max<int64_t>(1, (remNs + 999999) / 1000000);
            if (state->wakeReader < 0) timeout = std::min(timeout, 20);
            pollfd socks[3] = {{fd, POLLIN, 0}, {udp, POLLIN, 0}, {state->wakeReader, POLLIN, 0}};
            int ready = poll(socks, 3, timeout); if (ready < 0 && errno != EINTR) { failure = Code::Failure; break; }
            if (socks[2].revents & POLLIN) state->drainWake();
            if (socks[0].revents & POLLIN) { auto c = conn->process(false, [&]() { return state->halt.load(); }); if (c != Code::Success && c != Code::Busy) failure = c; }
            else if (socks[0].revents & (POLLHUP | POLLERR | POLLNVAL)) { failure = Code::Disconnect; break; }
            if (udp >= 0 && (socks[1].revents & POLLIN)) {
                std::array<std::byte, 16384> rxWire, rxPlain;
                for (int d = 0; d < 32 && !state->halt; ++d) {
                    ssize_t sz = recv(udp, rxWire.data(), rxWire.size(), 0); if (sz <= 0) break;
                    if (sz > 4) { size_t n = crypt.decryptInto(rxPlain, {rxWire.data(), (size_t)sz}); auto rxAt = MLClock::now(); if (n) { lastUDP = rxAt; receiveVoice({rxPlain.data(), n}); } else if (crypt.valid && rxAt - lastResync > std::chrono::seconds(5)) { MumbleTCP::CryptSetup req; write(req); lastResync = rxAt; } }
                }
            }
        }
    }
    if (udp >= 0) close(udp); cleanup();
    if (!rejected) [self deliver:state block:^{
        self->_connected = NO; [[MLAudio sharedAudio] setMainConnectionForAudio:nil];
        NSString *desc = failure == Code::Unsupport ? NSLocalizedString(@"The server does not support Opus audio.", nil) : NSLocalizedString(@"The connection was interrupted", nil);
        [self transportFailed:MLNetworkError(desc, (NSInteger)failure) opened:YES retryable:failure != Code::Unsupport];
    }];
}
@end
