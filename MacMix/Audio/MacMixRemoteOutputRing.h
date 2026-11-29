#ifndef MacMixRemoteOutputRing_h
#define MacMixRemoteOutputRing_h

// Shared-memory ring that carries a mixer graph's rendered output from the app
// to the MacMixAudioOutput helper, which plays it.
//
// macOS treats one process that both captures (a process tap) and plays as a
// call, and that ranks above media on another device, so AirPods would never
// switch to an iPhone while MacMix processes any app. With playback in a
// separate process each side ranks as ordinary capture or playback.
//
// The app's aggregate keeps the output device as its clock with its output
// streams turned off, and the helper's mirror aggregate has the same
// subdevices, so both IO cycles run on one clock and the ring never drifts.
// One producer (the app's IOProc) and one consumer (the helper's IOProc).

#include "MacMixAudioOutputProtocol.h"

#include <CoreAudio/AudioHardware.h>
#include <CoreAudio/CoreAudioTypes.h>
#include <stdlib.h>
#include <stdatomic.h>
#include <stdbool.h>
#include <stddef.h>
#include <stdint.h>
#include <string.h>

#define MACMIX_REMOTE_RING_MAGIC 0x4F524D4Du /* "MMRO" */
#define MACMIX_REMOTE_RING_VERSION 1u
#define MACMIX_REMOTE_RING_MAX_BUFFERS 64u
#define MACMIX_REMOTE_RING_CAPACITY_FRAMES 8192u

_Static_assert((MACMIX_REMOTE_RING_CAPACITY_FRAMES & (MACMIX_REMOTE_RING_CAPACITY_FRAMES - 1)) == 0,
    "The ring capacity must be a power of two");
_Static_assert(ATOMIC_LLONG_LOCK_FREE == 2, "The ring requires lock-free 64-bit atomics");

typedef struct {
    uint32_t magic;
    uint32_t version;
    uint32_t bufferCount;
    uint32_t capacityFrames;
    uint64_t mappingSize;
    uint32_t bytesPerFrame[MACMIX_REMOTE_RING_MAX_BUFFERS];
    uint32_t channels[MACMIX_REMOTE_RING_MAX_BUFFERS];
    uint64_t dataOffset[MACMIX_REMOTE_RING_MAX_BUFFERS];

    // Producer side.
    _Alignas(64) _Atomic(uint64_t) writeFrame;
    _Atomic(uint32_t) producerBlockFrames;
    _Atomic(uint64_t) overruns;
    _Atomic(uint64_t) producerLayoutMismatches;

    // Consumer side.
    _Alignas(64) _Atomic(uint64_t) readFrame;
    _Atomic(uint32_t) consumerBlockFrames;
    _Atomic(uint32_t) consumerPrimed;
    _Atomic(uint64_t) consumerCycles;
    _Atomic(uint64_t) underruns;
    _Atomic(uint64_t) resyncs;
    _Atomic(uint64_t) consumerLayoutMismatches;
    // Set by the helper when its mirror IO stops abnormally.
    _Atomic(uint32_t) consumerFailed;
} MacMixRemoteRingHeader;

static inline size_t MacMixRemoteRingHeaderSize(void) {
    return (sizeof(MacMixRemoteRingHeader) + 63u) & ~(size_t)63u;
}

/// Lays out a ring in `memory` (at least MacMixRemoteRingMappingSize bytes).
static inline uint64_t MacMixRemoteRingMappingSize(uint32_t bufferCount, const uint32_t *bytesPerFrame) {
    uint64_t size = MacMixRemoteRingHeaderSize();
    for (uint32_t i = 0; i < bufferCount; ++i) {
        size += ((uint64_t)bytesPerFrame[i] * MACMIX_REMOTE_RING_CAPACITY_FRAMES + 63u) & ~(uint64_t)63u;
    }
    return size;
}

static inline bool MacMixRemoteRingInitialize(void *memory, uint64_t mappingSize, uint32_t bufferCount,
                                              const uint32_t *bytesPerFrame, const uint32_t *channels) {
    if (!memory || bufferCount == 0 || bufferCount > MACMIX_REMOTE_RING_MAX_BUFFERS) return false;
    for (uint32_t i = 0; i < bufferCount; ++i) {
        if (bytesPerFrame[i] == 0 || bytesPerFrame[i] > 4096u || channels[i] == 0) return false;
    }
    if (mappingSize < MacMixRemoteRingMappingSize(bufferCount, bytesPerFrame)) return false;
    memset(memory, 0, MacMixRemoteRingHeaderSize());
    MacMixRemoteRingHeader *ring = memory;
    ring->bufferCount = bufferCount;
    ring->capacityFrames = MACMIX_REMOTE_RING_CAPACITY_FRAMES;
    ring->mappingSize = mappingSize;
    uint64_t offset = MacMixRemoteRingHeaderSize();
    for (uint32_t i = 0; i < bufferCount; ++i) {
        ring->bytesPerFrame[i] = bytesPerFrame[i];
        ring->channels[i] = channels[i];
        ring->dataOffset[i] = offset;
        offset += ((uint64_t)bytesPerFrame[i] * MACMIX_REMOTE_RING_CAPACITY_FRAMES + 63u) & ~(uint64_t)63u;
    }
    ring->version = MACMIX_REMOTE_RING_VERSION;
    atomic_thread_fence(memory_order_release);
    ring->magic = MACMIX_REMOTE_RING_MAGIC;
    return true;
}

/// Validates a mapping received from the other process before any IO uses it.
static inline bool MacMixRemoteRingIsValid(const void *memory, uint64_t mappingSize) {
    const MacMixRemoteRingHeader *ring = memory;
    if (!ring || mappingSize < MacMixRemoteRingHeaderSize()) return false;
    if (ring->magic != MACMIX_REMOTE_RING_MAGIC || ring->version != MACMIX_REMOTE_RING_VERSION) return false;
    if (ring->capacityFrames != MACMIX_REMOTE_RING_CAPACITY_FRAMES || ring->mappingSize != mappingSize) return false;
    if (ring->bufferCount == 0 || ring->bufferCount > MACMIX_REMOTE_RING_MAX_BUFFERS) return false;
    for (uint32_t i = 0; i < ring->bufferCount; ++i) {
        if (ring->bytesPerFrame[i] == 0 || ring->bytesPerFrame[i] > 4096u || ring->channels[i] == 0) return false;
        uint64_t end = ring->dataOffset[i] + (uint64_t)ring->bytesPerFrame[i] * ring->capacityFrames;
        if (ring->dataOffset[i] < MacMixRemoteRingHeaderSize() || end > mappingSize) return false;
    }
    return true;
}

static inline uint8_t *MacMixRemoteRingData(MacMixRemoteRingHeader *ring, uint32_t buffer) {
    return (uint8_t *)ring + ring->dataOffset[buffer];
}

/// Frames in one IO cycle of `list`, or 0 when its layout differs from the ring's.
static inline uint32_t MacMixRemoteRingFramesInList(const MacMixRemoteRingHeader *ring, const AudioBufferList *list) {
    if (!list || list->mNumberBuffers != ring->bufferCount) return 0;
    uint32_t frames = list->mBuffers[0].mDataByteSize / ring->bytesPerFrame[0];
    if (frames == 0 || frames > ring->capacityFrames / 2) return 0;
    for (uint32_t i = 0; i < ring->bufferCount; ++i) {
        const AudioBuffer *buffer = &list->mBuffers[i];
        if (buffer->mNumberChannels != ring->channels[i]
            || buffer->mDataByteSize < frames * ring->bytesPerFrame[i]) return 0;
    }
    return frames;
}

/// Realtime-safe. Buffers with no data are carried as silence.
static inline bool MacMixRemoteRingWrite(MacMixRemoteRingHeader *ring, const AudioBufferList *list) {
    const uint32_t frames = MacMixRemoteRingFramesInList(ring, list);
    if (frames == 0) {
        atomic_fetch_add_explicit(&ring->producerLayoutMismatches, 1, memory_order_relaxed);
        return false;
    }
    const uint64_t write = atomic_load_explicit(&ring->writeFrame, memory_order_relaxed);
    const uint64_t read = atomic_load_explicit(&ring->readFrame, memory_order_acquire);
    atomic_store_explicit(&ring->producerBlockFrames, frames, memory_order_relaxed);
    if (write - read + frames > ring->capacityFrames) {
        // The consumer is not running yet (or stalled). It skips to the newest
        // frames when it primes, so dropping here never plays stale audio late.
        atomic_fetch_add_explicit(&ring->overruns, 1, memory_order_relaxed);
        return false;
    }
    const uint32_t mask = ring->capacityFrames - 1;
    const uint32_t start = (uint32_t)(write & mask);
    const uint32_t first = frames < ring->capacityFrames - start ? frames : ring->capacityFrames - start;
    for (uint32_t i = 0; i < ring->bufferCount; ++i) {
        const uint32_t bpf = ring->bytesPerFrame[i];
        uint8_t *data = MacMixRemoteRingData(ring, i);
        const uint8_t *source = list->mBuffers[i].mData;
        if (source) {
            memcpy(data + (size_t)start * bpf, source, (size_t)first * bpf);
            if (first < frames) memcpy(data, source + (size_t)first * bpf, (size_t)(frames - first) * bpf);
        } else {
            memset(data + (size_t)start * bpf, 0, (size_t)first * bpf);
            if (first < frames) memset(data, 0, (size_t)(frames - first) * bpf);
        }
    }
    atomic_store_explicit(&ring->writeFrame, write + frames, memory_order_release);
    return true;
}

/// Realtime-safe. Always fills `list` (silence while priming or on underrun).
static inline bool MacMixRemoteRingRead(MacMixRemoteRingHeader *ring, AudioBufferList *list) {
    for (uint32_t i = 0; list && i < list->mNumberBuffers; ++i) {
        if (list->mBuffers[i].mData) memset(list->mBuffers[i].mData, 0, list->mBuffers[i].mDataByteSize);
    }
    const uint32_t frames = MacMixRemoteRingFramesInList(ring, list);
    if (frames == 0) {
        atomic_fetch_add_explicit(&ring->consumerLayoutMismatches, 1, memory_order_relaxed);
        return false;
    }
    atomic_store_explicit(&ring->consumerBlockFrames, frames, memory_order_relaxed);
    atomic_fetch_add_explicit(&ring->consumerCycles, 1, memory_order_relaxed);
    const uint32_t producerFrames = atomic_load_explicit(&ring->producerBlockFrames, memory_order_relaxed);
    if (producerFrames == 0) return false;
    // Both IO cycles share one clock but not one phase: one block of each
    // side keeps the consumer behind the producer without drifting.
    const uint64_t target = (uint64_t)producerFrames + frames;
    const uint64_t write = atomic_load_explicit(&ring->writeFrame, memory_order_acquire);
    uint64_t read = atomic_load_explicit(&ring->readFrame, memory_order_relaxed);
    if (!atomic_load_explicit(&ring->consumerPrimed, memory_order_relaxed)) {
        if (write - read < target) return false;
        read = write - target;
        atomic_store_explicit(&ring->consumerPrimed, 1, memory_order_relaxed);
    }
    const uint64_t available = write - read;
    if (available < frames) {
        atomic_fetch_add_explicit(&ring->underruns, 1, memory_order_relaxed);
        atomic_store_explicit(&ring->consumerPrimed, 0, memory_order_relaxed);
        atomic_store_explicit(&ring->readFrame, read, memory_order_release);
        return false;
    }
    const uint64_t slack = 2 * (uint64_t)(producerFrames > frames ? producerFrames : frames);
    if (available > target + slack) {
        // After a stall: drop the backlog instead of adding latency for good.
        atomic_fetch_add_explicit(&ring->resyncs, 1, memory_order_relaxed);
        read = write - target;
    }
    const uint32_t mask = ring->capacityFrames - 1;
    const uint32_t start = (uint32_t)(read & mask);
    const uint32_t first = frames < ring->capacityFrames - start ? frames : ring->capacityFrames - start;
    for (uint32_t i = 0; i < ring->bufferCount; ++i) {
        uint8_t *destination = list->mBuffers[i].mData;
        if (!destination) continue;
        const uint32_t bpf = ring->bytesPerFrame[i];
        const uint8_t *data = MacMixRemoteRingData(ring, i);
        memcpy(destination, data + (size_t)start * bpf, (size_t)first * bpf);
        if (first < frames) memcpy(destination + (size_t)first * bpf, data, (size_t)(frames - first) * bpf);
    }
    atomic_store_explicit(&ring->readFrame, read + frames, memory_order_release);
    return true;
}

/// The IOProc buffer layout of a device's output streams: one buffer per
/// interleaved stream, one per channel of a non-interleaved stream, in the
/// virtual (client) format HAL hands IOProcs. Both processes read it from
/// their own aggregate, and the helper only plays when the two agree.
static inline bool MacMixReadOutputBufferLayout(AudioObjectID device, uint32_t *count,
                                                uint32_t bytesPerFrame[MACMIX_REMOTE_RING_MAX_BUFFERS],
                                                uint32_t channels[MACMIX_REMOTE_RING_MAX_BUFFERS]) {
    *count = 0;
    AudioObjectPropertyAddress address = { kAudioDevicePropertyStreams, kAudioObjectPropertyScopeOutput,
        kAudioObjectPropertyElementMain };
    UInt32 size = 0;
    if (AudioObjectGetPropertyDataSize(device, &address, 0, NULL, &size) != noErr || size == 0) return false;
    UInt32 streamCount = size / sizeof(AudioObjectID);
    if (streamCount > MACMIX_REMOTE_RING_MAX_BUFFERS) return false;
    AudioObjectID streams[MACMIX_REMOTE_RING_MAX_BUFFERS];
    if (AudioObjectGetPropertyData(device, &address, 0, NULL, &size, streams) != noErr) return false;
    streamCount = size / sizeof(AudioObjectID);
    for (UInt32 s = 0; s < streamCount; ++s) {
        AudioStreamBasicDescription format = {0};
        AudioObjectPropertyAddress formatAddress = { kAudioStreamPropertyVirtualFormat,
            kAudioObjectPropertyScopeGlobal, kAudioObjectPropertyElementMain };
        UInt32 formatSize = sizeof(format);
        if (AudioObjectGetPropertyData(streams[s], &formatAddress, 0, NULL, &formatSize, &format) != noErr
            || format.mChannelsPerFrame == 0 || format.mBytesPerFrame == 0) return false;
        const bool nonInterleaved = (format.mFormatFlags & kAudioFormatFlagIsNonInterleaved) != 0;
        const UInt32 buffers = nonInterleaved ? format.mChannelsPerFrame : 1;
        if (*count + buffers > MACMIX_REMOTE_RING_MAX_BUFFERS) return false;
        for (UInt32 b = 0; b < buffers; ++b) {
            bytesPerFrame[*count] = format.mBytesPerFrame;
            channels[*count] = nonInterleaved ? 1 : format.mChannelsPerFrame;
            *count += 1;
        }
    }
    // Cross-check against the buffer list HAL reports for IOProcs.
    AudioObjectPropertyAddress configuration = { kAudioDevicePropertyStreamConfiguration,
        kAudioObjectPropertyScopeOutput, kAudioObjectPropertyElementMain };
    if (AudioObjectGetPropertyDataSize(device, &configuration, 0, NULL, &size) != noErr || size == 0) return false;
    AudioBufferList *list = malloc(size);
    if (!list) return false;
    bool matches = AudioObjectGetPropertyData(device, &configuration, 0, NULL, &size, list) == noErr
        && list->mNumberBuffers == *count;
    for (UInt32 b = 0; matches && b < list->mNumberBuffers; ++b) {
        matches = list->mBuffers[b].mNumberChannels == channels[b];
    }
    free(list);
    return matches && *count > 0;
}

#endif /* MacMixRemoteOutputRing_h */
