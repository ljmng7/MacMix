#ifndef MacMixRemoteOutput_h
#define MacMixRemoteOutput_h

#include "MacMixAudioIOProc.h"
#include "MacMixAudioOutputProtocol.h"

#include <CoreAudio/CoreAudio.h>
#include <stdbool.h>
#include <stdint.h>
#include <sys/types.h>

// App side of the playback helper (see MacMixRemoteOutputRing.h for why).

/// Starts the helper with one end of a stream socket pair as its fd 3.
/// Returns the app's end (close-on-exec), or -1.
int MacMixAudioOutputHelperSpawn(const char * _Nonnull path, pid_t * _Nonnull pid);

enum {
    MacMixAudioOutputTransportFailed = -1,
    MacMixAudioOutputTimedOut = -2,
};

/// Sends one request and waits for its reply. Returns the helper's status
/// (>= 0), or a negative transport code. Not thread-safe: callers serialize.
int32_t MacMixAudioOutputHelperRequest(int socket, uint32_t op, uint32_t mirrorID,
    const void * _Nullable payload, uint32_t payloadLength,
    int descriptor, uint64_t mappingSize, double timeoutSeconds);

typedef struct MacMixRemoteOutput *MacMixRemoteOutputRef;

/// Creates the shared ring for `aggregate`'s output buffer layout and retains
/// `audioContext` for the IOProc. `descriptor` is the ring's shared memory, to
/// send to the helper and then close; nothing else refers to it by name.
MacMixRemoteOutputRef _Nullable MacMixRemoteOutputCreate(AudioObjectID aggregate,
    MacMixAudioIOContextRef _Nonnull audioContext, int * _Nonnull descriptor, uint64_t * _Nonnull mappingSize);

/// Only after the IOProc using it has been destroyed.
void MacMixRemoteOutputDestroy(MacMixRemoteOutputRef _Nullable output);

/// Runs the mixer DSP into private buffers and hands the result to the ring.
/// Client data is a MacMixRemoteOutputRef.
OSStatus MacMixRemoteOutputIOProc(AudioObjectID device, const AudioTimeStamp * _Nonnull now,
    const AudioBufferList * _Nonnull inputData, const AudioTimeStamp * _Nonnull inputTime,
    AudioBufferList * _Nonnull outputData, const AudioTimeStamp * _Nonnull outputTime,
    void * _Nullable clientData);

/// Turns off every output stream for `ioProc`, so this process plays nothing.
OSStatus MacMixAudioDisableOutputs(AudioObjectID device, AudioDeviceIOProcID _Nonnull ioProc);

typedef struct {
    uint64_t producedFrames;
    uint64_t consumedFrames;
    uint64_t consumerCycles;
    uint64_t underruns;
    uint64_t overruns;
    uint64_t resyncs;
    uint64_t layoutMismatches;
    bool consumerFailed;
} MacMixRemoteOutputStatistics;

MacMixRemoteOutputStatistics MacMixRemoteOutputGetStatistics(MacMixRemoteOutputRef _Nonnull output);

#endif /* MacMixRemoteOutput_h */
