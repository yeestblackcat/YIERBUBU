#include "../src-tauri/src/typing_stats_core.h"
#include <assert.h>
int main(void) {
    const uint16_t empty[] = {0};
    const uint16_t han[] = {0x4e2d, 0x56fd};
    const uint16_t pinyin[] = {'z','h','o','n','g','g','u','o'};
    const uint16_t extended[] = {0xd840, 0xdc00, 0x3007, 'a'};
    const uint16_t changed[] = {0x4e2d, 0x6587};
    const uint16_t oldExt[] = {0xd840, 0xdc00};
    const uint16_t newExt[] = {0xd840, 0xdc01};
    assert(pet_count_han(extended, 4) == 2);
    assert(pet_count_change(empty, 0, han, 2) == 2);
    assert(pet_count_change(pinyin, 8, han, 2) == 2);
    assert(pet_count_change(han, 2, han, 2) == 0);
    assert(pet_count_change(han, 2, han, 1) == 0);
    assert(pet_count_change(han, 2, changed, 2) == 1);
    assert(pet_count_change(oldExt, 2, newExt, 2) == 1);
    return 0;
}
