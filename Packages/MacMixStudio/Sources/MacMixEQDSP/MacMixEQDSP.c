#include "MacMixEQDSP.h"
#include <math.h>
#include <Accelerate/Accelerate.h>
#if defined(__aarch64__)
#include <arm_neon.h>
#endif
#include <stdatomic.h>
#include <stdlib.h>
#include <string.h>

#define BANDS 10
#define CHANNELS 64
#define DIRTY 4u
#define FFT_LOG2 13
#define FFT_SIZE (1u << FFT_LOG2)
#define SPECTRUM_BARS MacMixEQSpectrumBarCount
_Static_assert(ATOMIC_INT_LOCK_FREE == 2, "EQ needs lock-free atomics");
typedef struct { double b0, b1, b2, a1, a2; } Coefficients;
typedef struct {
    Coefficients bands[BANDS];
    uint8_t activeIndices[BANDS];
    uint8_t activeCount;
    bool active;
} Parameters;
typedef struct { double z1, z2, x1, x2, y1, y2; } EQDelay;
typedef struct {
    Parameters parameters;
    EQDelay delays[CHANNELS][BANDS];
    double lastInput[CHANNELS][2];
} Bank;
typedef struct {
    double sampleRate;
    uint32_t channels, fadeFrames;
    Parameters slots[3];
    unsigned front, back;
    _Atomic(unsigned) middle;
    _Atomic(bool) settled;
    Bank current, next;
    uint32_t progress[CHANNELS];
    bool transitioning;
    _Atomic(bool) meterRequested;
    bool meterActive;
    float *meterRing, *meterSlots[3];
    unsigned meterFront, meterBack;
    _Atomic(unsigned) meterMiddle;
    unsigned meterOffsets[CHANNELS], meterSampleCounts[CHANNELS], meterHop;
    FFTSetup fft;
    double spectrumNormalization;
    float window[FFT_SIZE], fftInput[FFT_SIZE];
    float real[FFT_SIZE / 2], imaginary[FFT_SIZE / 2], powers[FFT_SIZE / 2];
} Equalizer;
static const double frequencies[BANDS] = {31.25,62.5,125,250,500,1000,2000,4000,8000,16000};
static Parameters flat(void) {
    Parameters p = {.active = false};
    for (unsigned b = 0; b < BANDS; ++b) p.bands[b].b0 = 1;
    return p;
}
void *MacMixEQCreate(double sampleRate, uint32_t channels) {
    if (!isfinite(sampleRate) || sampleRate < 8000 || sampleRate > 768000 || channels == 0 || channels > CHANNELS) return NULL;
    Equalizer *eq = calloc(1, sizeof(*eq));
    if (!eq) return NULL;
    eq->sampleRate = sampleRate;
    eq->channels = channels;
    eq->fadeFrames = (uint32_t)(sampleRate * 0.04);
    eq->front = 0; eq->back = 2;
    atomic_init(&eq->middle, 1);
    atomic_init(&eq->settled, true);
    atomic_init(&eq->meterRequested, false);
    atomic_init(&eq->meterMiddle, 1);
    eq->meterFront = 0; eq->meterBack = 2;
    // Allocate before starting IO, even though capture/FFT remain off until visible.
    eq->meterRing = calloc(channels * FFT_SIZE, sizeof(float));
    for (unsigned i = 0; i < 3; ++i) eq->meterSlots[i] = calloc(channels * FFT_SIZE, sizeof(float));
    eq->fft = vDSP_create_fftsetup(FFT_LOG2, kFFTRadix2);
    if (!eq->meterRing || !eq->meterSlots[0] || !eq->meterSlots[1] || !eq->meterSlots[2] || !eq->fft) {
        MacMixEQDestroy(eq);
        return NULL;
    }
    vDSP_hann_window(eq->window, FFT_SIZE, vDSP_HANN_NORM);
    float windowSum = 0;
    vDSP_sve(eq->window, 1, &windowSum, FFT_SIZE);
    // Real vDSP FFT has a factor of two; 1/sum(window) restores sine peak dBFS.
    eq->spectrumNormalization = 1.0 / windowSum;
    eq->current.parameters = eq->next.parameters = flat();
    for (unsigned i = 0; i < 3; ++i) eq->slots[i] = flat();
    return eq;
}
static double boundedGain(double gain) {
    return isfinite(gain) ? fmax(-12, fmin(12, gain)) : 0;
}
static Coefficients peakCoefficients(double frequency, double gain, double q, double rate) {
    double a = pow(10, gain / 40), w = 2 * M_PI * frequency / rate;
    double alpha = sin(w) / (2 * q), a0 = 1 + alpha / a;
    return (Coefficients){(1 + alpha * a) / a0, -2 * cos(w) / a0,
        (1 - alpha * a) / a0, -2 * cos(w) / a0, (1 - alpha / a) / a0};
}
// Standard RBJ shelves, slope S = 1. These are MacMix's own tone-control choices,
// not a claim about Apple's unpublished AirPods filter frequencies.
static Coefficients shelfCoefficients(double frequency, double gain, bool high, double rate) {
    double a = pow(10, gain / 40), w = 2 * M_PI * frequency / rate;
    double c = cos(w), beta = sqrt(2 * a) * sin(w), sum = a + 1, difference = a - 1;
    if (high) {
        double denominator = sum - difference * c + beta;
        return (Coefficients){a * (sum + difference * c + beta) / denominator,
            -2 * a * (difference + sum * c) / denominator,
            a * (sum + difference * c - beta) / denominator,
            2 * (difference - sum * c) / denominator,
            (sum - difference * c - beta) / denominator};
    }
    double denominator = sum + difference * c + beta;
    return (Coefficients){a * (sum - difference * c + beta) / denominator,
        2 * a * (difference - sum * c) / denominator,
        a * (sum - difference * c - beta) / denominator,
        -2 * (difference + sum * c) / denominator,
        (sum + difference * c - beta) / denominator};
}
static Parameters toneParameters(const double *gains, double rate) {
    Parameters p = flat();
    double low = boundedGain(gains[0]), mid = boundedGain(gains[1]), high = boundedGain(gains[2]);
    if (fabs(low) >= 0.001) {
        p.bands[0] = shelfCoefficients(200, low, false, rate);
        p.activeIndices[p.activeCount++] = 0;
    }
    if (fabs(mid) >= 0.001) {
        p.bands[1] = peakCoefficients(1000, mid, 0.55, rate);
        p.activeIndices[p.activeCount++] = 1;
    }
    if (fabs(high) >= 0.001) {
        p.bands[2] = shelfCoefficients(fmin(4000, rate * 0.35), high, true, rate);
        p.activeIndices[p.activeCount++] = 2;
    }
    p.active = p.activeCount > 0;
    return p;
}
static void publishParameters(Equalizer *eq, Parameters p) {
    eq->slots[eq->back] = p;
    atomic_store_explicit(&eq->settled, false, memory_order_relaxed);
    eq->back = atomic_exchange_explicit(&eq->middle, eq->back | DIRTY, memory_order_acq_rel) & 3u;
}
void MacMixEQSetGains(void *context, const double *gains, bool enabled) {
    Equalizer *eq = context;
    if (!eq) return;
    Parameters p = flat();
    if (enabled && gains) for (unsigned b = 0; b < BANDS; ++b) {
        double gain = boundedGain(gains[b]);
        if (frequencies[b] >= eq->sampleRate * 0.45 || fabs(gain) < 0.001) continue;
        p.active = true;
        p.bands[b] = peakCoefficients(frequencies[b], gain, 1.4, eq->sampleRate);
        p.activeIndices[p.activeCount++] = (uint8_t)b;
    }
    publishParameters(eq, p);
}
void MacMixEQSetToneGains(void *context, const double *gains, bool enabled) {
    Equalizer *eq = context;
    if (eq) publishParameters(eq, enabled && gains ? toneParameters(gains, eq->sampleRate) : flat());
}
static double responseDB(Coefficients c, double frequency, double rate) {
    double w = 2 * M_PI * frequency / rate, c1 = cos(w), s1 = sin(w), c2 = cos(2*w), s2 = sin(2*w);
    double nr = c.b0 + c.b1*c1 + c.b2*c2, ni = c.b1*s1 + c.b2*s2;
    double dr = 1 + c.a1*c1 + c.a2*c2, di = c.a1*s1 + c.a2*s2;
    return 10 * log10(fmax(1e-24, (nr*nr + ni*ni) / (dr*dr + di*di)));
}
// Fit the ten graphic controls to the tone response. Merely switching views keeps
// the original tone filters; the fit avoids a large jump on the first fine edit.
// This bounded solver runs on the control/UI thread only.
void MacMixEQFitToneGains(const double *tones, double *gains) {
    if (!tones || !gains) return;
    const double rate = 48000;
    Parameters target = toneParameters(tones, rate);
    double desired[BANDS] = {0};
    for (unsigned row = 0; row < BANDS; ++row) {
        gains[row] = 0;
        for (unsigned b = 0; b < 3; ++b) desired[row] += responseDB(target.bands[b], frequencies[row], rate);
    }
    for (unsigned iteration = 0; iteration < 7; ++iteration) {
        double matrix[BANDS][BANDS + 1] = {0};
        for (unsigned row = 0; row < BANDS; ++row) {
            double actual = 0;
            for (unsigned b = 0; b < BANDS; ++b) {
                double value = responseDB(peakCoefficients(frequencies[b], gains[b], 1.4, rate), frequencies[row], rate);
                actual += value;
                matrix[row][b] = (responseDB(peakCoefficients(frequencies[b], gains[b] + 0.01, 1.4, rate), frequencies[row], rate) - value) / 0.01;
            }
            matrix[row][BANDS] = desired[row] - actual;
        }
        for (unsigned column = 0; column < BANDS; ++column) {
            unsigned pivot = column;
            for (unsigned row = column + 1; row < BANDS; ++row)
                if (fabs(matrix[row][column]) > fabs(matrix[pivot][column])) pivot = row;
            for (unsigned j = column; j <= BANDS; ++j) {
                double t = matrix[column][j]; matrix[column][j] = matrix[pivot][j]; matrix[pivot][j] = t;
            }
            if (fabs(matrix[column][column]) < 1e-8) return;
            double divisor = matrix[column][column];
            for (unsigned j = column; j <= BANDS; ++j) matrix[column][j] /= divisor;
            for (unsigned row = 0; row < BANDS; ++row) if (row != column) {
                double factor = matrix[row][column];
                for (unsigned j = column; j <= BANDS; ++j) matrix[row][j] -= factor * matrix[column][j];
            }
        }
        for (unsigned b = 0; b < BANDS; ++b) gains[b] = boundedGain(gains[b] + 0.8 * matrix[b][BANDS]);
    }
}
void MacMixEQBeginBlock(void *context) {
    Equalizer *eq = context;
    if (!eq) return;
    bool meterRequested = atomic_load_explicit(&eq->meterRequested, memory_order_relaxed);
    if (meterRequested && !eq->meterActive) {
        memset(eq->meterOffsets, 0, sizeof(eq->meterOffsets));
        memset(eq->meterSampleCounts, 0, sizeof(eq->meterSampleCounts));
        eq->meterHop = 0;
    }
    eq->meterActive = meterRequested;
    if (eq->transitioning) {
        bool done = true;
        for (unsigned ch = 0; ch < eq->channels; ++ch) done &= eq->progress[ch] >= eq->fadeFrames;
        if (!done) return;
        eq->current = eq->next;
        eq->transitioning = false;
    }
    if (atomic_load_explicit(&eq->middle, memory_order_acquire) & DIRTY) {
        eq->front = atomic_exchange_explicit(&eq->middle, eq->front, memory_order_acq_rel) & 3u;
        atomic_store_explicit(&eq->settled, false, memory_order_relaxed);
        eq->next.parameters = eq->slots[eq->front];
        // Preserve signal history when tuning. Rebuild transposed states for the
        // new coefficients instead of restarting every filter from silence.
        // Skipped flat bands are identity stages whose history matches the preceding stage output.
        for (unsigned ch = 0; ch < eq->channels; ++ch) {
            double prevY1 = eq->current.parameters.active ? eq->current.lastInput[ch][0] : 0;
            double prevY2 = eq->current.parameters.active ? eq->current.lastInput[ch][1] : 0;
            unsigned activePos = 0;
            for (unsigned b = 0; b < BANDS; ++b) {
                EQDelay d = {0};
                if (eq->current.parameters.active) {
                    bool wasActive = activePos < eq->current.parameters.activeCount
                        && eq->current.parameters.activeIndices[activePos] == b;
                    if (wasActive) {
                        d = eq->current.delays[ch][b];
                        prevY1 = d.y1;
                        prevY2 = d.y2;
                        activePos++;
                    } else {
                        d.x1 = prevY1; d.x2 = prevY2;
                        d.y1 = prevY1; d.y2 = prevY2;
                    }
                }
                Coefficients c = eq->next.parameters.bands[b];
                d.z1 = c.b1*d.x1 + c.b2*d.x2 - c.a1*d.y1 - c.a2*d.y2;
                d.z2 = c.b2*d.x1 - c.a2*d.y1;
                eq->next.delays[ch][b] = d;
            }
            eq->next.lastInput[ch][0] = eq->current.lastInput[ch][0];
            eq->next.lastInput[ch][1] = eq->current.lastInput[ch][1];
        }
        memset(eq->progress, 0, sizeof(eq->progress));
        eq->transitioning = true;
    } else {
        atomic_store_explicit(&eq->settled, true, memory_order_release);
    }
}
static double filter(Bank *bank, double sample, uint32_t channel) {
    if (!bank->parameters.active) return sample;
    bank->lastInput[channel][1] = bank->lastInput[channel][0];
    bank->lastInput[channel][0] = sample;
    double value = sample;
    const unsigned count = bank->parameters.activeCount;
    for (unsigned idx = 0; idx < count; ++idx) {
        const unsigned b = bank->parameters.activeIndices[idx];
        Coefficients c = bank->parameters.bands[b];
        EQDelay *d = &bank->delays[channel][b];
        double y = c.b0 * value + d->z1;
        d->z1 = c.b1 * value - c.a1 * y + d->z2;
        d->z2 = c.b2 * value - c.a2 * y;
        d->x2 = d->x1; d->x1 = value;
        d->y2 = d->y1; d->y1 = y;
        // Avoid denormal slowdowns during long silence.
        if (fabs(d->z1) < 1e-24) d->z1 = 0;
        if (fabs(d->z2) < 1e-24) d->z2 = 0;
        value = y;
    }
    return isfinite(value) ? value : 0;
}
static void filterBankStereoBlock(Bank *bank, double *samples, size_t frames) {
    if (!frames || !bank->parameters.active) return;
#if defined(__aarch64__)
    const float64x2_t zero = vdupq_n_f64(0.0);
    for (size_t frame = 0; frame < frames; ++frame) {
        float64x2_t x = vld1q_f64(samples + frame * 2);
        uint64x2_t finite = vceqq_f64(vsubq_f64(x, x), zero);
        vst1q_f64(samples + frame * 2, vbslq_f64(finite, x, zero));
    }
#else
    for (size_t i = 0; i < frames * 2; ++i) {
        if (!isfinite(samples[i])) samples[i] = 0;
    }
#endif
    if (frames >= 2) {
        bank->lastInput[0][1] = samples[(frames - 2) * 2];
        bank->lastInput[0][0] = samples[(frames - 1) * 2];
        bank->lastInput[1][1] = samples[(frames - 2) * 2 + 1];
        bank->lastInput[1][0] = samples[(frames - 1) * 2 + 1];
    } else {
        bank->lastInput[0][1] = bank->lastInput[0][0];
        bank->lastInput[0][0] = samples[0];
        bank->lastInput[1][1] = bank->lastInput[1][0];
        bank->lastInput[1][0] = samples[1];
    }
    const unsigned count = bank->parameters.activeCount;
    for (unsigned idx = 0; idx < count; ++idx) {
        const unsigned b = bank->parameters.activeIndices[idx];
        const Coefficients c = bank->parameters.bands[b];
        EQDelay *dL = &bank->delays[0][b];
        EQDelay *dR = &bank->delays[1][b];
        const double in1L = samples[(frames - 1) * 2];
        const double in1R = samples[(frames - 1) * 2 + 1];
        const double in2L = frames >= 2 ? samples[(frames - 2) * 2] : dL->x1;
        const double in2R = frames >= 2 ? samples[(frames - 2) * 2 + 1] : dR->x1;
        const double b0 = c.b0, b1 = c.b1, b2 = c.b2, a1 = c.a1, a2 = c.a2;
#if defined(__aarch64__)
        double z1Init[2] = {dL->z1, dR->z1};
        double z2Init[2] = {dL->z2, dR->z2};
        float64x2_t z1 = vld1q_f64(z1Init);
        float64x2_t z2 = vld1q_f64(z2Init);
        for (size_t frame = 0; frame < frames; ++frame) {
            float64x2_t x = vld1q_f64(samples + frame * 2);
            float64x2_t y = vfmaq_n_f64(z1, x, b0);
            z1 = vfmsq_n_f64(vfmaq_n_f64(z2, x, b1), y, a1);
            z2 = vfmsq_n_f64(vmulq_n_f64(x, b2), y, a2);
            vst1q_f64(samples + frame * 2, y);
        }
        double z1Out[2], z2Out[2];
        vst1q_f64(z1Out, z1);
        vst1q_f64(z2Out, z2);
        dL->z1 = fabs(z1Out[0]) < 1e-24 ? 0 : z1Out[0];
        dR->z1 = fabs(z1Out[1]) < 1e-24 ? 0 : z1Out[1];
        dL->z2 = fabs(z2Out[0]) < 1e-24 ? 0 : z2Out[0];
        dR->z2 = fabs(z2Out[1]) < 1e-24 ? 0 : z2Out[1];
#else
        double z1L = dL->z1, z2L = dL->z2;
        double z1R = dR->z1, z2R = dR->z2;
        for (size_t frame = 0; frame < frames; ++frame) {
            double xL = samples[frame * 2], xR = samples[frame * 2 + 1];
            double yL = b0 * xL + z1L;
            z1L = b1 * xL - a1 * yL + z2L;
            z2L = b2 * xL - a2 * yL;
            double yR = b0 * xR + z1R;
            z1R = b1 * xR - a1 * yR + z2R;
            z2R = b2 * xR - a2 * yR;
            samples[frame * 2] = yL;
            samples[frame * 2 + 1] = yR;
        }
        dL->z1 = fabs(z1L) < 1e-24 ? 0 : z1L;
        dR->z1 = fabs(z1R) < 1e-24 ? 0 : z1R;
        dL->z2 = fabs(z2L) < 1e-24 ? 0 : z2L;
        dR->z2 = fabs(z2R) < 1e-24 ? 0 : z2R;
#endif
        const double out1L = samples[(frames - 1) * 2];
        const double out1R = samples[(frames - 1) * 2 + 1];
        const double out2L = frames >= 2 ? samples[(frames - 2) * 2] : dL->y1;
        const double out2R = frames >= 2 ? samples[(frames - 2) * 2 + 1] : dR->y1;
        dL->x2 = in2L; dL->x1 = in1L; dL->y2 = out2L; dL->y1 = out1L;
        dR->x2 = in2R; dR->x1 = in1R; dR->y2 = out2R; dR->y1 = out1R;
    }
#if defined(__aarch64__)
    for (size_t frame = 0; frame < frames; ++frame) {
        float64x2_t y = vld1q_f64(samples + frame * 2);
        uint64x2_t finite = vceqq_f64(vsubq_f64(y, y), zero);
        vst1q_f64(samples + frame * 2, vbslq_f64(finite, y, zero));
    }
#else
    for (size_t i = 0; i < frames * 2; ++i) {
        if (!isfinite(samples[i])) samples[i] = 0;
    }
#endif
}
static void filterBankGeneralBlock(Bank *bank, double *samples, uint32_t channels, size_t frames) {
    if (!frames || !bank->parameters.active) return;
    for (size_t i = 0; i < frames * channels; ++i) {
        if (!isfinite(samples[i])) samples[i] = 0;
    }
    for (uint32_t ch = 0; ch < channels; ++ch) {
        if (frames >= 2) {
            bank->lastInput[ch][1] = samples[(frames - 2) * channels + ch];
            bank->lastInput[ch][0] = samples[(frames - 1) * channels + ch];
        } else {
            bank->lastInput[ch][1] = bank->lastInput[ch][0];
            bank->lastInput[ch][0] = samples[ch];
        }
    }
    const unsigned count = bank->parameters.activeCount;
    for (unsigned idx = 0; idx < count; ++idx) {
        const unsigned b = bank->parameters.activeIndices[idx];
        const Coefficients c = bank->parameters.bands[b];
        const double b0 = c.b0, b1 = c.b1, b2 = c.b2, a1 = c.a1, a2 = c.a2;
        for (uint32_t ch = 0; ch < channels; ++ch) {
            EQDelay *d = &bank->delays[ch][b];
            const double in1 = samples[(frames - 1) * channels + ch];
            const double in2 = frames >= 2 ? samples[(frames - 2) * channels + ch] : d->x1;
            double z1 = d->z1, z2 = d->z2;
            for (size_t frame = 0; frame < frames; ++frame) {
                double x = samples[frame * channels + ch];
                double y = b0 * x + z1;
                z1 = b1 * x - a1 * y + z2;
                z2 = b2 * x - a2 * y;
                samples[frame * channels + ch] = y;
            }
            d->z1 = fabs(z1) < 1e-24 ? 0 : z1;
            d->z2 = fabs(z2) < 1e-24 ? 0 : z2;
            const double out1 = samples[(frames - 1) * channels + ch];
            const double out2 = frames >= 2 ? samples[(frames - 2) * channels + ch] : d->y1;
            d->x2 = in2; d->x1 = in1; d->y2 = out2; d->y1 = out1;
        }
    }
    for (size_t i = 0; i < frames * channels; ++i) {
        if (!isfinite(samples[i])) samples[i] = 0;
    }
}
static double filteredSample(Equalizer *eq, double sample, uint32_t channel) {
    if (!isfinite(sample)) sample = 0;
    double value = filter(&eq->current, sample, channel);
    if (eq->transitioning) {
        uint32_t progress = eq->progress[channel];
        double mix = fmin(1, (double)progress / eq->fadeFrames);
        if (progress < eq->fadeFrames) eq->progress[channel]++;
        value = value * (1 - mix) + filter(&eq->next, sample, channel) * mix;
    }
    return value;
}
bool MacMixEQIsShaping(void *context) {
    Equalizer *eq = context;
    return eq && (eq->current.parameters.active || (eq->transitioning && eq->next.parameters.active));
}
// Tone only. Level safety (200% volume, boosted bands) is the volume chain's
// own limiter in MacMixAudioIOProc.c, which runs after this effect.
void MacMixEQProcessFrame(void *context, double *samples, uint32_t channels) {
    Equalizer *eq = context;
    if (!eq || !samples || channels != eq->channels) return;
    if (!eq->current.parameters.active && !eq->transitioning) {
        // Bit-transparent while flat or off.
        for (unsigned ch = 0; ch < channels; ++ch) if (!isfinite(samples[ch])) samples[ch] = 0;
        return;
    }
    for (unsigned ch = 0; ch < channels; ++ch) samples[ch] = filteredSample(eq, samples[ch], ch);
}
void MacMixEQProcessBlock(void *context, double *samples, uint32_t channels, size_t frames) {
    Equalizer *eq = context;
    if (!eq || !samples || !frames || channels != eq->channels) return;
    if (!eq->current.parameters.active && !eq->transitioning) {
        // Bit-transparent while flat or off.
        for (size_t i = 0; i < frames * channels; ++i) if (!isfinite(samples[i])) samples[i] = 0;
        return;
    }
    if (eq->transitioning) {
        for (size_t frame = 0; frame < frames; ++frame) {
            double *frameSamples = samples + frame * channels;
            for (unsigned ch = 0; ch < channels; ++ch) {
                frameSamples[ch] = filteredSample(eq, frameSamples[ch], ch);
            }
        }
        return;
    }
    if (channels == 2) {
        filterBankStereoBlock(&eq->current, samples, frames);
    } else {
        filterBankGeneralBlock(&eq->current, samples, channels, frames);
    }
}
// Scalar helper for mono/offline consumers.
double MacMixEQProcessSample(void *context, double sample, uint32_t channel) {
    Equalizer *eq = context;
    if (!eq || channel >= eq->channels) return sample;
    return filteredSample(eq, sample, channel);
}
bool MacMixEQIsSettled(void *context) {
    Equalizer *eq = context;
    return !eq || (atomic_load_explicit(&eq->settled, memory_order_acquire)
        && !(atomic_load_explicit(&eq->middle, memory_order_acquire) & DIRTY));
}
void MacMixEQSetMetering(void *context, bool enabled) {
    Equalizer *eq = context;
    if (!eq) return;
    bool wasEnabled = atomic_exchange_explicit(&eq->meterRequested, enabled, memory_order_relaxed);
    if (enabled && !wasEnabled && (atomic_load_explicit(&eq->meterMiddle, memory_order_acquire) & DIRTY)) {
        // Discard frames retained from the previous visible interval.
        eq->meterFront = atomic_exchange_explicit(&eq->meterMiddle, eq->meterFront, memory_order_acq_rel) & 3u;
    }
}
bool MacMixEQMeteringIsActive(void *context) {
    Equalizer *eq = context;
    return eq && eq->meterActive;
}
void MacMixEQObserveSample(void *context, double outputSample, uint32_t channel) {
    Equalizer *eq = context;
    if (!eq || !eq->meterActive || channel >= eq->channels) return;
    unsigned offset = eq->meterOffsets[channel];
    eq->meterRing[channel * FFT_SIZE + offset] = isfinite(outputSample) ? (float)outputSample : 0;
    eq->meterOffsets[channel] = (offset + 1) % FFT_SIZE;
    if (eq->meterSampleCounts[channel] < FFT_SIZE) eq->meterSampleCounts[channel]++;
    if (channel == 0) eq->meterHop++;
}
void MacMixEQEndBlock(void *context) {
    Equalizer *eq = context;
    if (!eq || !eq->meterActive || eq->meterHop < 512) return;
    for (unsigned ch = 0; ch < eq->channels; ++ch) {
        if (eq->meterSampleCounts[ch] < FFT_SIZE) return;
    }
    eq->meterHop = 0;
    for (unsigned ch = 0; ch < eq->channels; ++ch) {
        unsigned offset = eq->meterOffsets[ch];
        float *destination = eq->meterSlots[eq->meterBack] + ch * FFT_SIZE;
        const float *source = eq->meterRing + ch * FFT_SIZE;
        memcpy(destination, source + offset, (FFT_SIZE - offset) * sizeof(float));
        memcpy(destination + FFT_SIZE - offset, source, offset * sizeof(float));
    }
    eq->meterBack = atomic_exchange_explicit(&eq->meterMiddle, eq->meterBack | DIRTY, memory_order_acq_rel) & 3u;
}
bool MacMixEQCopySpectrum(void *context, float *bars, size_t count) {
    Equalizer *eq = context;
    if (!eq || !bars || count != SPECTRUM_BARS
        || !atomic_load_explicit(&eq->meterRequested, memory_order_relaxed)
        || !(atomic_load_explicit(&eq->meterMiddle, memory_order_acquire) & DIRTY)) return false;
    eq->meterFront = atomic_exchange_explicit(&eq->meterMiddle, eq->meterFront, memory_order_acq_rel) & 3u;
    memset(eq->powers, 0, sizeof(eq->powers));
    DSPSplitComplex spectrum = {eq->real, eq->imaginary};
    const double normalization = eq->spectrumNormalization;
    for (unsigned ch = 0; ch < eq->channels; ++ch) {
        const float *source = eq->meterSlots[eq->meterFront] + ch * FFT_SIZE;
        vDSP_vmul(source, 1, eq->window, 1, eq->fftInput, 1, FFT_SIZE);
        vDSP_ctoz((const DSPComplex *)eq->fftInput, 2, &spectrum, 1, FFT_SIZE / 2);
        vDSP_fft_zrip(eq->fft, &spectrum, 1, FFT_LOG2, FFT_FORWARD);
        for (unsigned bin = 1; bin < FFT_SIZE / 2; ++bin) {
            eq->powers[bin] += (eq->real[bin] * eq->real[bin] + eq->imaginary[bin] * eq->imaginary[bin]) / eq->channels;
        }
    }
    // Combine channel energy, not samples: opposite-phase stereo must still be visible.
    for (unsigned bar = 0; bar < SPECTRUM_BARS; ++bar) {
        double frequency = 32 * pow(500, (double)bar / (SPECTRUM_BARS - 1));
        if (frequency >= eq->sampleRate * 0.5) { bars[bar] = 0; continue; }
        double bin = frequency * FFT_SIZE / eq->sampleRate;
        double ratio = pow(500, 0.5 / (SPECTRUM_BARS - 1));
        float power = 0;
        if (bin * (ratio - 1 / ratio) < 1) {
            // Interpolate narrow bands instead of duplicating the same peak bin.
            unsigned lower = (unsigned)fmax(1, fmin(FFT_SIZE / 2 - 2, floor(bin)));
            double fraction = fmax(0, fmin(1, bin - lower));
            power = eq->powers[lower] * (1 - fraction) + eq->powers[lower + 1] * fraction;
        } else {
            unsigned lo = (unsigned)fmax(1, ceil(bin / ratio));
            unsigned hi = (unsigned)fmin(FFT_SIZE / 2 - 1, floor(bin * ratio));
            for (unsigned i = lo; i <= hi; ++i) power = fmaxf(power, eq->powers[i]);
        }
        double amplitude = sqrt(power) * normalization;
        double decibels = 20 * log10(fmax(1e-12, amplitude));
        bars[bar] = (float)fmax(0, fmin(1, (decibels + 72) / 72));
    }
    return true;
}
void MacMixEQDestroy(void *context) {
    Equalizer *eq = context;
    if (!eq) return;
    if (eq->fft) vDSP_destroy_fftsetup(eq->fft);
    free(eq->meterRing);
    for (unsigned i = 0; i < 3; ++i) free(eq->meterSlots[i]);
    free(eq);
}
