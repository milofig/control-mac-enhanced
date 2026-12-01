#pragma once
#include <algorithm>
#include <cmath>

// The compositor never needs more than one extra frame of scheduling lead.
inline double frameDeadline(double now, double previous, int fps) {
    if (!std::isfinite(now) || fps < 30 || fps > 120) return 0;
    const double period = 1.0 / fps;
    if (!std::isfinite(previous) || previous + period < now)
        return now + period;
    return std::clamp(previous + period, now, now + 2 * period);
}
