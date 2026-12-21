#ifndef LUNO_SOUND_SHAPE_H
#define LUNO_SOUND_SHAPE_H
#include <stdint.h>

// One mono channel for both ears, and an even loudness between songs. Works on decoded samples only:
// the file and the stream themselves are never changed.
typedef struct {
    double energy;   // mean square of the heard sound, multiplied by its seconds
    double seconds;  // how much of the song was heard, silence does not count
    double gain;     // what is applied at this moment
} LunoLevel;

void luno_level_reset(LunoLevel *_Nonnull level);

// `channels` points to the first sample of each channel, `stride` is the distance between two samples of one channel.
void luno_level_run(LunoLevel *_Nonnull level, float *_Nullable *_Nonnull channels, int32_t count, int32_t stride,
                    int32_t frames, double rate, int32_t mono, int32_t even);

// Read by every tap that plays now, so a change is heard at once.
void luno_sound_options(int32_t mono, int32_t even);
void luno_sound_drive(int32_t on);

// Overdriven on purpose: quiet parts get much louder and the peaks are rounded off. Never above 0.8.
void luno_drive_run(float *_Nullable *_Nonnull channels, int32_t count, int32_t stride, int32_t frames);

#ifdef __OBJC__
#import <AVFoundation/AVFoundation.h>
NS_ASSUME_NONNULL_BEGIN
/// Nil when the system does not give a tap for this recording. It then plays as it is.
AVAudioMix *_Nullable luno_sound_mix(AVAssetTrack *track);
NS_ASSUME_NONNULL_END
#endif
#endif
