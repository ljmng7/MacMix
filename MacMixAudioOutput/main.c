// MacMixAudioOutput: plays the mixer's rendered output for MacMix.
//
// The app captures and processes app audio; this helper only plays it, so the
// system ranks the two processes as ordinary capture and playback instead of
// one call-like process (see MacMixRemoteOutputRing.h). It has no UI, needs no
// privacy permission, and exits as soon as the app closes its control socket.

#include "MacMixRemoteOutputRing.h"

#include <CoreAudio/CoreAudio.h>
#include <CoreFoundation/CoreFoundation.h>
#include <errno.h>
#include <os/log.h>
#include <signal.h>
#include <stdlib.h>
#include <string.h>
#include <sys/mman.h>
#include <sys/socket.h>
#include <unistd.h>

#define CONTROL_FD 3

typedef struct Mirror {
    uint32_t id;
    AudioObjectID aggregate;
    AudioDeviceIOProcID ioProc;
    bool running;
    bool listening;
    MacMixRemoteRingHeader *ring;
    uint64_t mappingSize;
    struct Mirror *next;
} Mirror;

static Mirror *mirrors;
static os_log_t helperLog;

static const AudioObjectPropertyAddress kAbnormalStop = {
    kAudioDevicePropertyIOStoppedAbnormally, kAudioObjectPropertyScopeGlobal, kAudioObjectPropertyElementMain
};

static OSStatus MirrorIOProc(AudioObjectID device, const AudioTimeStamp *now, const AudioBufferList *input,
                             const AudioTimeStamp *inputTime, AudioBufferList *output,
                             const AudioTimeStamp *outputTime, void *clientData) {
    (void)device; (void)now; (void)input; (void)inputTime; (void)outputTime;
    Mirror *mirror = clientData;
    if (mirror && output) MacMixRemoteRingRead(mirror->ring, output);
    return noErr;
}

static OSStatus MirrorStoppedAbnormally(AudioObjectID object, UInt32 count,
                                        const AudioObjectPropertyAddress *addresses, void *clientData) {
    (void)object; (void)count; (void)addresses;
    Mirror *mirror = clientData;
    atomic_store_explicit(&mirror->ring->consumerFailed, 1, memory_order_relaxed);
    return noErr;
}

static void DestroyMirror(Mirror *mirror) {
    if (mirror->ioProc) {
        if (mirror->running) AudioDeviceStop(mirror->aggregate, mirror->ioProc);
        AudioDeviceDestroyIOProcID(mirror->aggregate, mirror->ioProc);
    }
    if (mirror->listening) {
        AudioObjectRemovePropertyListener(mirror->aggregate, &kAbnormalStop, MirrorStoppedAbnormally, mirror);
    }
    if (mirror->aggregate != kAudioObjectUnknown) AudioHardwareDestroyAggregateDevice(mirror->aggregate);
    if (mirror->ring) munmap(mirror->ring, mirror->mappingSize);
    free(mirror);
}

static bool LayoutMatchesRing(AudioObjectID aggregate, const MacMixRemoteRingHeader *ring) {
    uint32_t count = 0, bytesPerFrame[MACMIX_REMOTE_RING_MAX_BUFFERS], channels[MACMIX_REMOTE_RING_MAX_BUFFERS];
    if (!MacMixReadOutputBufferLayout(aggregate, &count, bytesPerFrame, channels) || count != ring->bufferCount) {
        return false;
    }
    for (uint32_t i = 0; i < count; ++i) {
        if (bytesPerFrame[i] != ring->bytesPerFrame[i] || channels[i] != ring->channels[i]) return false;
    }
    return true;
}

static int32_t CreateMirror(uint32_t mirrorID, int ringFD, uint64_t mappingSize,
                            const uint8_t *payload, uint32_t payloadLength) {
    for (Mirror *existing = mirrors; existing; existing = existing->next) {
        if (existing->id == mirrorID) return MacMixAudioOutputStatusBadRequest;
    }
    if (ringFD < 0 || mappingSize < MacMixRemoteRingHeaderSize() || mappingSize > (64u << 20)) {
        return MacMixAudioOutputStatusBadRing;
    }
    Mirror *mirror = calloc(1, sizeof(Mirror));
    if (!mirror) return MacMixAudioOutputStatusIOFailed;
    mirror->id = mirrorID;
    mirror->aggregate = kAudioObjectUnknown;
    void *mapping = mmap(NULL, mappingSize, PROT_READ | PROT_WRITE, MAP_SHARED, ringFD, 0);
    if (mapping == MAP_FAILED || !MacMixRemoteRingIsValid(mapping, mappingSize)) {
        if (mapping != MAP_FAILED) munmap(mapping, mappingSize);
        free(mirror);
        return MacMixAudioOutputStatusBadRing;
    }
    mirror->ring = mapping;
    mirror->mappingSize = mappingSize;

    CFDataRef data = CFDataCreate(NULL, payload, payloadLength);
    CFPropertyListRef description = data
        ? CFPropertyListCreateWithData(NULL, data, kCFPropertyListImmutable, NULL, NULL) : NULL;
    if (data) CFRelease(data);
    if (!description || CFGetTypeID(description) != CFDictionaryGetTypeID()) {
        if (description) CFRelease(description);
        DestroyMirror(mirror);
        return MacMixAudioOutputStatusBadRequest;
    }
    OSStatus status = AudioHardwareCreateAggregateDevice(description, &mirror->aggregate);
    CFRelease(description);
    if (status != noErr || mirror->aggregate == kAudioObjectUnknown) {
        os_log_error(helperLog, "mirror_create_failed status=%d", (int)status);
        mirror->aggregate = kAudioObjectUnknown;
        DestroyMirror(mirror);
        return MacMixAudioOutputStatusAggregateFailed;
    }

    // A new aggregate can take a moment to publish its streams.
    bool matches = false;
    for (int attempt = 0; attempt < 10 && !matches; ++attempt) {
        matches = LayoutMatchesRing(mirror->aggregate, mirror->ring);
        if (!matches) usleep(50000);
    }
    if (!matches) {
        os_log_error(helperLog, "mirror_layout_mismatch buffers=%u", mirror->ring->bufferCount);
        DestroyMirror(mirror);
        return MacMixAudioOutputStatusLayoutMismatch;
    }

    if (AudioDeviceCreateIOProcID(mirror->aggregate, MirrorIOProc, mirror, &mirror->ioProc) != noErr
        || !mirror->ioProc) {
        mirror->ioProc = NULL;
        DestroyMirror(mirror);
        return MacMixAudioOutputStatusIOFailed;
    }
    mirror->listening = AudioObjectAddPropertyListener(mirror->aggregate, &kAbnormalStop,
                                                       MirrorStoppedAbnormally, mirror) == noErr;
    status = AudioDeviceStart(mirror->aggregate, mirror->ioProc);
    if (status != noErr) {
        os_log_error(helperLog, "mirror_start_failed status=%d", (int)status);
        DestroyMirror(mirror);
        return MacMixAudioOutputStatusIOFailed;
    }
    mirror->running = true;
    mirror->next = mirrors;
    mirrors = mirror;
    os_log_info(helperLog, "mirror_started id=%u aggregate=%u buffers=%u", mirrorID,
                (unsigned)mirror->aggregate, mirror->ring->bufferCount);
    return MacMixAudioOutputStatusOK;
}

static int32_t RemoveMirror(uint32_t mirrorID) {
    for (Mirror **link = &mirrors; *link; link = &(*link)->next) {
        if ((*link)->id == mirrorID) {
            Mirror *mirror = *link;
            *link = mirror->next;
            DestroyMirror(mirror);
            return MacMixAudioOutputStatusOK;
        }
    }
    return MacMixAudioOutputStatusUnknownMirror;
}

static void Reply(const MacMixAudioOutputMessage *request, int32_t status) {
    MacMixAudioOutputMessage reply = {
        .op = MacMixAudioOutputOpReply, .requestID = request->requestID,
        .mirrorID = request->mirrorID, .status = status,
    };
    while (send(CONTROL_FD, &reply, sizeof(reply), 0) < 0 && errno == EINTR) {}
}

int main(void) {
    helperLog = os_log_create("jazmin.MacMix", "AudioOutputHelper");
    signal(SIGPIPE, SIG_IGN);

    static uint8_t payload[MACMIX_AUDIO_OUTPUT_MAX_MESSAGE];
    for (;;) {
        MacMixAudioOutputMessage request;
        union {
            struct cmsghdr header;
            uint8_t space[CMSG_SPACE(sizeof(int))];
        } control;
        struct iovec vector = { .iov_base = &request, .iov_len = sizeof(request) };
        struct msghdr message = {
            .msg_iov = &vector, .msg_iovlen = 1,
            .msg_control = control.space, .msg_controllen = sizeof(control.space),
        };
        ssize_t received = recvmsg(CONTROL_FD, &message, MSG_WAITALL);
        if (received < 0 && errno == EINTR) continue;
        if (received != (ssize_t)sizeof(request)) break;  // The app quit or closed the socket.

        int receivedFD = -1;
        for (struct cmsghdr *header = CMSG_FIRSTHDR(&message); header; header = CMSG_NXTHDR(&message, header)) {
            if (header->cmsg_level == SOL_SOCKET && header->cmsg_type == SCM_RIGHTS
                && header->cmsg_len >= CMSG_LEN(sizeof(int))) {
                memcpy(&receivedFD, CMSG_DATA(header), sizeof(int));
            }
        }
        if (request.payloadLength > sizeof(payload)) {
            if (receivedFD >= 0) close(receivedFD);
            break;  // The stream can no longer be framed.
        }
        size_t have = 0;
        while (have < request.payloadLength) {
            ssize_t chunk = recv(CONTROL_FD, payload + have, request.payloadLength - have, MSG_WAITALL);
            if (chunk < 0 && errno == EINTR) continue;
            if (chunk <= 0) break;
            have += (size_t)chunk;
        }
        if (have < request.payloadLength) {
            if (receivedFD >= 0) close(receivedFD);
            break;
        }
        const bool lengthValid = !(message.msg_flags & MSG_CTRUNC);

        switch (request.op) {
        case MacMixAudioOutputOpCreate:
            Reply(&request, lengthValid
                ? CreateMirror(request.mirrorID, receivedFD, request.mappingSize, payload, request.payloadLength)
                : MacMixAudioOutputStatusBadRequest);
            break;
        case MacMixAudioOutputOpDestroy:
            Reply(&request, RemoveMirror(request.mirrorID));
            break;
        default:
            Reply(&request, MacMixAudioOutputStatusBadRequest);
            break;
        }
        // The mapping stays valid after its descriptor is closed.
        if (receivedFD >= 0) close(receivedFD);
    }

    while (mirrors) {
        Mirror *mirror = mirrors;
        mirrors = mirror->next;
        DestroyMirror(mirror);
    }
    return 0;
}
