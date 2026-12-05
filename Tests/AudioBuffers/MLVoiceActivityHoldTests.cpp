#include "MLVoiceActivityHold.hpp"
#include <cassert>
#include <cstdio>

int main() {
    MLVoiceActivityHold vad;

    // 1. Stays off below vadMax, turns on at vadMax.
    assert(!vad.evaluate(0.70f, 0.30f, 0.75f, 0.30f, 0.02));
    assert(vad.evaluate(0.75f, 0.30f, 0.75f, 0.30f, 0.02));
    assert(vad.active);

    // 2. Sustains above vadMin and refreshes hold timer.
    assert(vad.evaluate(0.40f, 0.30f, 0.75f, 0.30f, 0.02));

    // 3. Drops below vadMin: holds for 0.30s (five 60ms packets), then stops.
    for (int i = 0; i < 5; ++i) {
        assert(vad.evaluate(0.10f, 0.30f, 0.75f, 0.30f, 0.06));
        assert(vad.active);
    }
    assert(!vad.evaluate(0.10f, 0.30f, 0.75f, 0.30f, 0.06));
    assert(!vad.active);

    // 4. Resuming above vadMin during hold refreshes holdRemaining.
    assert(vad.evaluate(0.80f, 0.30f, 0.75f, 0.20f, 0.05));
    assert(vad.evaluate(0.10f, 0.30f, 0.75f, 0.20f, 0.15)); // 0.05 remaining
    assert(vad.evaluate(0.35f, 0.30f, 0.75f, 0.20f, 0.05)); // refreshed to 0.20
    assert(vad.evaluate(0.10f, 0.30f, 0.75f, 0.20f, 0.10)); // 0.10 remaining
    assert(vad.evaluate(0.10f, 0.30f, 0.75f, 0.20f, 0.10)); // 0.00 remaining
    assert(!vad.evaluate(0.10f, 0.30f, 0.75f, 0.20f, 0.05));

    // 5. Zero hold time drops immediately when level falls below vadMin.
    assert(vad.evaluate(0.80f, 0.30f, 0.75f, 0.0f, 0.02));
    assert(!vad.evaluate(0.20f, 0.30f, 0.75f, 0.0f, 0.02));

    // 6. Reset clears active and hold state.
    assert(vad.evaluate(0.80f, 0.30f, 0.75f, 0.50f, 0.02));
    vad.reset();
    assert(!vad.active);
    assert(vad.holdRemaining == 0.0);

    std::puts("PASS MLVoiceActivityHoldTests");
    return 0;
}
