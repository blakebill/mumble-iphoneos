// RFC 8305 Happy Eyeballs address interleaving and concurrent TCP connect race.
#pragma once
#include <algorithm>
#include <atomic>
#include <cerrno>
#include <chrono>
#include <cstring>
#include <fcntl.h>
#include <netinet/in.h>
#include <poll.h>
#include <sys/socket.h>
#include <unistd.h>
#include <vector>

struct MLResolvedAddress {
    sockaddr_storage addr{};
    socklen_t length = 0;
    int family = 0;
};

inline std::vector<MLResolvedAddress> MLInterleaveAddresses(const std::vector<MLResolvedAddress> &input) {
    std::vector<MLResolvedAddress> v6, v4, result;
    v6.reserve(input.size());
    v4.reserve(input.size());
    for (const auto &entry : input) {
        if (entry.family == AF_INET6) v6.push_back(entry);
        else if (entry.family == AF_INET) v4.push_back(entry);
    }
    size_t i = 0, j = 0;
    while (i < v6.size() || j < v4.size()) {
        if (i < v6.size()) result.push_back(v6[i++]);
        if (j < v4.size()) result.push_back(v4[j++]);
    }
    return result;
}

inline int MLConnectHappyEyeballs(const std::vector<MLResolvedAddress> &candidates,
                                  int wakeReader,
                                  const std::atomic_bool &halt,
                                  sockaddr_storage &remote,
                                  socklen_t &remoteLength,
                                  int attemptDelayMs = 250,
                                  int perAttemptTimeoutMs = 8000,
                                  int totalTimeoutMs = 10000) {
    using Clock = std::chrono::steady_clock;
    auto ordered = MLInterleaveAddresses(candidates);
    if (ordered.empty() || halt) return -1;

    struct Attempt {
        int fd = -1;
        MLResolvedAddress address;
        Clock::time_point deadline;
    };
    static constexpr size_t kMaxConcurrent = 8;

    std::vector<Attempt> active;
    auto closeAll = [&]() {
        for (auto &a : active) {
            if (a.fd >= 0) close(a.fd);
        }
        active.clear();
    };

    const auto overallDeadline = Clock::now() + std::chrono::milliseconds(totalTimeoutMs);
    auto nextAttemptAt = Clock::now();
    size_t nextIndex = 0;

    while (!halt && (nextIndex < ordered.size() || !active.empty())) {
        auto now = Clock::now();
        if (now >= overallDeadline) break;

        // Start a new attempt if staggered timer elapsed (or immediately when nothing is in flight)
        while (!halt && nextIndex < ordered.size() && active.size() < kMaxConcurrent &&
               (active.empty() || now >= nextAttemptAt)) {
            const auto &target = ordered[nextIndex++];
            int fd = socket(target.family, SOCK_STREAM, IPPROTO_TCP);
            if (fd < 0) continue;
            int one = 1;
            setsockopt(fd, SOL_SOCKET, SO_NOSIGPIPE, &one, sizeof(one));
            fcntl(fd, F_SETFL, fcntl(fd, F_GETFL, 0) | O_NONBLOCK);
            int res = connect(fd, reinterpret_cast<const sockaddr *>(&target.addr), target.length);
            if (res == 0) {
                memcpy(&remote, &target.addr, target.length);
                remoteLength = target.length;
                closeAll();
                return fd;
            }
            if (errno != EINPROGRESS) {
                close(fd);
                // Failed synchronously (e.g. ENETUNREACH); keep loop advancing immediately if active is empty.
                continue;
            }
            active.push_back({fd, target, std::min(overallDeadline, now + std::chrono::milliseconds(perAttemptTimeoutMs))});
            nextAttemptAt = now + std::chrono::milliseconds(attemptDelayMs);
            break;
        }

        if (halt) break;
        if (active.empty()) {
            if (nextIndex >= ordered.size()) break;
            continue;
        }

        now = Clock::now();
        auto wakeAt = overallDeadline;
        if (nextIndex < ordered.size() && active.size() < kMaxConcurrent) {
            wakeAt = std::min(wakeAt, nextAttemptAt);
        }
        for (const auto &a : active) {
            wakeAt = std::min(wakeAt, a.deadline);
        }
        int timeoutMs = static_cast<int>(std::max<int64_t>(1, std::chrono::duration_cast<std::chrono::milliseconds>(wakeAt - now).count()));

        std::vector<pollfd> fds;
        fds.reserve(active.size() + (wakeReader >= 0 ? 1 : 0));
        if (wakeReader >= 0) fds.push_back({wakeReader, POLLIN, 0});
        for (const auto &a : active) fds.push_back({a.fd, POLLOUT, 0});

        int ready = poll(fds.data(), static_cast<nfds_t>(fds.size()), timeoutMs);
        if (ready < 0) {
            if (errno == EINTR) continue;
            break;
        }

        size_t offset = wakeReader >= 0 ? 1 : 0;
        if (wakeReader >= 0 && (fds[0].revents & POLLIN)) {
            char buf[64];
            while (recv(wakeReader, buf, sizeof(buf), 0) > 0) {}
        }
        if (halt) break;

        now = Clock::now();
        for (size_t i = active.size(); i-- > 0;) {
            short revents = fds[offset + i].revents;
            bool expired = now >= active[i].deadline;
            if (revents == 0 && !expired) continue;

            int fd = active[i].fd;
            int sockErr = 0;
            socklen_t errLen = sizeof(sockErr);
            bool failed = expired || (revents & (POLLERR | POLLNVAL)) ||
                          getsockopt(fd, SOL_SOCKET, SO_ERROR, &sockErr, &errLen) != 0 || sockErr != 0;
            if (!failed && (revents & POLLOUT)) {
                memcpy(&remote, &active[i].address.addr, active[i].address.length);
                remoteLength = active[i].address.length;
                active[i].fd = -1;
                closeAll();
                return fd;
            }
            close(fd);
            active.erase(active.begin() + static_cast<std::ptrdiff_t>(i));
        }
    }

    closeAll();
    return -1;
}
