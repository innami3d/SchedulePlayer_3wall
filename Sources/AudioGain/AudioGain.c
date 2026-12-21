#include "AudioGain.h"
#include <stdatomic.h>
#include <stdlib.h>
#include <math.h>

// The player thread writes gain while the render thread owns the stream format.
typedef struct {
    _Atomic(float) gain;
    AudioStreamBasicDescription format;
} GainState;

static void initialize(MTAudioProcessingTapRef tap, void *info, void **storage) {
    *storage = info;
}

static void finalize(MTAudioProcessingTapRef tap) {
    free(MTAudioProcessingTapGetStorage(tap));
}

static void prepare(MTAudioProcessingTapRef tap, CMItemCount frames, const AudioStreamBasicDescription *format) {
    GainState *state = MTAudioProcessingTapGetStorage(tap);
    state->format = *format;
}

static void process(MTAudioProcessingTapRef tap, CMItemCount requested, MTAudioProcessingTapFlags flags,
                    AudioBufferList *buffers, CMItemCount *frames, MTAudioProcessingTapFlags *outFlags) {
    if (MTAudioProcessingTapGetSourceAudio(tap, requested, buffers, outFlags, NULL, frames) != noErr) {
        *frames = 0;
        return;
    }
    GainState *state = MTAudioProcessingTapGetStorage(tap);
    float gain = atomic_load_explicit(&state->gain, memory_order_relaxed);
    AudioStreamBasicDescription f = state->format;
    if (*frames <= 0 || gain <= 1 || f.mFormatID != kAudioFormatLinearPCM) return;
    for (UInt32 i = 0; i < buffers->mNumberBuffers; i++) {
        AudioBuffer b = buffers->mBuffers[i];
        size_t count = (size_t)*frames * b.mNumberChannels;
        if (!b.mData) continue;
        if ((f.mFormatFlags & kAudioFormatFlagIsFloat) && f.mBitsPerChannel == 32 && count <= b.mDataByteSize / sizeof(float)) {
            float *samples = b.mData;
            for (size_t j = 0; j < count; j++) samples[j] *= gain;
        } else if ((f.mFormatFlags & kAudioFormatFlagIsSignedInteger) && f.mBitsPerChannel == 16 && count <= b.mDataByteSize / sizeof(int16_t)) {
            int16_t *samples = b.mData;
            for (size_t j = 0; j < count; j++) samples[j] = lrintf(fmaxf(-32768, fminf(32767, samples[j] * gain)));
        }
    }
}

MTAudioProcessingTapRef GBCreateGainTap(float gain) {
    GainState *state = calloc(1, sizeof(*state));
    if (!state) return NULL;
    atomic_init(&state->gain, gain);
    MTAudioProcessingTapCallbacks callbacks = {
        .version = kMTAudioProcessingTapCallbacksVersion_0, .clientInfo = state,
        .init = initialize, .finalize = finalize, .prepare = prepare, .process = process
    };
    MTAudioProcessingTapRef tap = NULL;
    if (MTAudioProcessingTapCreate(NULL, &callbacks, kMTAudioProcessingTapCreationFlag_PostEffects, &tap) != noErr) {
        free(state);
        return NULL;
    }
    return tap;
}

void GBSetGain(MTAudioProcessingTapRef tap, float gain) {
    GainState *state = MTAudioProcessingTapGetStorage(tap);
    atomic_store_explicit(&state->gain, gain, memory_order_relaxed);
}
