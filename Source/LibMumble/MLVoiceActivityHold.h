#pragma once
#import <Foundation/Foundation.h>
#include <algorithm>

struct MLVoiceActivityHold {
    bool active = false;
    double holdRemaining = 0.0;

    void reset() { active = false; holdRemaining = 0.0; }

    bool evaluate(float level, float vadMin, float vadMax, float holdDuration, double packetDuration) {
        holdDuration = std::clamp(holdDuration, 0.0f, 1.5f);
        if (!active) {
            if (level < vadMax) return false;
            active = true; holdRemaining = holdDuration; return true;
        }
        if (level >= vadMin) { holdRemaining = holdDuration; return true; }
        if (holdDuration > 0.0f && holdRemaining > 1e-6) {
            holdRemaining = std::max(0.0, holdRemaining - std::max(0.0, packetDuration));
            return true;
        }
        reset();
        return false;
    }
};
