#ifndef MacMixAudioOutputProtocol_h
#define MacMixAudioOutputProtocol_h

#include <stdint.h>

// Control messages on the app <-> helper stream socket: a header, then
// payloadLength bytes. A create request carries the ring's shared-memory descriptor and
// a binary property list of the mirror aggregate's description.
enum {
    MacMixAudioOutputOpCreate = 1,
    MacMixAudioOutputOpDestroy = 2,
    MacMixAudioOutputOpReply = 3,
};

enum {
    MacMixAudioOutputStatusOK = 0,
    MacMixAudioOutputStatusBadRequest = 1,
    MacMixAudioOutputStatusBadRing = 2,
    MacMixAudioOutputStatusAggregateFailed = 3,
    MacMixAudioOutputStatusLayoutMismatch = 4,
    MacMixAudioOutputStatusIOFailed = 5,
    MacMixAudioOutputStatusUnknownMirror = 6,
};

#define MACMIX_AUDIO_OUTPUT_MAX_MESSAGE 65536u

typedef struct {
    uint32_t op;
    uint32_t requestID;
    uint32_t mirrorID;
    int32_t status;
    uint64_t mappingSize;
    uint32_t payloadLength;
    uint32_t reserved;
} MacMixAudioOutputMessage;

#endif /* MacMixAudioOutputProtocol_h */
