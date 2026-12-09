#ifndef MacMixPeakLimiter_h
#define MacMixPeakLimiter_h

#include <stdbool.h>
#include <stddef.h>
#include <stdint.h>

// The volume chain's own safety stage. Per-app gain can reach 200%, so this
// limiter belongs to the gain path, not to any optional effect: it runs after
// the gain ramp and after any tone effect, and before the output fade.
//
// Fixed-size state, no allocation, no locks: Init runs before IO starts and
// ProcessFrame runs only on the audio thread.
#define MacMixPeakLimiterCeiling 0.98

typedef struct {
    double gain;
    uint32_t hold;
    uint32_t quiet;
    uint32_t holdFrames;
    uint32_t quietFrames;
    double releaseStep;
    double slowReleaseStep;
    double unityStep;
} MacMixPeakLimiter;

void MacMixPeakLimiterInit(MacMixPeakLimiter *limiter, double sampleRate);

// Linked across channels so stereo balance never shifts. Bit-transparent while
// the gain is at unity and the frame peak stays at or below the ceiling.
//
// `sustained` is true while an upstream effect is shaping the signal (for
// example an EQ boost). Then reduction releases gradually, as before. When it
// is false, 30 ms without overs returns the gain to unity within 20 ms, so an
// unboosted graph can hand off to the app's native output without a level jump.
void MacMixPeakLimiterProcessFrame(MacMixPeakLimiter *limiter, double *samples, uint32_t channels, bool sustained);
void MacMixPeakLimiterProcessBlock(MacMixPeakLimiter *limiter, double *samples, uint32_t channels, size_t frames, bool sustained);

static inline bool MacMixPeakLimiterIsAtUnity(const MacMixPeakLimiter *limiter) {
    return limiter->gain >= 1;
}

#endif /* MacMixPeakLimiter_h */
