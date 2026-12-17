#include "QueueCore.h"
#include <float.h>

int32_t luno_step(const uint8_t *available, int32_t count, int32_t current,
                  int32_t direction, int32_t mode, int32_t naturalEnd) {
    if (!available || count <= 0 || current < 0 || current >= count) return -1;
    if (naturalEnd && mode == 2 && available[current]) return current;
    int32_t cursor = current;
    for (int32_t scanned = 0; scanned < count; ++scanned) {
        cursor += direction < 0 ? -1 : 1;
        if (cursor < 0 || cursor >= count) {
            if (mode != 1) return -1;
            cursor = direction < 0 ? count - 1 : 0;
        }
        if (available[cursor]) return cursor;
    }
    return -1;
}

int32_t luno_restore(const uint8_t *available, int32_t count, int32_t saved) {
    if (count < 1 || !available) return -1;
    if (saved < 0 || saved >= count) saved = 0;
    if (available[saved]) return saved;
    return luno_step(available, count, saved, 1, 1, 0);
}

double luno_position(double savedSeconds, double duration) {
    if (!(savedSeconds > 0 && savedSeconds <= DBL_MAX)) return 0;
    if (duration > 0 && savedSeconds >= duration) return 0;
    return savedSeconds;
}
