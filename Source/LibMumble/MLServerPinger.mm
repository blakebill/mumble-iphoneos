#import "MLInternal.h"
#import <Network/Network.h>
#include <chrono>
#include <cstdlib>
#include <cstring>

static inline uint64_t MLPingNowUs(void) {
    return (uint64_t)std::chrono::duration_cast<std::chrono::microseconds>(std::chrono::steady_clock::now().time_since_epoch()).count();
}

@implementation MLServerPinger {
    dispatch_queue_t _queue;
    nw_connection_t _conn;
    dispatch_source_t _timer;
    BOOL _receiving;
}
- (instancetype)initWithHostname:(NSString *)hostname port:(NSString *)port {
    if (!(self = [super init])) return nil;
    NSString *host = MLNormalizeHostString(hostname);
    NSString *svc = [port stringByTrimmingCharactersInSet:NSCharacterSet.whitespaceAndNewlineCharacterSet];
    char *end = nullptr;
    long p = svc.length ? std::strtol(svc.UTF8String, &end, 10) : 0;
    if (!host.length || !end || *end != '\0' || p < 1 || p > 65535) return self;
    _queue = dispatch_queue_create("com.rubycore.mumble.libmumble.pinger", DISPATCH_QUEUE_SERIAL);
    nw_endpoint_t ep = nw_endpoint_create_host(host.UTF8String, svc.UTF8String);
    nw_parameters_t params = nw_parameters_create_secure_udp(NW_PARAMETERS_DISABLE_PROTOCOL, NW_PARAMETERS_DEFAULT_CONFIGURATION);
    if (!ep || !params || !(_conn = nw_connection_create(ep, params))) return self;
    nw_connection_set_queue(_conn, _queue);
    __weak MLServerPinger *weakSelf = self;
    nw_connection_set_state_changed_handler(_conn, ^(nw_connection_state_t state, nw_error_t err) {
        (void)err;
        MLServerPinger *s = weakSelf;
        if (!s) return;
        if (state == nw_connection_state_ready) {
            if (!s->_receiving) { s->_receiving = YES; [s receiveNext]; }
            if (!s->_timer) {
                s->_timer = dispatch_source_create(DISPATCH_SOURCE_TYPE_TIMER, 0, 0, s->_queue);
                dispatch_source_set_timer(s->_timer, DISPATCH_TIME_NOW, 5 * NSEC_PER_SEC, 250 * NSEC_PER_MSEC);
                dispatch_source_set_event_handler(s->_timer, ^{ [weakSelf sendPing]; });
                dispatch_resume(s->_timer);
            }
        } else if (state == nw_connection_state_waiting || state == nw_connection_state_failed || state == nw_connection_state_cancelled) {
            if (s->_timer) { dispatch_source_cancel(s->_timer); s->_timer = nil; }
        }
    });
    nw_connection_start(_conn);
    return self;
}
- (void)sendPing {
    if (!_conn) return;
    mumble::legacy::udp::Ping pkt{};
    pkt.timestamp = mumble::Endian::toNetwork(MLPingNowUs());
    dispatch_data_t payload = dispatch_data_create(&pkt, 12, _queue, DISPATCH_DATA_DESTRUCTOR_DEFAULT);
    nw_connection_send(_conn, payload, NW_CONNECTION_DEFAULT_MESSAGE_CONTEXT, true, ^(nw_error_t err) { (void)err; });
}
- (void)receiveNext {
    if (!_conn) return;
    __weak MLServerPinger *weakSelf = self;
    nw_connection_receive_message(_conn, ^(dispatch_data_t content, nw_content_context_t ctx, bool complete, nw_error_t err) {
        (void)ctx; (void)complete;
        MLServerPinger *s = weakSelf;
        if (!s) return;
        if (content && dispatch_data_get_size(content) == sizeof(mumble::legacy::udp::Ping)) {
            const void *buf = nullptr; size_t len = 0;
            dispatch_data_t map = dispatch_data_create_map(content, &buf, &len);
            if (map && buf && len == sizeof(mumble::legacy::udp::Ping)) {
                mumble::legacy::udp::Ping w{};
                std::memcpy(&w, buf, sizeof(w));
                uint64_t sent = mumble::Endian::toHost(w.timestamp), now = MLPingNowUs();
                if (sent <= now && now - sent <= 10000000) {
                    MLServerPingerResult r{mumble::Endian::toHost(w.versionBlob), mumble::Endian::toHost(w.sessions), mumble::Endian::toHost(w.maxSessions), mumble::Endian::toHost(w.maxBandwidth), (now - sent) / 1000000.0};
                    dispatch_async(dispatch_get_main_queue(), ^{
                        MLServerPinger *p = weakSelf;
                        if (p) { MLServerPingerResult c = r; [p.delegate serverPingerResult:&c]; }
                    });
                }
            }
        }
        if (!err) [s receiveNext];
        else s->_receiving = NO;
    });
}
- (void)dealloc {
    dispatch_source_t t = _timer; nw_connection_t c = _conn; dispatch_queue_t q = _queue;
    if (t) dispatch_source_cancel(t);
    if (c && q) dispatch_async(q, ^{ nw_connection_cancel(c); });
    else if (c) nw_connection_cancel(c);
}
@end
