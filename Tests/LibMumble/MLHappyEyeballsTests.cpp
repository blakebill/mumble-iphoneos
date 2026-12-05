#include "MLHappyEyeballs.hpp"
#include <arpa/inet.h>
#include <cassert>
#include <chrono>
#include <cstdio>
#include <netinet/in.h>
#include <sys/socket.h>
#include <thread>
#include <unistd.h>

static MLResolvedAddress makeIPv4Loopback(uint16_t port) {
    MLResolvedAddress item;
    sockaddr_in addr{};
    addr.sin_len = sizeof(addr);
    addr.sin_family = AF_INET;
    addr.sin_port = htons(port);
    addr.sin_addr.s_addr = htonl(INADDR_LOOPBACK);
    memcpy(&item.addr, &addr, sizeof(addr));
    item.length = sizeof(addr);
    item.family = AF_INET;
    return item;
}

static MLResolvedAddress makeIPv6Loopback(uint16_t port) {
    MLResolvedAddress item;
    sockaddr_in6 addr{};
    addr.sin6_len = sizeof(addr);
    addr.sin6_family = AF_INET6;
    addr.sin6_port = htons(port);
    addr.sin6_addr = in6addr_loopback;
    memcpy(&item.addr, &addr, sizeof(addr));
    item.length = sizeof(addr);
    item.family = AF_INET6;
    return item;
}

static int createListeningLoopback(uint16_t &portOut) {
    int fd = socket(AF_INET, SOCK_STREAM, IPPROTO_TCP);
    assert(fd >= 0);
    sockaddr_in addr{};
    addr.sin_len = sizeof(addr);
    addr.sin_family = AF_INET;
    addr.sin_addr.s_addr = htonl(INADDR_LOOPBACK);
    addr.sin_port = 0;
    assert(bind(fd, reinterpret_cast<sockaddr *>(&addr), sizeof(addr)) == 0);
    assert(listen(fd, 4) == 0);
    socklen_t len = sizeof(addr);
    assert(getsockname(fd, reinterpret_cast<sockaddr *>(&addr), &len) == 0);
    portOut = ntohs(addr.sin_port);
    return fd;
}

static uint16_t findClosedLoopbackPort() {
    int fd = socket(AF_INET, SOCK_STREAM, IPPROTO_TCP);
    assert(fd >= 0);
    sockaddr_in addr{};
    addr.sin_len = sizeof(addr);
    addr.sin_family = AF_INET;
    addr.sin_addr.s_addr = htonl(INADDR_LOOPBACK);
    addr.sin_port = 0;
    assert(bind(fd, reinterpret_cast<sockaddr *>(&addr), sizeof(addr)) == 0);
    socklen_t len = sizeof(addr);
    assert(getsockname(fd, reinterpret_cast<sockaddr *>(&addr), &len) == 0);
    uint16_t port = ntohs(addr.sin_port);
    close(fd);
    return port;
}

static void testInterleave() {
    std::vector<MLResolvedAddress> input = {
        makeIPv6Loopback(1),
        makeIPv6Loopback(2),
        makeIPv6Loopback(3),
        makeIPv4Loopback(4),
        makeIPv4Loopback(5),
    };
    auto out = MLInterleaveAddresses(input);
    assert(out.size() == 5);
    assert(out[0].family == AF_INET6 && ntohs(reinterpret_cast<sockaddr_in6 *>(&out[0].addr)->sin6_port) == 1);
    assert(out[1].family == AF_INET && ntohs(reinterpret_cast<sockaddr_in *>(&out[1].addr)->sin_port) == 4);
    assert(out[2].family == AF_INET6 && ntohs(reinterpret_cast<sockaddr_in6 *>(&out[2].addr)->sin6_port) == 2);
    assert(out[3].family == AF_INET && ntohs(reinterpret_cast<sockaddr_in *>(&out[3].addr)->sin_port) == 5);
    assert(out[4].family == AF_INET6 && ntohs(reinterpret_cast<sockaddr_in6 *>(&out[4].addr)->sin6_port) == 3);
    printf("PASS: Happy Eyeballs address interleaving orders IPv6-first alternating pairs\n");
}

static void testFastFailover() {
    uint16_t closedPort = findClosedLoopbackPort();
    uint16_t openPort = 0;
    int listener = createListeningLoopback(openPort);

    std::atomic_bool halt{false};
    sockaddr_storage remote{};
    socklen_t remoteLength = 0;
    auto start = std::chrono::steady_clock::now();
    int client = MLConnectHappyEyeballs({makeIPv4Loopback(closedPort), makeIPv4Loopback(openPort)},
                                        -1, halt, remote, remoteLength, 250, 2000, 3000);
    auto elapsedMs = std::chrono::duration_cast<std::chrono::milliseconds>(std::chrono::steady_clock::now() - start).count();
    assert(client >= 0);
    assert(elapsedMs < 300);
    assert(remote.ss_family == AF_INET && ntohs(reinterpret_cast<sockaddr_in *>(&remote)->sin_port) == openPort);
    close(client);
    close(listener);
    printf("PASS: Happy Eyeballs fast failover connected in %lld ms\n", elapsedMs);
}

static void testImmediateCancellation() {
    uint16_t openPort = 0;
    int listener = createListeningLoopback(openPort);

    int pipePair[2]{-1, -1};
    assert(socketpair(AF_UNIX, SOCK_STREAM, 0, pipePair) == 0);
    fcntl(pipePair[0], F_SETFL, fcntl(pipePair[0], F_GETFL, 0) | O_NONBLOCK);

    // Pre-halted connection must abort immediately even when a healthy listener exists.
    std::atomic_bool halt{true};
    char b = 0;
    send(pipePair[1], &b, 1, 0);

    sockaddr_storage remote{};
    socklen_t remoteLength = 0;
    auto start = std::chrono::steady_clock::now();
    int fd = MLConnectHappyEyeballs({makeIPv4Loopback(openPort)}, pipePair[0], halt, remote, remoteLength, 250, 8000, 10000);
    auto elapsedMs = std::chrono::duration_cast<std::chrono::milliseconds>(std::chrono::steady_clock::now() - start).count();
    assert(fd < 0);
    assert(elapsedMs < 100);

    // Non-halted closed port with signalled wake pipe drains wakeReader and fails cleanly.
    halt = false;
    uint16_t closedPort = findClosedLoopbackPort();
    send(pipePair[1], &b, 1, 0);
    start = std::chrono::steady_clock::now();
    fd = MLConnectHappyEyeballs({makeIPv6Loopback(closedPort), makeIPv4Loopback(closedPort)},
                                pipePair[0], halt, remote, remoteLength, 250, 1000, 1500);
    elapsedMs = std::chrono::duration_cast<std::chrono::milliseconds>(std::chrono::steady_clock::now() - start).count();
    close(pipePair[0]);
    close(pipePair[1]);
    close(listener);
    assert(fd < 0);
    assert(elapsedMs < 500);
    printf("PASS: Happy Eyeballs cancellation and wake-pipe drain completed in %lld ms\n", elapsedMs);
}

int main() {
    testInterleave();
    testFastFailover();
    testImmediateCancellation();
    return 0;
}
