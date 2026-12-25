#pragma once
#import <Foundation/Foundation.h>
#include <algorithm>
#include <array>
#include <cmath>
#include <cstdint>
#include <optional>
#include <vector>
class MLAdaptiveJitterBuffer {
public:
    struct Packet { uint64_t sequence = 0; unsigned ticks = 0; bool terminator = false; std::vector<uint8_t> bytes; double arrived = 0; bool reset = false; };
    static constexpr size_t capacity = 12;
    static constexpr double maximumAge = .12, maximumScheduleLead = .09;
    bool push(Packet p, double now) {
        if (p.sequence > UINT64_MAX - 12 || p.bytes.size() > 8192 || p.ticks > 12 || (p.bytes.empty() && !p.terminator)) return false;
        if (!initialized || now - lastArrival > .25) { count = 0; started = false; resetPending = true; initialized = true; baseSequence = p.sequence; baseArrival = now; measured = false; jitter *= .5; }
        if (started && p.sequence < expected) return false;
        size_t pos = 0; while (pos < count && slots[pos].sequence < p.sequence) ++pos;
        if (pos < count && slots[pos].sequence == p.sequence) {
            if (slots[pos].bytes.empty() && !p.bytes.empty()) { p.arrived = now; slots[pos] = std::move(p); return true; }
            slots[pos].terminator |= p.terminator; return false;
        }
        if (measured && p.sequence > measuredSequence) jitter += (std::min(std::abs((now - measuredArrival) - (double(p.sequence) - double(measuredSequence)) * .01), .1) - jitter) * .125;
        if (!measured || p.sequence > measuredSequence) { measured = true; measuredSequence = p.sequence; measuredArrival = now; }
        lastArrival = now; p.arrived = now;
        double delta = (double(p.sequence) - double(baseSequence)) * .01, implied = now - delta, nominal = baseArrival + targetDelay() + delta;
        if (count >= capacity || (started && p.sequence > expected && p.sequence - expected > 24) || now - nominal > maximumAge) {
            count = 0; pos = 0; started = false; resetPending = true; baseSequence = p.sequence; baseArrival = now;
        } else if (nominal - now > maximumScheduleLead) baseArrival = implied;
        else if (implied < baseArrival) baseArrival += (implied - baseArrival) * .125;
        if (!started) baseSequence = std::min(baseSequence, p.sequence);
        for (size_t i = count; i > pos; --i) slots[i] = std::move(slots[i - 1]);
        slots[pos] = std::move(p); ++count; return true;
    }
    double targetDelay() const { return std::clamp(.02 + 4 * jitter, .02, .08); }
    std::optional<double> nextDeadline() const {
        return count ? std::optional<double>(std::min(baseArrival + targetDelay() + (double(slots[0].sequence) - double(baseSequence)) * .01, slots[0].arrived + maximumScheduleLead)) : std::nullopt;
    }
    std::optional<Packet> pop(double now) {
        while (count) {
            if (now + 1e-6 < *nextDeadline()) return {};
            Packet p = std::move(slots[0]); for (size_t i = 1; i < count; ++i) slots[i - 1] = std::move(slots[i]); --count;
            if (now - p.arrived > maximumAge || (started && p.sequence < expected)) continue;
            started = true; expected = p.sequence + p.ticks; p.reset = resetPending; resetPending = false; return p;
        }
        return {};
    }
    size_t size() const { return count; }
private:
    std::array<Packet, capacity> slots{}; size_t count = 0; bool initialized = false, started = false, measured = false, resetPending = false;
    uint64_t baseSequence = 0, expected = 0, measuredSequence = 0; double baseArrival = 0, lastArrival = 0, measuredArrival = 0, jitter = 0;
};
