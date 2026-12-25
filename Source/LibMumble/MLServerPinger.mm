#import "MLInternal.h"
#include <chrono>
#include <fcntl.h>
#include <netdb.h>
#include <sys/socket.h>
#include <unistd.h>
@implementation MLServerPinger { dispatch_queue_t _queue; dispatch_source_t _reader, _timer; }
- (instancetype)initWithHostname:(NSString *)hostname port:(NSString *)port {
    if (!(self = [super init])) return nil;
    NSString *host = MLNormalizeHostString(hostname), *svc = [port stringByTrimmingCharactersInSet:NSCharacterSet.whitespaceAndNewlineCharacterSet];
    if (!host.length || !svc.length) return self;
    _queue = dispatch_queue_create("com.rubycore.mumble.libmumble.pinger", DISPATCH_QUEUE_SERIAL);
    __weak MLServerPinger *weakSelf = self;
    dispatch_async(_queue, ^{ @autoreleasepool {
        addrinfo hints{}; hints.ai_socktype = SOCK_DGRAM; hints.ai_family = AF_UNSPEC; addrinfo *addrs = nullptr;
        if (getaddrinfo(host.UTF8String, svc.UTF8String, &hints, &addrs)) return;
        MLServerPinger *owner = weakSelf; if (!owner) { freeaddrinfo(addrs); return; }
        int fd = -1;
        for (auto a = addrs; a; a = a->ai_next) { if ((fd = socket(a->ai_family, SOCK_DGRAM, IPPROTO_UDP)) >= 0 && !connect(fd, a->ai_addr, (socklen_t)a->ai_addrlen)) break; if (fd >= 0) { close(fd); fd = -1; } }
        freeaddrinfo(addrs); if (fd < 0) return;
        fcntl(fd, F_SETFL, fcntl(fd, F_GETFL, 0) | O_NONBLOCK);
        auto nowUs = [] { return (uint64_t)std::chrono::duration_cast<std::chrono::microseconds>(std::chrono::steady_clock::now().time_since_epoch()).count(); };
        owner->_reader = dispatch_source_create(DISPATCH_SOURCE_TYPE_READ, fd, 0, owner->_queue);
        dispatch_source_set_cancel_handler(owner->_reader, ^{ close(fd); });
        dispatch_source_set_event_handler(owner->_reader, ^{
            if (!weakSelf) return; mumble::legacy::udp::Ping w{}; if (recv(fd, &w, sizeof(w), 0) != sizeof(w)) return;
            uint64_t sent = mumble::Endian::toHost(w.timestamp), now = nowUs(); if (sent > now || now - sent > 10000000) return;
            MLServerPingerResult r{mumble::Endian::toHost(w.versionBlob), mumble::Endian::toHost(w.sessions), mumble::Endian::toHost(w.maxSessions), mumble::Endian::toHost(w.maxBandwidth), (now - sent) / 1000000.0};
            dispatch_async(dispatch_get_main_queue(), ^{ MLServerPinger *p = weakSelf; MLServerPingerResult c = r; [p.delegate serverPingerResult:&c]; });
        }); dispatch_resume(owner->_reader);
        owner->_timer = dispatch_source_create(DISPATCH_SOURCE_TYPE_TIMER, 0, 0, owner->_queue);
        dispatch_source_set_timer(owner->_timer, DISPATCH_TIME_NOW, 5 * NSEC_PER_SEC, 100 * NSEC_PER_MSEC);
        dispatch_source_set_event_handler(owner->_timer, ^{ if (!weakSelf) return; mumble::legacy::udp::Ping p{}; p.timestamp = mumble::Endian::toNetwork(nowUs()); send(fd, &p, 12, 0); });
        dispatch_resume(owner->_timer);
    } }); return self;
}
- (void)dealloc { if (_timer) dispatch_source_cancel(_timer); if (_reader) dispatch_source_cancel(_reader); }
@end
