#import "SoundShape.h"
#import <MediaToolbox/MediaToolbox.h>
#include <math.h>
#include <stdatomic.h>
#include <stdlib.h>
#include <string.h>

#define LUNO_CHANNELS 8

static atomic_int wantsMono = 0;
static atomic_int wantsEven = 0;
static atomic_int wantsDrive = 0;

void luno_sound_options(int32_t mono, int32_t even) {
    atomic_store(&wantsMono, mono);
    atomic_store(&wantsEven, even);
}

void luno_sound_drive(int32_t on) { atomic_store(&wantsDrive, on); }

void luno_drive_run(float **channels, int32_t count, int32_t stride, int32_t frames) {
    if (!channels || count < 1 || stride < 1) return;
    for (int32_t c = 0; c < count; ++c) {
        float *sample = channels[c];
        if (!sample) continue;
        for (int32_t i = 0; i < frames; ++i, sample += stride) *sample = 0.8f * tanhf(5.0f * *sample);
    }
}

void luno_level_reset(LunoLevel *level) {
    level->energy = 0;
    level->seconds = 0;
    level->gain = 1;
}

void luno_level_run(LunoLevel *level, float **channels, int32_t count, int32_t stride,
                    int32_t frames, double rate, int32_t mono, int32_t even) {
    if (!level || !channels || count < 1 || stride < 1 || frames < 1 || !(rate > 0)) return;
    if (mono && count > 1) {
        const float share = 1.0f / (float)count;
        for (int32_t i = 0; i < frames; ++i) {
            float sum = 0;
            for (int32_t c = 0; c < count; ++c) sum += channels[c][i * stride];
            for (int32_t c = 0; c < count; ++c) channels[c][i * stride] = sum * share;
        }
    }
    if (!even && level->gain == 1) return;

    double square = 0;
    float peak = 0;
    for (int32_t c = 0; c < count; ++c) {
        for (int32_t i = 0; i < frames; ++i) {
            const float value = channels[c][i * stride];
            const float size = fabsf(value);
            square += (double)value * value;
            if (size > peak) peak = size;
        }
    }
    square /= (double)count * frames;
    if (!isfinite(square)) return;

    const double span = frames / rate;
    double wanted = 1;
    if (even) {
        // Pauses inside a song say nothing about its loudness. Quieter than -60 dB is a pause.
        if (square > 1e-6) {
            level->energy += square * span;
            level->seconds += span;
            // The last minute counts, not the whole song.
            if (level->seconds > 60) {
                level->energy *= 60 / level->seconds;
                level->seconds = 60;
            }
        }
        if (level->seconds > 0) {
            const double target = 0.0251; // -16 dB
            double full = sqrt(target * level->seconds / level->energy);
            full = fmin(2.0, fmax(0.35, full));
            // The first seconds are often an intro, so trust grows slowly.
            wanted = 1 + (full - 1) * fmin(1, level->seconds / 4);
        }
    }
    double start = level->gain;
    double end = start + (wanted - start) * (1 - exp(-span / 1.5));
    if (!even && fabs(end - 1) < 0.002) end = 1;
    // Louder must never mean distorted.
    if (peak > 0) {
        const double limit = 0.98 / peak;
        if (limit < fmax(start, end) && fmax(start, end) > 1) {
            const double top = fmax(1, limit);
            start = fmin(start, top);
            end = fmin(end, top);
        }
    }
    const double step = (end - start) / frames;
    for (int32_t c = 0; c < count; ++c) {
        for (int32_t i = 0; i < frames; ++i) channels[c][i * stride] *= (float)(start + step * i);
    }
    level->gain = end;
}

typedef struct {
    LunoLevel level;
    double rate;
    int32_t usable;
    int32_t interleaved;
} LunoTap;

static void tapInit(MTAudioProcessingTapRef tap, void *client, void **storage) {
    LunoTap *state = calloc(1, sizeof(LunoTap));
    if (state) luno_level_reset(&state->level);
    *storage = state;
}

static void tapFinalize(MTAudioProcessingTapRef tap) {
    free(MTAudioProcessingTapGetStorage(tap));
}

static void tapPrepare(MTAudioProcessingTapRef tap, CMItemCount frames, const AudioStreamBasicDescription *format) {
    LunoTap *state = MTAudioProcessingTapGetStorage(tap);
    if (!state) return;
    state->rate = format->mSampleRate;
    state->usable = format->mFormatID == kAudioFormatLinearPCM && (format->mFormatFlags & kAudioFormatFlagIsFloat) != 0
        && format->mBitsPerChannel == 32;
    state->interleaved = (format->mFormatFlags & kAudioFormatFlagIsNonInterleaved) == 0;
}

static void tapUnprepare(MTAudioProcessingTapRef tap) {}

static void tapProcess(MTAudioProcessingTapRef tap, CMItemCount frames, MTAudioProcessingTapFlags flags,
                       AudioBufferList *buffers, CMItemCount *framesOut, MTAudioProcessingTapFlags *flagsOut) {
    if (MTAudioProcessingTapGetSourceAudio(tap, frames, buffers, flagsOut, NULL, framesOut) != noErr) {
        *framesOut = 0;
        return;
    }
    LunoTap *state = MTAudioProcessingTapGetStorage(tap);
    if (!state || !state->usable || *framesOut < 1) return;
    float *channels[LUNO_CHANNELS];
    int32_t count = 0, stride = 1;
    if (state->interleaved) {
        if (buffers->mNumberBuffers < 1 || !buffers->mBuffers[0].mData) return;
        stride = (int32_t)buffers->mBuffers[0].mNumberChannels;
        for (int32_t c = 0; c < stride && c < LUNO_CHANNELS; ++c) channels[count++] = (float *)buffers->mBuffers[0].mData + c;
    } else {
        for (UInt32 c = 0; c < buffers->mNumberBuffers && c < LUNO_CHANNELS; ++c) {
            if (!buffers->mBuffers[c].mData) return;
            channels[count++] = buffers->mBuffers[c].mData;
        }
    }
    luno_level_run(&state->level, channels, count, stride, (int32_t)*framesOut, state->rate,
                   atomic_load(&wantsMono), atomic_load(&wantsEven));
    if (atomic_load(&wantsDrive)) luno_drive_run(channels, count, stride, (int32_t)*framesOut);
}

AVAudioMix *luno_sound_mix(AVAssetTrack *track) {
    // Apple packs this struct to 4 bytes. A constant initializer would put its pointers at addresses
    // the linker refuses, so the fields are filled one by one.
    MTAudioProcessingTapCallbacks callbacks;
    memset(&callbacks, 0, sizeof(callbacks));
    callbacks.version = kMTAudioProcessingTapCallbacksVersion_0;
    callbacks.init = tapInit;
    callbacks.finalize = tapFinalize;
    callbacks.prepare = tapPrepare;
    callbacks.unprepare = tapUnprepare;
    callbacks.process = tapProcess;
    MTAudioProcessingTapRef tap = NULL;
    if (MTAudioProcessingTapCreate(kCFAllocatorDefault, &callbacks, kMTAudioProcessingTapCreationFlag_PreEffects, &tap) != noErr || !tap) {
        return nil;
    }
    AVMutableAudioMixInputParameters *input = [AVMutableAudioMixInputParameters audioMixInputParametersWithTrack:track];
    input.audioTapProcessor = tap;
    CFRelease(tap);
    AVMutableAudioMix *mix = [AVMutableAudioMix audioMix];
    mix.inputParameters = @[input];
    return mix;
}
