#pragma once
#include <algorithm>
#include <cmath>

// The compositor never needs more than one extra frame of scheduling lead.
inline double frameDeadline(double now, double previous, int fps) {
    if (!std::isfinite(now) || fps <= 0) return 0;
    const double period = 1.0 / fps;
    if (!std::isfinite(previous) || previous + period < now)
        return now + period;
    return std::clamp(previous + period, now, now + 2 * period);
}

inline double displayHandoffLead(double spacing, bool adaptive) {
    return adaptive ? std::min(.010, .4*spacing) : 0.;
}

inline double nextPairSpacing(double now, double lastTarget, double spacing, double minimum, bool adaptive) {
    // Readiness and the previous target must refer to the same point in the
    // display pipeline. Otherwise the missing lead becomes an alternating gap.
    const double readyForDisplay = now + displayHandoffLead(spacing, adaptive);
    const double late = lastTarget ? readyForDisplay - (lastTarget + spacing) : 0.;
    return std::clamp(spacing + .22*std::clamp(late, -.002, .008), minimum, std::max(minimum, .050));
}

// Generated and rendered frames share one clock, including across pair boundaries.
inline double pairStartTime(double ready, double last, double spacing) {
    if (!std::isfinite(last) || last > ready + 2 * spacing) return ready;
    return std::max(ready, last + spacing);
}


// Repeating one completed image keeps game rates at or below the floor inside a VRR
// panel's advertised refresh range without changing the game frame rate.
inline bool canDoublePresent(int gameRate, int minimumHz, int maximumHz) {
    if (gameRate <= 0 || gameRate > minimumHz || maximumHz < minimumHz)
        return false;
    return gameRate >= (minimumHz / 2 + minimumHz % 2) && gameRate <= maximumHz / 2;
}

// Reserve at least two maximum-refresh intervals for each physical presentation.
// In the narrower region near the VRR floor use the existing opportunistic repeat.
inline bool useOrderedRepeats(int gameRate, int minimumHz, int maximumHz) {
    return canDoublePresent(gameRate, minimumHz, maximumHz) && gameRate <= maximumHz / 4;
}

// Compare the spacing of distinct images against the spacing requested by the game.
// Keep a repeat trial only when presentation callbacks measure a reduction in jitter.
struct AdaptiveCadenceTrial {
    bool repeats = false;
    double lastTarget = 0, lastShown = 0, sum = 0, baseline = 0;
    int samples = 0, cooldown = 0, warmup = 4, missed = 0;
    bool accepted = false;

    void observe(double target, double shown, double period) {
        if (target <= lastTarget || shown <= lastShown || period <= 0) return;
        const double planned = target - lastTarget, actual = shown - lastShown;
        lastTarget = target;
        lastShown = shown;
        if (std::abs(planned-period) > .05*period) {
            samples=0; sum=0;
            if (++missed>=8 && repeats) finish(false);
            return;
        }
        missed=0;
        if (cooldown>0) { --cooldown; return; }
        if (warmup>0) { --warmup; return; }
        if (accepted) return;
        sum+=std::min(.30*period,std::abs(actual-planned));
        if (++samples<32) return;
        const double error=sum/samples;
        samples=0; sum=0;
        if (repeats) {
            finish(error < .8*baseline);
        } else if (error > .075*period) {
            baseline=error; repeats=true; warmup=8;
        }
    }

    void finish(bool keep) {
        repeats=accepted=keep;
        samples=missed=0; sum=0; cooldown=keep ? 0 : 240;
    }
};
