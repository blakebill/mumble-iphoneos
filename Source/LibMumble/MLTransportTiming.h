#pragma once
#import <Foundation/Foundation.h>
#include <algorithm>
#include <array>
#include <chrono>
#include <cstddef>
#include <cstdint>
constexpr std::chrono::seconds MLKeepaliveInterval(bool synchronized,
    std::chrono::steady_clock::time_point now, std::chrono::steady_clock::time_point lastVoice) {
    bool active = lastVoice != std::chrono::steady_clock::time_point{} && now - lastVoice < std::chrono::seconds(5);
    return std::chrono::seconds(synchronized && !active ? 15 : 5);
}
struct MLPingStats {
    std::array<double, 64> samples{}; std::size_t count = 0, writeIndex = 0;
    uint32_t totalPackets = 0; float avgMs = 0.0f, varMs2 = 0.0f; double sum = 0.0, sumSq = 0.0;
    void recordSampleMs(double rttMs) {
        if (!(rttMs >= 0.0) || rttMs > 60000.0) return;
        if (count == samples.size()) { double old = samples[writeIndex]; sum -= old; sumSq -= old * old; } else ++count;
        samples[writeIndex] = rttMs; writeIndex = (writeIndex + 1) & 63;
        sum += rttMs; sumSq += rttMs * rttMs; ++totalPackets;
        double mean = sum / static_cast<double>(count);
        avgMs = static_cast<float>(mean);
        varMs2 = static_cast<float>(std::max(0.0, sumSq / static_cast<double>(count) - mean * mean));
    }
};
struct MLPacketLossEstimator {
    struct Track {
        uint32_t lastGood = 0, lastLost = 0; double smoothedPerc = 0.0;
        void reset() { lastGood = 0; lastLost = 0; smoothedPerc = 0.0; }
        void record(uint32_t good, uint32_t lost) {
            if (good < lastGood) { lastGood = good; lastLost = lost; smoothedPerc = 0.0; return; }
            uint32_t dGood = good - lastGood, dLost = lost >= lastLost ? (lost - lastLost) : 0;
            if (lost < lastLost) lastLost = lost;
            uint32_t dTotal = dGood + dLost;
            if (!dTotal) { smoothedPerc *= 0.5; if (smoothedPerc < 0.5) smoothedPerc = 0.0; return; }
            if (dTotal < 5 && !dLost) return;
            lastGood = good; lastLost = lost;
            double s = (100.0 * static_cast<double>(dLost)) / static_cast<double>(dTotal);
            if (s > smoothedPerc) smoothedPerc = 0.65 * s + 0.35 * smoothedPerc;
            else { smoothedPerc = 0.35 * s + 0.65 * smoothedPerc; if (smoothedPerc < 0.5) smoothedPerc = 0.0; }
        }
    };
    Track uplink, downlink;
    void reset() { uplink.reset(); downlink.reset(); }
    void recordUplink(uint32_t good, uint32_t lost) { uplink.record(good, lost); }
    void recordDownlink(uint32_t good, uint32_t lost) { downlink.record(good, lost); }
    int packetLossPercent() const { double w = std::max(uplink.smoothedPerc, downlink.smoothedPerc); return w < 0.5 ? 0 : std::min(20, static_cast<int>(w + 0.5)); }
};
