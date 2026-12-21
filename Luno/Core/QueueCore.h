#ifndef LUNO_QUEUE_CORE_H
#define LUNO_QUEUE_CORE_H
#include <stdint.h>
#include "SoundShape.h"

// Positions refer to queue occurrences, not songs. The same song can occur twice.
// Modes: 0 = stop at the edge, 1 = wrap, 2 = repeat current on natural completion.
int32_t luno_step(const uint8_t *available, int32_t count, int32_t current,
                  int32_t direction, int32_t mode, int32_t naturalEnd);
int32_t luno_restore(const uint8_t *available, int32_t count, int32_t saved);
double luno_position(double savedSeconds, double duration);
#endif
