#include "MacMixRemoteOutput.h"
#include "MacMixRemoteOutputRing.h"

#include <errno.h>
#include <fcntl.h>
#include <mach/mach_time.h>
#include <poll.h>
#include <spawn.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <sys/mman.h>
#include <sys/socket.h>
#include <unistd.h>

extern char **environ;

int MacMixAudioOutputHelperSpawn(const char *path, pid_t *pid) {
    int pair[2];
    if (socketpair(AF_UNIX, SOCK_STREAM, 0, pair) != 0) return -1;
    fcntl(pair[0], F_SETFD, FD_CLOEXEC);
#ifdef SO_NOSIGPIPE
    int on = 1;
    setsockopt(pair[0], SOL_SOCKET, SO_NOSIGPIPE, &on, sizeof(on));
#endif

    posix_spawn_file_actions_t actions;
    posix_spawnattr_t attributes;
    posix_spawn_file_actions_init(&actions);
    posix_spawnattr_init(&attributes);
    // Only stdio and the control socket reach the helper.
    posix_spawn_file_actions_addopen(&actions, 0, "/dev/null", O_RDONLY, 0);
    posix_spawn_file_actions_addinherit_np(&actions, 1);
    posix_spawn_file_actions_addinherit_np(&actions, 2);
    posix_spawn_file_actions_adddup2(&actions, pair[1], 3);
    sigset_t noSignals, defaultSignals;
    sigemptyset(&noSignals);
    sigfillset(&defaultSignals);
    posix_spawnattr_setsigmask(&attributes, &noSignals);
    posix_spawnattr_setsigdefault(&attributes, &defaultSignals);
    posix_spawnattr_setflags(&attributes, POSIX_SPAWN_CLOEXEC_DEFAULT | POSIX_SPAWN_SETSIGMASK | POSIX_SPAWN_SETSIGDEF);

    char *arguments[] = { (char *)path, NULL };
    int result = posix_spawn(pid, path, &actions, &attributes, arguments, environ);
    posix_spawn_file_actions_destroy(&actions);
    posix_spawnattr_destroy(&attributes);
    close(pair[1]);
    if (result != 0) {
        close(pair[0]);
        return -1;
    }
    return pair[0];
}

int32_t MacMixAudioOutputHelperRequest(int socket, uint32_t op, uint32_t mirrorID,
                                       const void *payload, uint32_t payloadLength,
                                       int descriptor, uint64_t mappingSize, double timeoutSeconds) {
    static uint32_t nextRequestID = 1;
    if (socket < 0 || payloadLength > MACMIX_AUDIO_OUTPUT_MAX_MESSAGE - sizeof(MacMixAudioOutputMessage)) {
        return MacMixAudioOutputTransportFailed;
    }
    const uint32_t requestID = nextRequestID++;
    MacMixAudioOutputMessage header = {
        .op = op, .requestID = requestID, .mirrorID = mirrorID,
        .mappingSize = mappingSize, .payloadLength = payloadLength,
    };
    struct iovec vectors[2] = {
        { .iov_base = &header, .iov_len = sizeof(header) },
        { .iov_base = (void *)payload, .iov_len = payloadLength },
    };
    union {
        struct cmsghdr header;
        uint8_t space[CMSG_SPACE(sizeof(int))];
    } control;
    struct msghdr message = { .msg_iov = vectors, .msg_iovlen = payloadLength ? 2 : 1 };
    if (descriptor >= 0) {
        memset(&control, 0, sizeof(control));
        message.msg_control = control.space;
        message.msg_controllen = sizeof(control.space);
        struct cmsghdr *cmsg = CMSG_FIRSTHDR(&message);
        cmsg->cmsg_level = SOL_SOCKET;
        cmsg->cmsg_type = SCM_RIGHTS;
        cmsg->cmsg_len = CMSG_LEN(sizeof(int));
        memcpy(CMSG_DATA(cmsg), &descriptor, sizeof(int));
    }
    // The descriptor travels with the first bytes; later chunks carry none.
    size_t remaining = sizeof(header) + payloadLength;
    while (remaining > 0) {
        ssize_t sent = sendmsg(socket, &message, 0);
        if (sent < 0 && errno == EINTR) continue;
        if (sent <= 0) return MacMixAudioOutputTransportFailed;
        remaining -= (size_t)sent;
        message.msg_control = NULL;
        message.msg_controllen = 0;
        while (sent > 0 && message.msg_iovlen > 0) {
            if ((size_t)sent >= message.msg_iov->iov_len) {
                sent -= (ssize_t)message.msg_iov->iov_len;
                message.msg_iov++;
                message.msg_iovlen--;
            } else {
                message.msg_iov->iov_base = (uint8_t *)message.msg_iov->iov_base + sent;
                message.msg_iov->iov_len -= (size_t)sent;
                sent = 0;
            }
        }
    }

    const uint64_t start = clock_gettime_nsec_np(CLOCK_UPTIME_RAW);
    const uint64_t timeout = (uint64_t)(timeoutSeconds * 1e9);
    for (;;) {
        const uint64_t elapsed = clock_gettime_nsec_np(CLOCK_UPTIME_RAW) - start;
        if (elapsed >= timeout) return MacMixAudioOutputTimedOut;
        struct pollfd poller = { .fd = socket, .events = POLLIN };
        int ready = poll(&poller, 1, (int)((timeout - elapsed) / 1000000) + 1);
        if (ready < 0 && errno == EINTR) continue;
        if (ready <= 0) return ready == 0 ? MacMixAudioOutputTimedOut : MacMixAudioOutputTransportFailed;
        // Replies are small and sent in one write, so a ready socket holds a
        // whole one.
        MacMixAudioOutputMessage reply;
        ssize_t received;
        do { received = recv(socket, &reply, sizeof(reply), MSG_WAITALL); } while (received < 0 && errno == EINTR);
        if (received != (ssize_t)sizeof(reply) || reply.op != MacMixAudioOutputOpReply) {
            return MacMixAudioOutputTransportFailed;
        }
        // A late reply to an earlier request that timed out.
        if (reply.requestID != requestID) continue;
        return reply.status;
    }
}

struct MacMixRemoteOutput {
    MacMixAudioIOContextRef audioContext;
    MacMixRemoteRingHeader *ring;
    uint64_t mappingSize;
    AudioBufferList *buffers;   // private output the DSP renders into
    void *storage;
};

// Generous: HAL IO buffers are at most a few thousand frames.
#define MACMIX_REMOTE_MAX_BLOCK_FRAMES (MACMIX_REMOTE_RING_CAPACITY_FRAMES / 2)

MacMixRemoteOutputRef MacMixRemoteOutputCreate(AudioObjectID aggregate, MacMixAudioIOContextRef audioContext,
                                               int *descriptor, uint64_t *mappingSize) {
    *descriptor = -1;
    *mappingSize = 0;
    uint32_t count = 0, bytesPerFrame[MACMIX_REMOTE_RING_MAX_BUFFERS], channels[MACMIX_REMOTE_RING_MAX_BUFFERS];
    if (!MacMixReadOutputBufferLayout(aggregate, &count, bytesPerFrame, channels)) return NULL;
    const uint64_t size = MacMixRemoteRingMappingSize(count, bytesPerFrame);

    // Unlinked at once: the mapping is shared only by passing the descriptor.
    static _Atomic(uint32_t) sequence = 0;
    char name[32];
    snprintf(name, sizeof(name), "/mmro.%d.%u.%u", (int)getpid(),
             atomic_fetch_add(&sequence, 1), arc4random() & 0xFFFF);
    int fd = shm_open(name, O_RDWR | O_CREAT | O_EXCL, 0600);
    if (fd < 0) return NULL;
    shm_unlink(name);
    fcntl(fd, F_SETFD, FD_CLOEXEC);
    if (ftruncate(fd, (off_t)size) != 0) {
        close(fd);
        return NULL;
    }
    void *mapping = mmap(NULL, size, PROT_READ | PROT_WRITE, MAP_SHARED, fd, 0);
    if (mapping == MAP_FAILED || !MacMixRemoteRingInitialize(mapping, size, count, bytesPerFrame, channels)) {
        if (mapping != MAP_FAILED) munmap(mapping, size);
        close(fd);
        return NULL;
    }

    struct MacMixRemoteOutput *output = calloc(1, sizeof(*output));
    size_t storageSize = 0;
    for (uint32_t i = 0; i < count; ++i) storageSize += (size_t)bytesPerFrame[i] * MACMIX_REMOTE_MAX_BLOCK_FRAMES;
    AudioBufferList *buffers = calloc(1, offsetof(AudioBufferList, mBuffers) + count * sizeof(AudioBuffer));
    void *storage = calloc(1, storageSize);
    if (!output || !buffers || !storage) {
        free(output); free(buffers); free(storage);
        munmap(mapping, size);
        close(fd);
        return NULL;
    }
    buffers->mNumberBuffers = count;
    uint8_t *cursor = storage;
    for (uint32_t i = 0; i < count; ++i) {
        buffers->mBuffers[i].mNumberChannels = channels[i];
        buffers->mBuffers[i].mData = cursor;
        buffers->mBuffers[i].mDataByteSize = bytesPerFrame[i] * MACMIX_REMOTE_MAX_BLOCK_FRAMES;
        cursor += (size_t)bytesPerFrame[i] * MACMIX_REMOTE_MAX_BLOCK_FRAMES;
    }
    MacMixAudioIOContextRetain(audioContext);
    output->audioContext = audioContext;
    output->ring = mapping;
    output->mappingSize = size;
    output->buffers = buffers;
    output->storage = storage;
    *descriptor = fd;
    *mappingSize = size;
    return output;
}

void MacMixRemoteOutputDestroy(MacMixRemoteOutputRef output) {
    if (!output) return;
    MacMixAudioIOContextDestroy(output->audioContext);
    munmap(output->ring, output->mappingSize);
    free(output->buffers);
    free(output->storage);
    free(output);
}

OSStatus MacMixRemoteOutputIOProc(AudioObjectID device, const AudioTimeStamp *now,
                                  const AudioBufferList *inputData, const AudioTimeStamp *inputTime,
                                  AudioBufferList *outputData, const AudioTimeStamp *outputTime,
                                  void *clientData) {
    struct MacMixRemoteOutput *output = clientData;
    if (!output || !outputData) return noErr;
    MacMixRemoteRingHeader *ring = output->ring;
    // HAL still sizes the (disabled) output buffers each cycle; render the
    // same number of frames into the private buffers.
    const uint32_t frames = MacMixRemoteRingFramesInList(ring, outputData);
    if (frames == 0 || frames > MACMIX_REMOTE_MAX_BLOCK_FRAMES) {
        atomic_fetch_add_explicit(&ring->producerLayoutMismatches, 1, memory_order_relaxed);
        return noErr;
    }
    AudioBufferList *buffers = output->buffers;
    for (uint32_t i = 0; i < buffers->mNumberBuffers; ++i) {
        buffers->mBuffers[i].mDataByteSize = frames * ring->bytesPerFrame[i];
        memset(buffers->mBuffers[i].mData, 0, buffers->mBuffers[i].mDataByteSize);
    }
    MacMixAudioDeviceIOProc(device, now, inputData, inputTime, buffers, outputTime, output->audioContext);
    MacMixRemoteRingWrite(ring, buffers);
    return noErr;
}

OSStatus MacMixAudioDisableOutputs(AudioObjectID device, AudioDeviceIOProcID ioProc) {
    AudioObjectPropertyAddress address = { kAudioDevicePropertyIOProcStreamUsage,
        kAudioDevicePropertyScopeOutput, kAudioObjectPropertyElementMain };
    UInt32 size = 0;
    OSStatus status = AudioObjectGetPropertyDataSize(device, &address, 0, NULL, &size);
    if (status != noErr) return status;
    if (size < offsetof(AudioHardwareIOProcStreamUsage, mStreamIsOn)) return kAudioHardwareIllegalOperationError;
    AudioHardwareIOProcStreamUsage *usage = calloc(1, size);
    if (!usage) return kAudioHardwareUnspecifiedError;
    usage->mIOProc = (void *)ioProc;
    status = AudioObjectGetPropertyData(device, &address, 0, NULL, &size, usage);
    if (status == noErr) {
        for (UInt32 i = 0; i < usage->mNumberStreams; ++i) usage->mStreamIsOn[i] = 0;
        status = AudioObjectSetPropertyData(device, &address, 0, NULL, size, usage);
    }
    free(usage);
    return status;
}

MacMixRemoteOutputStatistics MacMixRemoteOutputGetStatistics(MacMixRemoteOutputRef output) {
    MacMixRemoteRingHeader *ring = output->ring;
    MacMixRemoteOutputStatistics statistics = {
        .producedFrames = atomic_load_explicit(&ring->writeFrame, memory_order_relaxed),
        .consumedFrames = atomic_load_explicit(&ring->readFrame, memory_order_relaxed),
        .consumerCycles = atomic_load_explicit(&ring->consumerCycles, memory_order_relaxed),
        .underruns = atomic_load_explicit(&ring->underruns, memory_order_relaxed),
        .overruns = atomic_load_explicit(&ring->overruns, memory_order_relaxed),
        .resyncs = atomic_load_explicit(&ring->resyncs, memory_order_relaxed),
        .layoutMismatches = atomic_load_explicit(&ring->producerLayoutMismatches, memory_order_relaxed)
            + atomic_load_explicit(&ring->consumerLayoutMismatches, memory_order_relaxed),
        .consumerFailed = atomic_load_explicit(&ring->consumerFailed, memory_order_relaxed) != 0,
    };
    return statistics;
}
