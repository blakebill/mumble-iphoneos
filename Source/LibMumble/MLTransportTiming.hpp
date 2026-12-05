#pragma once
#include <array>
#include <chrono>
#include <cstddef>
#include <cstdint>

// Stay below the protocol's 30-second idle timeout without waking the radio every 5 seconds.
constexpr std::chrono::seconds MLKeepaliveInterval(bool synchronized,
    std::chrono::steady_clock::time_point now, std::chrono::steady_clock::time_point lastVoice) {
    bool active=lastVoice!=std::chrono::steady_clock::time_point{} && now-lastVoice<std::chrono::seconds(5);
    return std::chrono::seconds(synchronized && !active ? 15 : 5);
}

// Rolling 64-sample RTT accumulator matching desktop Mumble's PingStats (ms average & ms^2 variance).
struct MLPingStats {
    std::array<double, 64> samples{};
    std::size_t count = 0;
    std::size_t writeIndex = 0;
    uint32_t totalPackets = 0;
    float avgMs = 0.0f;
    float varMs2 = 0.0f;

    void recordSampleMs(double rttMs) {
        if (!(rttMs >= 0.0) || rttMs > 60000.0) return;
        samples[writeIndex] = rttMs;
        writeIndex = (writeIndex + 1) % samples.size();
        if (count < samples.size()) ++count;
        ++totalPackets;

        double sum = 0.0;
        for (std::size_t i = 0; i < count; ++i) sum += samples[i];
        double mean = sum / static_cast<double>(count);
        double sqDiffSum = 0.0;
        for (std::size_t i = 0; i < count; ++i) {
            double d = samples[i] - mean;
            sqDiffSum += d * d;
        }
        avgMs = static_cast<float>(mean);
        varMs2 = static_cast<float>(sqDiffSum / static_cast<double>(count));
    }
};

// Rolling delta-based UDP packet loss estimator (0..20%) for dynamic Opus In-Band FEC.
struct MLPacketLossEstimator {
    struct Track {
        uint32_t lastGood = 0;
        uint32_t lastLost = 0;
        double smoothedPerc = 0.0;

        void reset() {
            lastGood = 0;
            lastLost = 0;
            smoothedPerc = 0.0;
        }

        void record(uint32_t good, uint32_t lost) {
            if (good < lastGood) {
                lastGood = good;
                lastLost = lost;
                smoothedPerc = 0.0;
                return;
            }
            uint32_t dGood = good - lastGood;
            // Late-packet recovery in MLVoiceCrypt decrements `lost` while `good` advances;
            // treat that recovery as zero new loss rather than resetting smoothed FEC state.
            uint32_t dLost = lost >= lastLost ? (lost - lastLost) : 0;
            if (lost < lastLost) {
                lastLost = lost;
            }
            uint32_t dTotal = dGood + dLost;
            if (dTotal == 0) {
                smoothedPerc *= 0.5;
                if (smoothedPerc < 0.5) smoothedPerc = 0.0;
                return;
            }
            if (dTotal < 5 && dLost == 0) return;
            lastGood = good;
            lastLost = lost;
            double sample = (100.0 * static_cast<double>(dLost)) / static_cast<double>(dTotal);
            if (sample > smoothedPerc) {
                smoothedPerc = 0.65 * sample + 0.35 * smoothedPerc;
            } else {
                smoothedPerc = 0.35 * sample + 0.65 * smoothedPerc;
                if (smoothedPerc < 0.5) smoothedPerc = 0.0;
            }
        }
    };

    Track uplink;
    Track downlink;

    void reset() { uplink.reset(); downlink.reset(); }
    void recordUplink(uint32_t good, uint32_t lost) { uplink.record(good, lost); }
    void recordDownlink(uint32_t good, uint32_t lost) { downlink.record(good, lost); }

    int packetLossPercent() const {
        double worst = uplink.smoothedPerc > downlink.smoothedPerc ? uplink.smoothedPerc : downlink.smoothedPerc;
        if (worst < 0.5) return 0;
        int rounded = static_cast<int>(worst + 0.5);
        return rounded > 20 ? 20 : rounded;
    }
};
