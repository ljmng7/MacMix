// Ring tests need nothing. The helper tests start MacMixAudioOutput (path in
// argv[1]) and play silence through the default output for about a second;
// set MACMIX_SKIP_DEVICE_TESTS=1 to skip them on machines without audio output.
#include "MacMixAudioIOProc.h"
#include "MacMixRemoteOutput.h"
#include "MacMixRemoteOutputRing.h"

#include <CoreAudio/CoreAudio.h>
#include <CoreFoundation/CoreFoundation.h>
#include <assert.h>
#include <signal.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <sys/wait.h>
#include <unistd.h>

#define CHECK(condition) do { if (!(condition)) { \
    fprintf(stderr, "FAIL %s:%d: %s\n", __FILE__, __LINE__, #condition); exit(1); } } while (0)

// Two buffers: interleaved stereo float and mono float.
static const uint32_t kBytesPerFrame[2] = { 8, 4 };
static const uint32_t kChannels[2] = { 2, 1 };

typedef struct {
    AudioBufferList *list;
    float *stereo;
    float *mono;
} TestList;

static TestList makeList(uint32_t frames) {
    TestList t;
    t.list = calloc(1, offsetof(AudioBufferList, mBuffers) + 2 * sizeof(AudioBuffer));
    t.stereo = calloc(frames * 2, sizeof(float));
    t.mono = calloc(frames, sizeof(float));
    t.list->mNumberBuffers = 2;
    t.list->mBuffers[0] = (AudioBuffer){ 2, frames * 8, t.stereo };
    t.list->mBuffers[1] = (AudioBuffer){ 1, frames * 4, t.mono };
    return t;
}

static void freeList(TestList t) { free(t.list); free(t.stereo); free(t.mono); }

static MacMixRemoteRingHeader *makeRing(void **memory, uint64_t *size) {
    *size = MacMixRemoteRingMappingSize(2, kBytesPerFrame);
    *memory = calloc(1, *size);
    CHECK(MacMixRemoteRingInitialize(*memory, *size, 2, kBytesPerFrame, kChannels));
    CHECK(MacMixRemoteRingIsValid(*memory, *size));
    return *memory;
}

// Writes a ramp continuing from *next: stereo L = n, R = -n, mono = n + 0.5.
static bool produce(MacMixRemoteRingHeader *ring, TestList t, uint32_t frames, float *next) {
    t.list->mBuffers[0].mDataByteSize = frames * 8;
    t.list->mBuffers[1].mDataByteSize = frames * 4;
    for (uint32_t i = 0; i < frames; ++i) {
        float n = *next + (float)i;
        t.stereo[i * 2] = n; t.stereo[i * 2 + 1] = -n; t.mono[i] = n + 0.5f;
    }
    bool written = MacMixRemoteRingWrite(ring, t.list);
    if (written) *next += (float)frames;
    return written;
}

static bool consume(MacMixRemoteRingHeader *ring, TestList t, uint32_t frames) {
    t.list->mBuffers[0].mDataByteSize = frames * 8;
    t.list->mBuffers[1].mDataByteSize = frames * 4;
    return MacMixRemoteRingRead(ring, t.list);
}

static void checkRamp(TestList t, uint32_t frames, float first) {
    for (uint32_t i = 0; i < frames; ++i) {
        float n = first + (float)i;
        CHECK(t.stereo[i * 2] == n && t.stereo[i * 2 + 1] == -n && t.mono[i] == n + 0.5f);
    }
}

static void checkSilent(TestList t, uint32_t frames) {
    for (uint32_t i = 0; i < frames; ++i) CHECK(t.stereo[i * 2] == 0 && t.stereo[i * 2 + 1] == 0 && t.mono[i] == 0);
}

static void ringTests(void) {
    void *memory; uint64_t size;
    MacMixRemoteRingHeader *ring = makeRing(&memory, &size);
    TestList in = makeList(4096), out = makeList(4096);
    float next = 0;

    // Nothing produced yet: silence, not primed.
    out.stereo[0] = 9;
    CHECK(!consume(ring, out, 512));
    checkSilent(out, 512);

    // Primes once one block of each side is buffered, then stays continuous
    // across many wraps of the 8192-frame ring.
    CHECK(produce(ring, in, 512, &next));
    CHECK(!consume(ring, out, 512));
    CHECK(produce(ring, in, 512, &next));
    float expected = 0;
    for (int cycle = 0; cycle < 200; ++cycle) {
        CHECK(consume(ring, out, 512));
        checkRamp(out, 512, expected);
        expected += 512;
        CHECK(produce(ring, in, 512, &next));
    }
    CHECK(atomic_load(&ring->underruns) == 0 && atomic_load(&ring->resyncs) == 0);

    // A stalled producer: the buffered block plays, then silence and an underrun.
    CHECK(consume(ring, out, 512));
    checkRamp(out, 512, expected);
    expected += 512;
    CHECK(consume(ring, out, 512));
    checkRamp(out, 512, expected);
    expected += 512;
    CHECK(!consume(ring, out, 512));
    checkSilent(out, 512);
    CHECK(atomic_load(&ring->underruns) == 1 && atomic_load(&ring->consumerPrimed) == 0);

    // Re-primes behind the newest frames once the producer resumes.
    CHECK(produce(ring, in, 512, &next));
    CHECK(!consume(ring, out, 512));
    CHECK(produce(ring, in, 512, &next));
    CHECK(consume(ring, out, 512));
    checkRamp(out, 512, next - 1024);

    // A consumer stall builds a backlog; it is dropped, keeping latency bounded.
    for (int i = 0; i < 8; ++i) CHECK(produce(ring, in, 512, &next));
    CHECK(consume(ring, out, 512));
    CHECK(atomic_load(&ring->resyncs) == 1);
    checkRamp(out, 512, next - 1024);

    // Producer far ahead of a consumer that never runs: drops new blocks.
    uint64_t overruns = atomic_load(&ring->overruns);
    int written = 0;
    while (produce(ring, in, 512, &next)) ++written;
    CHECK(written < 32 && atomic_load(&ring->overruns) == overruns + 1);
    CHECK(consume(ring, out, 512));
    CHECK(atomic_load(&ring->resyncs) == 2);
    checkRamp(out, 512, next - 1024);

    // A wrong layout is refused on both sides.
    out.list->mBuffers[1].mNumberChannels = 2;
    CHECK(!consume(ring, out, 512));
    CHECK(atomic_load(&ring->consumerLayoutMismatches) == 1);
    out.list->mBuffers[1].mNumberChannels = 1;
    in.list->mNumberBuffers = 1;
    CHECK(!MacMixRemoteRingWrite(ring, in.list));
    CHECK(atomic_load(&ring->producerLayoutMismatches) == 1);
    in.list->mNumberBuffers = 2;
    free(memory);

    // Different block sizes on each side stay continuous.
    ring = makeRing(&memory, &size);
    next = 0;
    CHECK(produce(ring, in, 480, &next));
    CHECK(produce(ring, in, 480, &next));
    CHECK(consume(ring, out, 256));
    expected = next - (480 + 256);
    checkRamp(out, 256, expected);
    expected += 256;
    uint64_t producedBlocks = 2;
    for (uint64_t cycle = 1; cycle < 3000; ++cycle) {
        // Interleave as two IO cycles on one clock would: a 480-frame block
        // whenever the producer's timeline passes the consumer's.
        while (producedBlocks * 480 <= (cycle + 1) * 256 + 480) {
            CHECK(produce(ring, in, 480, &next));
            ++producedBlocks;
        }
        CHECK(consume(ring, out, 256));
        checkRamp(out, 256, expected);
        expected += 256;
    }
    CHECK(atomic_load(&ring->underruns) == 0);

    // A received mapping is validated before use.
    CHECK(!MacMixRemoteRingIsValid(memory, size - 64));
    ring->dataOffset[1] = size;
    CHECK(!MacMixRemoteRingIsValid(memory, size));
    ring->magic = 0;
    CHECK(!MacMixRemoteRingIsValid(memory, size));
    free(memory);
    freeList(in); freeList(out);
    printf("ring tests passed\n");
}

static CFStringRef defaultOutputUID(void) {
    AudioObjectPropertyAddress address = { kAudioHardwarePropertyDefaultOutputDevice,
        kAudioObjectPropertyScopeGlobal, kAudioObjectPropertyElementMain };
    AudioObjectID device = 0; UInt32 size = sizeof(device);
    if (AudioObjectGetPropertyData(kAudioObjectSystemObject, &address, 0, NULL, &size, &device) != noErr
        || device == kAudioObjectUnknown) return NULL;
    CFStringRef uid = NULL; size = sizeof(uid);
    address.mSelector = kAudioDevicePropertyDeviceUID;
    if (AudioObjectGetPropertyData(device, &address, 0, NULL, &size, &uid) != noErr) return NULL;
    return uid;
}

static CFDictionaryRef aggregateDescription(CFStringRef outputUID, const char *name) {
    CFMutableDictionaryRef description = CFDictionaryCreateMutable(NULL, 0,
        &kCFTypeDictionaryKeyCallBacks, &kCFTypeDictionaryValueCallBacks);
    CFStringRef nameString = CFStringCreateWithCString(NULL, name, kCFStringEncodingUTF8);
    CFUUIDRef uuid = CFUUIDCreate(NULL);
    CFStringRef uuidString = CFUUIDCreateString(NULL, uuid);
    CFStringRef uid = CFStringCreateWithFormat(NULL, NULL, CFSTR("MacMix.Test.%@"), uuidString);
    CFDictionarySetValue(description, CFSTR(kAudioAggregateDeviceNameKey), nameString);
    CFDictionarySetValue(description, CFSTR(kAudioAggregateDeviceUIDKey), uid);
    CFDictionarySetValue(description, CFSTR(kAudioAggregateDeviceIsPrivateKey), kCFBooleanTrue);
    CFDictionarySetValue(description, CFSTR(kAudioAggregateDeviceMainSubDeviceKey), outputUID);
    const void *keys[] = { CFSTR(kAudioSubDeviceUIDKey) };
    const void *values[] = { outputUID };
    CFDictionaryRef subdevice = CFDictionaryCreate(NULL, keys, values, 1,
        &kCFTypeDictionaryKeyCallBacks, &kCFTypeDictionaryValueCallBacks);
    CFArrayRef subdevices = CFArrayCreate(NULL, (const void **)&subdevice, 1, &kCFTypeArrayCallBacks);
    CFDictionarySetValue(description, CFSTR(kAudioAggregateDeviceSubDeviceListKey), subdevices);
    CFRelease(subdevices); CFRelease(subdevice); CFRelease(uid); CFRelease(uuidString);
    CFRelease(uuid); CFRelease(nameString);
    return description;
}

static void helperTests(const char *helperPath) {
    if (getenv("MACMIX_SKIP_DEVICE_TESTS")) { printf("helper tests skipped\n"); return; }
    CFStringRef outputUID = defaultOutputUID();
    if (!outputUID) { printf("helper tests skipped: no default output device\n"); return; }

    pid_t pid = 0;
    int control = MacMixAudioOutputHelperSpawn(helperPath, &pid);
    CHECK(control >= 0 && pid > 0);

    // The producer side: an aggregate on the default output with its output
    // streams turned off, rendering (silent) mixer output into the ring.
    CFDictionaryRef producerDescription = aggregateDescription(outputUID, "MacMix Test Producer");
    AudioObjectID aggregate = 0;
    CHECK(AudioHardwareCreateAggregateDevice(producerDescription, &aggregate) == noErr);
    CFRelease(producerDescription);
    usleep(200000);
    MacMixAudioTapConfiguration configuration = {0};
    configuration.format.mSampleRate = 48000;
    configuration.format.mFormatID = kAudioFormatLinearPCM;
    configuration.format.mFormatFlags = kAudioFormatFlagIsFloat | kAudioFormatFlagIsPacked;
    configuration.format.mChannelsPerFrame = 2;
    configuration.format.mBitsPerChannel = 32;
    configuration.format.mBytesPerFrame = 8;
    configuration.format.mFramesPerPacket = 1;
    configuration.format.mBytesPerPacket = 8;
    configuration.inputBufferCount = 1;
    configuration.initialGain = 1;
    configuration.targetGain = 1;
    uint32_t outputIndex = 0;
    MacMixAudioIOContextRef audio = MacMixAudioIOContextCreate(&configuration, 1, &outputIndex, 1);
    CHECK(audio);
    int descriptor = -1; uint64_t mappingSize = 0;
    MacMixRemoteOutputRef output = MacMixRemoteOutputCreate(aggregate, audio, &descriptor, &mappingSize);
    CHECK(output && descriptor >= 0 && mappingSize > 0);
    MacMixAudioIOContextDestroy(audio);  // the remote output keeps its own reference

    // Requests the helper must refuse.
    CHECK(MacMixAudioOutputHelperRequest(control, MacMixAudioOutputOpCreate, 7, "x", 1, -1, mappingSize, 2)
          == MacMixAudioOutputStatusBadRing);
    CHECK(MacMixAudioOutputHelperRequest(control, MacMixAudioOutputOpCreate, 7, "not a plist", 11,
                                         descriptor, mappingSize, 2) == MacMixAudioOutputStatusBadRequest);
    CHECK(MacMixAudioOutputHelperRequest(control, MacMixAudioOutputOpDestroy, 99, NULL, 0, -1, 0, 2)
          == MacMixAudioOutputStatusUnknownMirror);

    CFDictionaryRef mirrorDescription = aggregateDescription(outputUID, "MacMix Test Mirror");
    CFDataRef payload = CFPropertyListCreateData(NULL, mirrorDescription, kCFPropertyListBinaryFormat_v1_0, 0, NULL);
    CFRelease(mirrorDescription);
    CHECK(payload);
    int32_t status = MacMixAudioOutputHelperRequest(control, MacMixAudioOutputOpCreate, 1,
        CFDataGetBytePtr(payload), (uint32_t)CFDataGetLength(payload), descriptor, mappingSize, 3);
    CFRelease(payload);
    close(descriptor);
    CHECK(status == MacMixAudioOutputStatusOK);

    AudioDeviceIOProcID ioProc = NULL;
    CHECK(AudioDeviceCreateIOProcID(aggregate, MacMixRemoteOutputIOProc, output, &ioProc) == noErr && ioProc);
    CHECK(MacMixAudioDisableOutputs(aggregate, ioProc) == noErr);
    CHECK(AudioDeviceStart(aggregate, ioProc) == noErr);
    sleep(1);
    MacMixRemoteOutputStatistics first = MacMixRemoteOutputGetStatistics(output);
    sleep(1);
    MacMixRemoteOutputStatistics second = MacMixRemoteOutputGetStatistics(output);
    AudioDeviceStop(aggregate, ioProc);
    AudioDeviceDestroyIOProcID(aggregate, ioProc);
    printf("helper: produced=%llu consumed=%llu cycles=%llu underruns=%llu overruns=%llu resyncs=%llu mismatches=%llu\n",
           second.producedFrames, second.consumedFrames, second.consumerCycles, second.underruns,
           second.overruns, second.resyncs, second.layoutMismatches);
    CHECK(second.layoutMismatches == 0 && !second.consumerFailed);
    CHECK(second.producedFrames > first.producedFrames && second.consumedFrames > first.consumedFrames);
    // One clock: over the second second nothing drifts, underruns or resyncs.
    CHECK(second.underruns == first.underruns && second.resyncs == first.resyncs);
    CHECK(second.producedFrames - second.consumedFrames <= 4096);

    CHECK(MacMixAudioOutputHelperRequest(control, MacMixAudioOutputOpDestroy, 1, NULL, 0, -1, 0, 2)
          == MacMixAudioOutputStatusOK);
    MacMixRemoteOutputDestroy(output);
    AudioHardwareDestroyAggregateDevice(aggregate);

    // Closing the socket (the app quitting) ends the helper.
    close(control);
    int exitStatus = -1;
    for (int i = 0; i < 100 && waitpid(pid, &exitStatus, WNOHANG) == 0; ++i) usleep(20000);
    CHECK(WIFEXITED(exitStatus) && WEXITSTATUS(exitStatus) == 0);
    CFRelease(outputUID);
    printf("helper tests passed\n");
}

int main(int argc, char **argv) {
    ringTests();
    if (argc > 1) helperTests(argv[1]);
    return 0;
}
