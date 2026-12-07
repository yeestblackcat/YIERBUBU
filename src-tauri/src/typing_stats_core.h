#ifndef PET_TYPING_STATS_CORE_H
#define PET_TYPING_STATS_CORE_H
#include <stddef.h>
#include <stdint.h>

static inline int pet_is_han(uint32_t c) {
    return c == 0x3007 ||
        (c >= 0x3400 && c <= 0x4dbf) ||
        (c >= 0x4e00 && c <= 0x9fff) ||
        (c >= 0xf900 && c <= 0xfaff) ||
        (c >= 0x20000 && c <= 0x2ee5f) ||
        (c >= 0x2f800 && c <= 0x2fa1f) ||
        (c >= 0x30000 && c <= 0x323af);
}

static inline uint64_t pet_count_han(const uint16_t *s, size_t n) {
    uint64_t count = 0;
    for (size_t i = 0; i < n; ++i) {
        uint32_t c = s[i];
        if (c >= 0xd800 && c <= 0xdbff && i + 1 < n &&
            s[i + 1] >= 0xdc00 && s[i + 1] <= 0xdfff) {
            c = 0x10000 + ((c - 0xd800) << 10) + (s[++i] - 0xdc00);
        }
        count += pet_is_han(c);
    }
    return count;
}

// Inputs are short, position-aligned UTF-16 snapshots immediately before the caret.
// Ignore common prefix/suffix; count only the new middle, never subtract deletions.
static inline uint64_t pet_count_change(const uint16_t *before, size_t old_n,
                                        const uint16_t *after, size_t new_n) {
    size_t original_new_n = new_n;
    size_t prefix = 0;
    while (prefix < old_n && prefix < new_n && before[prefix] == after[prefix])
        ++prefix;
    while (old_n > prefix && new_n > prefix && before[old_n - 1] == after[new_n - 1]) {
        --old_n;
        --new_n;
    }
    // A shared high surrogate is not a complete common character.
    if (prefix && before[prefix - 1] >= 0xd800 && before[prefix - 1] <= 0xdbff &&
        (old_n > prefix || new_n > prefix)) --prefix;
    // Similarly do not split a pair at the end of the changed middle.
    if (new_n < prefix) return 0;
    if (new_n < original_new_n && new_n > prefix && after[new_n - 1] >= 0xd800 && after[new_n - 1] <= 0xdbff)
        ++new_n;
    return pet_count_han(after + prefix, new_n - prefix);
}
#endif
