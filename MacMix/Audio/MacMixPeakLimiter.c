#include "MacMixPeakLimiter.h"

#include <math.h>

void MacMixPeakLimiterInit(MacMixPeakLimiter *limiter, double sampleRate) {
    if (!limiter) return;
    if (!isfinite(sampleRate) || sampleRate < 8000 || sampleRate > 768000) sampleRate = 48000;
    limiter->gain = 1;
    limiter->hold = 0;
    limiter->quiet = 0;
    limiter->holdFrames = (uint32_t)(sampleRate * 0.05);
    limiter->quietFrames = (uint32_t)(sampleRate * 0.03);
    limiter->releaseStep = 1 - exp(-1 / (sampleRate * 0.20));
    limiter->slowReleaseStep = 1 - exp(-1 / (sampleRate * 0.60));
    // Full reduction back to unity in 20 ms.
    limiter->unityStep = 1 / fmax(1, sampleRate * 0.02);
}

// A held peak envelope scales the waveform; it does not reshape every peak like
// tanh/clipping. Instant attack prevents overs, 50 ms hold spans low-frequency
// cycles, and release slows from 200 ms toward 600 ms as reduction deepens, so
// sustained boost does not pump.
static double MacMixPeakLimiterGain(MacMixPeakLimiter *limiter, double peak, bool sustained) {
    double requested = peak > MacMixPeakLimiterCeiling ? MacMixPeakLimiterCeiling / peak : 1;
    if (requested < 1) limiter->quiet = 0;
    else if (limiter->quiet < limiter->quietFrames) limiter->quiet++;
    if (requested < limiter->gain) {
        limiter->gain = requested;
        limiter->hold = limiter->holdFrames;
    } else if (!sustained && limiter->quiet >= limiter->quietFrames) {
        limiter->hold = 0;
        limiter->gain = fmin(1, limiter->gain + limiter->unityStep);
    } else if (requested <= limiter->gain * 1.001 && requested < 1) {
        limiter->hold = limiter->holdFrames;
    } else if (limiter->hold > 0) {
        limiter->hold--;
    } else {
        double depth = fmin(1, (1 - limiter->gain) * 2);
        limiter->gain += (requested - limiter->gain)
            * (limiter->releaseStep + (limiter->slowReleaseStep - limiter->releaseStep) * depth);
    }
    return limiter->gain;
}

void MacMixPeakLimiterProcessFrame(MacMixPeakLimiter *limiter, double *samples, uint32_t channels, bool sustained) {
    if (!limiter || !samples) return;
    double peak = 0;
    for (uint32_t ch = 0; ch < channels; ++ch) {
        if (!isfinite(samples[ch])) samples[ch] = 0;
        peak = fmax(peak, fabs(samples[ch]));
    }
    // Bit-transparent until the volume chain would exceed the ceiling.
    if (limiter->gain == 1 && peak <= MacMixPeakLimiterCeiling) {
        if (limiter->quiet < limiter->quietFrames) limiter->quiet++;
        return;
    }
    double gain = MacMixPeakLimiterGain(limiter, peak, sustained);
    for (uint32_t ch = 0; ch < channels; ++ch) samples[ch] *= gain;
}

void MacMixPeakLimiterProcessBlock(
    MacMixPeakLimiter *limiter,
    double *samples,
    uint32_t channels,
    size_t frames,
    bool sustained
) {
    if (!limiter || !samples || !channels || !frames) return;
    if (limiter->gain == 1) {
        const size_t total = frames * channels;
        bool exceeded = false;
        for (size_t i = 0; i < total; ++i) {
            if (!(fabs(samples[i]) <= MacMixPeakLimiterCeiling)) {
                exceeded = true;
                break;
            }
        }
        if (!exceeded) {
            uint64_t nextQuiet = (uint64_t)limiter->quiet + frames;
            limiter->quiet = nextQuiet >= limiter->quietFrames ? limiter->quietFrames : (uint32_t)nextQuiet;
            return;
        }
    }
    for (size_t frame = 0; frame < frames; ++frame) {
        MacMixPeakLimiterProcessFrame(limiter, samples + frame * channels, channels, sustained);
    }
}
